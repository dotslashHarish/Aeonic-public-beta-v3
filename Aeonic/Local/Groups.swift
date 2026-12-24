import Foundation

struct GroupMember: Codable, Hashable {
    var id: String
    var name: String
    var gone: Bool?             // left the group, but still part of older bills
    var joined: Bool?           // has the group on their own phone (see GroupShare)
    var paypal: String?         // their paypal.me name, so friends can pay them back there

    /// The name in "paypal.me/name", "@name" or a whole link. Nothing else gets through: it ends up in a link friends tap.
    static func paypalName(_ s: String?) -> String? {
        guard var n = s?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if let r = n.range(of: #"^(https?://)?(www\.)?paypal\.(me|com/paypalme)/"#, options: [.regularExpression, .caseInsensitive]) { n = String(n[r.upperBound...].prefix { $0 != "/" && $0 != "?" }) }
        if n.hasPrefix("@") { n.removeFirst() }
        return n.range(of: "^[A-Za-z0-9]{1,20}$", options: .regularExpression) != nil ? n : nil
    }
}

/// One bill in a group: who paid it and what each person's part is.
struct GroupExpense: Codable, Hashable {
    var id: String
    var title: String
    var category: String
    var date: String
    var total: Double
    var payer: String
    var shares: [String: Double]        // each person's part; together exactly the total
    var weights: [String: Int]?         // split evenly or by shares; nil when you typed the amounts
    var splitId: String?                // the payment of yours this belongs to (see BillSplit)
    var txId: String?                   // your part of something a friend paid, as a purchase of yours
    var createdAt: String
    var by: String?                     // who added it, in a shared group
}

/// Money that went from one person to another to settle up.
struct GroupPayment: Codable, Hashable {
    var id: String
    var from: String
    var to: String
    var amount: Double
    var date: String
    var cash: Bool                      // in or out of your wallet
    var txId: String?                   // the bank payment it was
    var oldCategory: String?            // what that payment was before, for when you undo this
    var createdAt: String
    var by: String?                     // who added it, in a shared group
}

struct GroupDebt: Hashable { var from: String, to: String, amount: Double }

/// Friends you share costs with.
struct SplitGroup: Codable, Hashable {
    var id: String
    var name: String
    var me: String                      // which of the members you are
    var members: [GroupMember]
    var expenses: [GroupExpense] = []
    var payments: [GroupPayment] = []
    var notFor: [String]?               // bank payments you said don't belong here
    var gone: Bool?                     // deleted by you: hidden, but your spending and wallet stay as they were
    var createdAt: String
    var share: GroupShare?              // friends have it on their phones too

    /// Splits an amount to the cent. Cents that can't be shared go to the first ones in the list.
    static func divide(_ total: Double, _ parts: [(id: String, weight: Int)]) -> [String: Double] {
        let cents = Int((total * 100).rounded()), all = parts.reduce(0) { $0 + max(0, $1.weight) }
        guard all > 0 else { return [:] }
        var out = parts.map { (id: $0.id, cents: cents * max(0, $0.weight) / all, rest: cents * max(0, $0.weight) % all) }
        var over = cents - out.reduce(0) { $0 + $1.cents }
        for i in out.indices.sorted(by: { out[$0].rest != out[$1].rest ? out[$0].rest > out[$1].rest : $0 < $1 }) where over > 0 && out[i].rest > 0 {
            out[i].cents += 1; over -= 1
        }
        return Dictionary(out.map { ($0.id, Double($0.cents) / 100) }, uniquingKeysWith: { a, _ in a })
    }

    /// What each person is ahead (above zero: gets money back) or behind, in cents.
    func balances() -> [String: Int] {
        func c(_ v: Double) -> Int { Int((v * 100).rounded()) }
        var b = Dictionary(members.map { ($0.id, 0) }, uniquingKeysWith: { a, _ in a })
        for e in expenses {
            b[e.payer, default: 0] += c(e.total)
            for (who, part) in e.shares { b[who, default: 0] -= c(part) }
        }
        for p in payments { b[p.from, default: 0] += c(p.amount); b[p.to, default: 0] -= c(p.amount) }
        return b
    }

    /// Who should pay whom so everyone is even, with as few payments as possible.
    func debts() -> [GroupDebt] {
        let b = balances(), order = Dictionary(members.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        func sorted(_ x: [(String, Int)]) -> [(String, Int)] { x.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : order[$0.0, default: 99] < order[$1.0, default: 99] } }
        var owes = sorted(b.filter { $0.value < 0 }.map { ($0.key, -$0.value) }), gets = sorted(b.filter { $0.value > 0 }.map { ($0.key, $0.value) })
        var out: [GroupDebt] = []
        // Two people who owe each other exactly the same amount are done in one payment.
        for i in owes.indices { if let j = gets.firstIndex(where: { $0.1 == owes[i].1 && $0.1 > 0 }) {
            out.append(GroupDebt(from: owes[i].0, to: gets[j].0, amount: Double(owes[i].1) / 100)); owes[i].1 = 0; gets[j].1 = 0
        } }
        var i = 0, j = 0
        while i < owes.count && j < gets.count {
            let v = min(owes[i].1, gets[j].1)
            if v > 0 { out.append(GroupDebt(from: owes[i].0, to: gets[j].0, amount: Double(v) / 100)); owes[i].1 -= v; gets[j].1 -= v }
            if owes[i].1 == 0 { i += 1 } else if gets[j].1 == 0 { j += 1 }
        }
        return out
    }

    func name(_ id: String) -> String { id == me ? "You" : members.first { $0.id == id }?.name ?? "Someone" }
}

extension LocalEngine {
    private func bad(_ m: String) -> APIError { APIError(message: m) }
    private func newId() -> String { UUID().uuidString.lowercased() }
    private func euro(_ v: Double) -> String { String(format: "€%.2f", v) }

    private func group(_ id: String) throws -> Int {
        guard let i = data.groups?.firstIndex(where: { $0.id == id && $0.gone != true }) else { throw bad("That group is gone.") }
        return i
    }

    // MARK: Groups and people

    /// Friends can come later, with a link or by name.
    @discardableResult
    func addGroup(name: String, people: [String]) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines), me = newId()
        guard !n.isEmpty else { throw bad("Give the group a name.") }
        var g = SplitGroup(id: newId(), name: String(n.prefix(40)), me: me, members: [GroupMember(id: me, name: "You")], createdAt: Day.nowStamp())
        for p in people where !p.trimmingCharacters(in: .whitespaces).isEmpty { try Self.join(&g, p) }
        data.groups = (data.groups ?? []) + [g]
        try commit()
        return g.id
    }

    private static func join(_ g: inout SplitGroup, _ name: String) throws {
        let n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !n.isEmpty else { throw APIError(message: "Enter a name.") }
        if let i = g.members.firstIndex(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            guard g.members[i].gone == true else { throw APIError(message: "\(n) is already in this group.") }
            g.members[i].gone = nil; return
        }
        guard g.members.count < 50 else { throw APIError(message: "A group can have up to 50 people.") }
        g.members.append(GroupMember(id: UUID().uuidString.lowercased(), name: n))
    }

    func editGroup(_ id: String, name: String?, add: String?, rename: (String, String)?, remove: String?, paypal: String? = nil) throws {
        let i = try group(id)
        var g = data.groups![i]
        if let name { let n = name.trimmingCharacters(in: .whitespacesAndNewlines); guard !n.isEmpty else { throw bad("Give the group a name.") }; g.name = String(n.prefix(40)) }
        if let add { try Self.join(&g, add) }
        if let (who, new) = rename, who != g.me || g.share != nil, let m = g.members.firstIndex(where: { $0.id == who }) {
            let n = String(new.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !n.isEmpty else { throw bad("Enter a name.") }
            guard !g.members.contains(where: { $0.id != who && $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { throw bad("\(n) is already in this group.") }
            g.members[m].name = n
        }
        if let paypal, let m = g.members.firstIndex(where: { $0.id == g.me }) {
            let n = GroupMember.paypalName(paypal)
            guard n != nil || paypal.trimmingCharacters(in: .whitespaces).isEmpty else { throw bad("That isn't a PayPal.Me name. It's the part after paypal.me/.") }
            g.members[m].paypal = n
        }
        if let who = remove, who != g.me, let m = g.members.firstIndex(where: { $0.id == who }) {
            guard g.balances()[who, default: 0] == 0 else { throw bad("Settle up with \(g.members[m].name) first.") }
            if g.expenses.contains(where: { $0.payer == who || $0.shares[who] != nil }) || g.payments.contains(where: { $0.from == who || $0.to == who }) { g.members[m].gone = true }
            else { g.members.remove(at: m) }
        }
        data.groups![i] = g
        try commit()
    }

    /// Hides the group. Your part of its bills still counts as your spending, and your wallet doesn't change.
    func removeGroup(_ id: String) throws {
        let i = try group(id)
        data.groups![i].gone = true
        try commit()
    }

    // MARK: Bills

    /// Checks how a bill is shared and returns each person's part, to the cent.
    private func parts(_ g: SplitGroup, _ total: Double, weights: [String: Int]?, amounts: [String: Double]?) throws -> (shares: [String: Double], weights: [String: Int]?) {
        let known = Set(g.members.map(\.id))
        if let w = weights?.filter({ $0.value > 0 }) {
            guard !w.isEmpty, w.keys.allSatisfy(known.contains), w.values.allSatisfy({ $0 <= 100 }) else { throw bad("Choose who shares this.") }
            return (SplitGroup.divide(total, g.members.compactMap { m in w[m.id].map { (m.id, $0) } }), w)
        }
        let a = (amounts ?? [:]).mapValues(r2).filter { $0.value != 0 }
        guard !a.isEmpty, a.keys.allSatisfy(known.contains), a.values.allSatisfy({ $0 > 0 }) else { throw bad("Choose who shares this.") }
        let sum = r2(a.values.reduce(0, +))
        guard abs(sum - total) < 0.005 else { throw bad("The parts add up to \(euro(sum)), but the bill is \(euro(total)).") }
        return (a, nil)
    }

    /// Splits one of your own payments in a group. Your part counts as your spending; the others owe you theirs.
    func splitInGroup(_ groupId: String, txId: String, weights: [String: Int]?, amounts: [String: Double]?) throws {
        let gi = try group(groupId)
        guard let t = allTx().first(where: { $0.id == txId }) else { throw bad("That transaction is gone. Pull down to refresh.") }
        let total = r2(-t.paid)
        guard total > 0, ["needs", "wants"].contains(Categorize.group[t.category] ?? "") else { throw bad("Only money you spent can be split.") }
        guard t.source != "friend" else { throw bad("A friend already paid for this one.") }
        let g = data.groups![gi], (shares, w) = try parts(g, total, weights: weights, amounts: amounts)
        let owed = r2(total - (shares[g.me] ?? 0))
        guard owed > 0 else { throw bad("Choose at least one friend who shares this.") }
        var list = data.splits ?? []
        let i = list.firstIndex { $0.txId == txId }
        let sid = i.map { list[$0].id } ?? newId()
        // Already split: change that one, also when it moves to another group.
        var old: GroupExpense?
        for k in data.groups!.indices { if let e = data.groups![k].expenses.first(where: { $0.splitId == sid }) { old = e; data.groups![k].expenses.removeAll { $0.id == e.id } } }
        if let i { list[i].people = shares.count; list[i].owed = owed; list[i].total = total; list[i].with = g.name; list[i].group = groupId }
        else {
            list.append(BillSplit(id: sid, txId: txId, merchant: t.merchant, category: t.category, date: t.date, total: total, people: shares.count,
                                  owed: owed, with: g.name, createdAt: Day.nowStamp(), group: groupId))
        }
        data.splits = list
        data.groups![gi].expenses.append(GroupExpense(id: old?.id ?? newId(), title: t.merchant, category: t.category, date: t.date, total: total, payer: g.me,
                                                      shares: shares, weights: w, splitId: sid, createdAt: old?.createdAt ?? Day.nowStamp(), by: old?.by))
        try commit()
    }

    /// Something that isn't one of your bank payments: a friend paid, or you did in cash. With `id`, changes a bill a friend paid.
    func saveGroupExpense(_ groupId: String, id: String?, title: String, category: String, total: Double, date: String, payer: String,
                          weights: [String: Int]?, amounts: [String: Double]?) throws {
        let gi = try group(groupId), g = data.groups![gi]
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines), total = r2(total)
        guard !name.isEmpty else { throw bad("Enter what it was for.") }
        guard ["needs", "wants"].contains(Categorize.group[category] ?? ""), category != "pending" else { throw bad("Choose a category.") }
        guard total > 0, total <= 20000 else { throw bad("Enter how much it cost.") }
        guard Day.date(date) != nil, date <= Day.today else { throw bad("Choose a date that isn't in the future.") }
        guard g.members.contains(where: { $0.id == payer }) else { throw bad("Choose who paid.") }
        let (shares, w) = try parts(g, total, weights: weights, amounts: amounts)
        let old = id.flatMap { x in g.expenses.first { $0.id == x } }
        if id != nil && old == nil { throw bad("That bill is gone.") }
        guard old?.splitId == nil else { throw bad("Change this one from the payment itself.") }
        if payer == g.me && id == nil {
            guard r2(total - (shares[g.me] ?? 0)) > 0 else { throw bad("Choose at least one friend who shares this.") }
            let tx = newId()
            add(date, -total, name, "cash", hint: name, txId: tx, category: category)
            try splitInGroup(groupId, txId: tx, weights: weights, amounts: amounts)
            return
        }
        if let t = old?.txId { dropPart(t) }
        var tx: String?
        if payer != g.me, let mine = shares[g.me], mine > 0 {              // your part is your spending, in its own store and category
            let x = "friend:" + newId()
            add(date, -mine, name, "friend", hint: name, txId: x, category: category)
            if data.transactions.last?.merchant != name { data.storePicks = (data.storePicks ?? [:]).merging([x: name]) { _, b in b } }
            tx = x
        }
        data.groups![gi].expenses.removeAll { $0.id == old?.id }
        data.groups![gi].expenses.append(GroupExpense(id: old?.id ?? newId(), title: name, category: category, date: date, total: total, payer: payer,
                                                      shares: shares, weights: w, txId: tx, createdAt: old?.createdAt ?? Day.nowStamp(), by: old?.by))
        try commit()
    }

    func dropPart(_ txId: String) {
        data.transactions.removeAll { $0.id == txId }
        data.storePicks?[txId] = nil
    }

    /// Takes a bill out of the group. Your own payment then counts in full again; your part of a friend's goes away.
    func removeGroupExpense(_ groupId: String, _ id: String) throws {
        let gi = try group(groupId)
        guard let e = data.groups![gi].expenses.first(where: { $0.id == id }) else { throw bad("That bill is gone.") }
        if let t = e.txId { dropPart(t) }
        if let s = e.splitId { dropSplit(s) }
        data.groups![gi].expenses.removeAll { $0.id == id }
        try commit()
    }

    /// The payment or split behind a bill was removed: so is the bill.
    func dropGroupBills(splitId: String? = nil, txId: String? = nil) {
        for i in (data.groups ?? []).indices {
            data.groups![i].expenses.removeAll { (splitId != nil && $0.splitId == splitId) || (txId != nil && $0.txId == txId) }
        }
    }

    /// After a sync: a booked payment can cost a little more than when you split it (card fees). Everyone's part follows,
    /// or yours when you had typed the amounts.
    func updateGroupBills() {
        linkGroupBills()
        for gi in (data.groups ?? []).indices {
            for ei in data.groups![gi].expenses.indices {
                guard let sid = data.groups![gi].expenses[ei].splitId, let si = data.splits?.firstIndex(where: { $0.id == sid }) else { continue }
                let s = data.splits![si], g = data.groups![gi]
                var e = g.expenses[ei]
                e.title = s.merchant; e.date = s.date; e.category = s.category
                if abs(e.total - s.total) > 0.004 {
                    if let w = e.weights { e.shares = SplitGroup.divide(s.total, g.members.compactMap { m in w[m.id].map { (m.id, $0) } }); e.total = s.total }
                    else {
                        let mine = r2((e.shares[g.me] ?? 0) + s.total - e.total)
                        if mine >= 0 { e.shares[g.me] = mine > 0 ? mine : nil; e.total = s.total }
                    }
                }
                data.groups![gi].expenses[ei] = e
                data.splits![si].owed = r2(e.total - (e.shares[g.me] ?? 0))
            }
        }
    }

    // MARK: Settling up

    /// Someone paid someone back. With `txId` it's that bank payment, which then no longer counts as income or spending.
    func settleGroup(_ groupId: String, from: String, to: String, amount: Double, date: String, cash: Bool, txId: String?) throws {
        let gi = try group(groupId), g = data.groups![gi], v = r2(amount), known = Set(g.members.map(\.id))
        guard from != to, known.contains(from), known.contains(to) else { throw bad("Choose who paid whom.") }
        guard v > 0, v <= 20000 else { throw bad("Enter how much was paid.") }
        guard Day.date(date) != nil, date <= Day.today else { throw bad("Choose a date that isn't in the future.") }
        var p = GroupPayment(id: newId(), from: from, to: to, amount: v, date: date, cash: cash && txId == nil && (from == g.me || to == g.me), createdAt: Day.nowStamp())
        if let txId {
            guard !data.groups!.contains(where: { $0.payments.contains { $0.txId == txId } }) else { throw bad("That payment already settled something.") }
            guard let i = data.transactions.firstIndex(where: { $0.id == txId }) else { throw bad("That transaction is gone. Pull down to refresh.") }
            p.txId = txId; p.oldCategory = data.transactions[i].categoryOverride
            data.transactions[i].categoryOverride = "friends"
        }
        data.groups![gi].payments.append(p)
        try commit()
    }

    func undoGroupPayment(_ groupId: String, _ id: String) throws {
        let gi = try group(groupId)
        guard let p = data.groups![gi].payments.first(where: { $0.id == id }) else { return }
        giveBack(p)
        data.groups![gi].payments.removeAll { $0.id == id }
        try commit()
    }

    /// The bank payment behind a repayment is an ordinary payment again.
    func giveBack(_ p: GroupPayment) {
        if let t = p.txId, let i = data.transactions.firstIndex(where: { $0.id == t }) { data.transactions[i].categoryOverride = p.oldCategory }
    }

    func notForGroup(_ groupId: String, txId: String) throws {
        let gi = try group(groupId)
        data.groups![gi].notFor = (data.groups![gi].notFor ?? []) + [txId]
        try commit()
    }

    /// Bank payments that look like a friend settling up with you, or you with them: the friend's name is in it, and it's
    /// not more than what's owed.
    func groupMatches(_ g: SplitGroup, today: String = Day.today) -> [(debt: GroupDebt, tx: Tx)] {
        guard let start = g.expenses.map(\.date).min() else { return [] }
        let from = max(start, Day.add(today, days: -45)), done = Set((data.groups ?? []).flatMap { $0.payments.compactMap(\.txId) } + (g.notFor ?? []))
        func words(_ s: String) -> Set<String> {
            Set(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")).lowercased().split { !$0.isLetter }.map(String.init))
        }
        var used = Set<String>()
        return g.debts().compactMap { d in
            guard d.from == g.me || d.to == g.me, let friend = g.members.first(where: { $0.id == (d.from == g.me ? d.to : d.from) }) else { return nil }
            guard let first = friend.name.split(separator: " ").first.map({ words(String($0)) }), let w = first.first, w.count >= 3 else { return nil }
            let hit = allTx().first { t in
                t.date >= from && !t.pending && ["enablebanking", "csv"].contains(t.source) && !done.contains(t.id) && !used.contains(t.id) && t.people == nil
                    && (d.to == g.me ? t.paid > 0 : t.paid < 0) && abs(t.paid) <= d.amount + 0.004 && words(t.rawName + " " + t.merchant).contains(w)
            }
            return hit.map { used.insert($0.id); return (d, $0) }
        }
    }

    /// What friends added can be a payment your bank lists too: a bill you paid, or money that went between you. Those
    /// belong together, so nothing counts twice. Only when exactly one payment fits.
    func linkGroupBills() {
        guard (data.groups ?? []).contains(where: { $0.share != nil && $0.gone != true }) else { return }
        let bank = data.transactions.filter { ["enablebanking", "csv"].contains($0.source) && !$0.pending }
        let mine = bank + data.transactions.filter { $0.source == "cash" }          // a bill can be cash you logged already
        var taken = Set((data.splits ?? []).map(\.txId) + (data.groups ?? []).flatMap { $0.payments.compactMap(\.txId) })
        func near(_ a: String, _ b: String, _ before: Int, _ after: Int) -> Bool { a >= Day.add(b, days: -before) && a <= Day.add(b, days: after) }
        func words(_ s: String) -> Set<String> {
            Set(s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")).lowercased().split { !$0.isLetter }.map(String.init))
        }
        for gi in data.groups!.indices where data.groups![gi].share != nil && data.groups![gi].gone != true {
            let g = data.groups![gi]
            for (ei, e) in g.expenses.enumerated() where e.payer == g.me && e.splitId == nil && r2(e.total - (e.shares[g.me] ?? 0)) > 0 {
                let hits = mine.filter { t in !taken.contains(t.id) && abs(t.amount + e.total) < 0.005 && near(t.date, e.date, 1, 5) }
                guard hits.count == 1, let t = allTx().first(where: { $0.id == hits[0].id }), t.people == nil, ["needs", "wants"].contains(Categorize.group[t.category] ?? "") else { continue }
                tie(gi, ei, to: t)
                taken.insert(t.id)
            }
            for (pi, p) in g.payments.enumerated() where p.txId == nil && !p.cash && (p.from == g.me || p.to == g.me) {
                guard let friend = g.members.first(where: { $0.id == (p.from == g.me ? p.to : p.from) }), let w = friend.name.split(separator: " ").first.flatMap({ words(String($0)).first }), w.count >= 3 else { continue }
                let v = p.to == g.me ? p.amount : -p.amount
                let hits = bank.filter { t in !taken.contains(t.id) && abs(t.amount - v) < 0.005 && near(t.date, p.date, 5, 10) && words(t.rawName + " " + t.merchant).contains(w) }
                guard hits.count == 1, let i = data.transactions.firstIndex(where: { $0.id == hits[0].id }) else { continue }
                data.groups![gi].payments[pi].txId = hits[0].id
                data.groups![gi].payments[pi].oldCategory = data.transactions[i].categoryOverride
                data.transactions[i].categoryOverride = "friends"
                taken.insert(hits[0].id)
            }
        }
    }

    /// This bill is that payment of yours: only your part counts as your spending.
    private func tie(_ gi: Int, _ ei: Int, to t: Tx) {
        let g = data.groups![gi], e = g.expenses[ei], sid = newId()
        data.splits = (data.splits ?? []) + [BillSplit(id: sid, txId: t.id, merchant: t.merchant, category: t.category, date: t.date, total: e.total, people: max(2, e.shares.count),
                                                      owed: r2(e.total - (e.shares[g.me] ?? 0)), with: g.name, createdAt: Day.nowStamp(), group: g.id)]
        data.groups![gi].expenses[ei].splitId = sid
    }

    /// A friend added something you paid, and you paid it in cash: it leaves your wallet.
    func paidInCash(_ groupId: String, _ id: String) throws {
        let gi = try group(groupId), g = data.groups![gi]
        guard let ei = g.expenses.firstIndex(where: { $0.id == id }) else { throw bad("That bill is gone.") }
        let e = g.expenses[ei]
        guard e.payer == g.me, e.splitId == nil, r2(e.total - (e.shares[g.me] ?? 0)) > 0 else { throw bad("This bill already belongs to a payment.") }
        let tx = newId()
        add(min(e.date, Day.today), -e.total, e.title, "cash", hint: e.title, txId: tx, category: e.category)
        if data.transactions.last?.merchant != e.title { data.storePicks = (data.storePicks ?? [:]).merging([tx: e.title]) { _, b in b } }
        guard let t = allTx().first(where: { $0.id == tx }) else { throw bad("That didn't work. Try again.") }
        tie(gi, ei, to: t)
        try commit()
    }

    // MARK: For the screens

    func groupsJSON() -> [J] {
        let txs = Dictionary(allTx().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let paidWith = Dictionary((data.splits ?? []).map { ($0.id, $0.txId) }, uniquingKeysWith: { a, _ in a })
        return (data.groups ?? []).filter { $0.gone != true }.map { g -> J in
            let debts = g.debts(), bal = g.balances()
            let bills = g.expenses.sorted { $0.date != $1.date ? $0.date > $1.date : $0.createdAt > $1.createdAt }.map { e -> J in
                let id = e.splitId.flatMap { paidWith[$0] } ?? e.txId, t = id.flatMap { txs[$0] }, mine = e.shares[g.me] ?? 0
                return ["id": e.id, "title": t?.merchant ?? e.title, "raw_name": t?.rawName ?? e.title, "category": t?.category ?? e.category, "date": t?.date ?? e.date,
                        "total": e.total, "payer": e.payer, "shares": e.shares, "weights": e.weights ?? NSNull(), "tx_id": id ?? NSNull(),
                        "effect": r2(e.payer == g.me ? e.total - mine : -mine), "added": e.createdAt]
            }
            let paid = g.payments.sorted { $0.date != $1.date ? $0.date > $1.date : $0.createdAt > $1.createdAt }.map { p -> J in
                ["id": p.id, "from": p.from, "to": p.to, "amount": p.amount, "date": p.date, "cash": p.cash, "bank": p.txId != nil]
            }
            return ["id": g.id, "name": g.name, "me": g.me, "link": groupLink(g) ?? NSNull(), "my_name": g.members.first { $0.id == g.me }?.name ?? "You",
                    "members": g.members.map { ["id": $0.id, "name": g.name($0.id), "gone": $0.gone ?? false, "joined": $0.joined ?? false, "paypal": $0.paypal ?? NSNull(), "balance": Double(bal[$0.id] ?? 0) / 100] as J },
                    "expenses": bills, "payments": paid, "debts": debts.map { ["from": $0.from, "to": $0.to, "amount": $0.amount] as J },
                    "get_back": r2(debts.filter { $0.to == g.me }.reduce(0) { $0 + $1.amount }), "owe": r2(debts.filter { $0.from == g.me }.reduce(0) { $0 + $1.amount }),
                    "last_used": g.expenses.map(\.createdAt).max() ?? g.createdAt,
                    "matches": groupMatches(g).map { ["from": $0.debt.from, "to": $0.debt.to, "owed": $0.debt.amount, "tx_id": $0.tx.id, "amount": abs($0.tx.paid), "date": $0.tx.date] as J }]
        }
    }

    /// Cash that came in and went out of your wallet to settle up, deleted groups included.
    func groupCash(_ start: String, _ end: String) -> (got: Double, gave: Double) {
        var got = 0.0, gave = 0.0
        for g in data.groups ?? [] { for p in g.payments where p.cash && p.date >= start && p.date <= end { if p.to == g.me { got += p.amount } else if p.from == g.me { gave += p.amount } } }
        return (got, gave)
    }
}
