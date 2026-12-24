import CryptoKit
import Foundation

/// One thing in a shared group, the way every phone in it sees it: its name, a person, a bill or a repayment. Amounts
/// are in cents. Your bank details never go in here: friends see what a bill was for, the date, the amount and the parts.
struct ShareRecord: Codable, Hashable {
    var k: String                   // g: the group's name, m: person, e: bill, p: repayment
    var t: Int64 = 0                // when it last changed (milliseconds); the newest version wins on every phone
    var v: String = ""              // the phone that changed it, to settle a tie
    var x: Bool?                    // deleted
    var n: String?                  // name or title
    var l: Bool?                    // person: left the group
    var j: Bool?                    // person: has it on their own phone
    var pp: String?                 // person: their paypal.me name
    var c: String?                  // category
    var d: String?                  // date
    var a: Int?                     // amount
    var f: String?                  // who paid
    var o: String?                  // repayment: to whom
    var s: [String: Int]?           // everyone's part
    var w: [String: Int]?           // shares, when it wasn't split by typed amounts
    var h: Bool?                    // repayment in cash
    var b: String?                  // the person who added it
    var at: String?                 // when it was added

    func same(_ r: ShareRecord?) -> Bool {
        guard var r else { return false }
        r.t = t; r.v = v
        return r == self
    }
    func beats(_ r: ShareRecord?) -> Bool { r.map { t != $0.t ? t > $0.t : v > $0.v } ?? true }

    /// Whether it makes sense. What doesn't is left alone: not shown, not counted, not deleted.
    func usable(_ all: [String: ShareRecord]) -> Bool {
        func person(_ id: String?) -> Bool { id.flatMap { all[$0] }?.k == "m" }
        func short(_ s: String?) -> Bool { s.map { !$0.isEmpty && $0.count <= 120 } ?? false }
        func day(_ s: String?) -> Bool { s.map { $0.count == 10 && Day.date($0) != nil } ?? false }
        if x == true { return true }
        guard (at?.count ?? 0) <= 40 else { return false }
        switch k {
        case "g", "m": return short(n)
        case "e":
            guard let a, let s, short(n), short(c), day(d), person(f), a > 0, a <= 2_000_000 else { return false }
            if let w, !w.allSatisfy({ person($0.key) && (1...100).contains($0.value) }) { return false }
            return !s.isEmpty && s.count <= 50 && s.values.allSatisfy { $0 > 0 && $0 <= a } && s.keys.allSatisfy(person) && s.values.reduce(0, +) == a
        case "p":
            guard let a, day(d), person(f), person(o), f != o else { return false }
            return a > 0 && a <= 2_000_000
        default: return false       // from a newer version of Aeonic
        }
    }
}

/// What this phone knows about a shared group.
struct GroupShare: Codable, Hashable {
    var secret: String                          // the end of the link; everything is locked with it
    var base: [String: ShareRecord] = [:]       // the group as last seen and sent
    var rev: String?                            // which version is online
    var sent = false                            // everything here is online too
    var server: String?                         // where that is; nil: the first server
}

/// Everything in a shared group is locked on the phone before it leaves it. The key comes from the link, which only the
/// people in the group have: whoever runs the server can't read any of it.
struct GroupLock {
    let box: String                 // where it's kept online
    private let key: SymmetricKey

    init?(secret: String) {
        guard secret.count == 43, secret.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        box = SHA256.hash(data: Data(("aeonic box " + secret).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        key = SymmetricKey(data: SHA256.hash(data: Data(("aeonic key " + secret).utf8)))
    }
    static func newSecret() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    /// The secret in a link, however it was sent: the whole link, the app's own version of it, or a message around it.
    static func secret(in text: String) -> String? {
        for part in text.split(whereSeparator: { $0.isWhitespace }) {
            if let i = part.lastIndex(of: "#") { let s = String(part[part.index(after: i)...].prefix(43)); if GroupLock(secret: s) != nil { return s } }
        }
        return nil
    }

    func close(_ r: [String: ShareRecord]) throws -> String {
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        guard let b = try AES.GCM.seal(enc.encode(r), using: key, authenticating: Data(box.utf8)).combined else { throw APIError(message: "Couldn't lock the group.") }
        return b.base64EncodedString()
    }
    func open(_ s: String) throws -> [String: ShareRecord] {
        guard let d = Data(base64Encoded: s), let b = try? AES.GCM.SealedBox(combined: d), let plain = try? AES.GCM.open(b, using: key, authenticating: Data(box.utf8)),
              let r = try? JSONDecoder().decode([String: ShareRecord].self, from: plain) else { throw APIError(message: "This link doesn't open the group. Ask for a new one.") }
        return r
    }
}

/// The place online that passes locked groups from phone to phone. Everyone with the public beta can use it, within limits.
/// To use your own, change the address here.
struct GroupServer: Codable {
    var url: String
    var name: String? { nil }       // the first server

    nonisolated(unsafe) static var current: GroupServer? = GroupServer(url: "https://aeonic-groups.aeonic-groups.workers.dev")
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: c)
    }()

    enum Got { case same, none, new(rev: String, box: String) }
    private struct Box: Codable { var rev: String?; var box: String? }

    private func call(_ method: String, _ id: String, rev: String? = nil, body: Box? = nil) async throws -> (Int, Box?) {
        var c = URLComponents(string: url + "/api/box")
        c?.queryItems = [URLQueryItem(name: "id", value: id)] + (rev.map { [URLQueryItem(name: "rev", value: $0)] } ?? [])
        let query = c?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c?.percentEncodedQuery = query
        guard let u = c?.url else { throw APIError(message: "Sharing isn't set up.") }
        var r = URLRequest(url: u); r.httpMethod = method
        if let body { r.httpBody = try JSONEncoder().encode(body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        do {
            let (d, resp) = try await Self.session.data(for: r)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, try? JSONDecoder().decode(Box.self, from: d))
        } catch { throw APIError(message: "No connection. Your group is saved on this iPhone and updates when you're back online.") }
    }
    private func failed(_ code: Int) -> APIError { APIError(message: "Shared groups can't update right now (\(code)). Everything is still on your iPhone.") }

    func get(_ id: String, rev: String?) async throws -> Got {
        let (code, b) = try await call("GET", id, rev: rev)
        switch code {
        case 204: return .same
        case 404: return .none
        case 200: if let r = b?.rev, let x = b?.box { return .new(rev: r, box: x) }; throw failed(code)
        default: throw failed(code)
        }
    }
    /// The new version's name, or nil when someone else was faster.
    func put(_ id: String, rev: String?, box: String) async throws -> String? {
        let (code, b) = try await call("PUT", id, body: Box(rev: rev, box: box))
        if code == 409 { return nil }
        if code == 429 { throw APIError(message: rev == nil ? "Too many new groups are being shared right now. Try again in a minute or tomorrow." : "Shared groups are busy. Everything is still on your iPhone, and Aeonic tries again later.") }
        guard code == 200, let r = b?.rev else { throw failed(code) }
        return r
    }
    /// Only works with the group's newest version, so it's looked up first.
    func delete(_ id: String) async throws {
        for _ in 0..<5 {
            guard case .new(let rev, _) = try await get(id, rev: nil) else { return }
            let (code, _) = try await call("DELETE", id, rev: rev)
            if code == 200 || code == 404 { return }
            guard code == 409 else { throw failed(code) }
        }
        throw APIError(message: "Shared groups are busy. Try again in a moment.")
    }
}

extension GroupShare {
    /// Puts together what changed here since last time with what others changed. The same on every phone, in any order.
    static func merge(base: [String: ShareRecord], here: [String: ShareRecord], online: [String: ShareRecord], now: Int64, phone: String) -> [String: ShareRecord] {
        var out = base
        for (id, r) in here where !r.same(base[id]) {
            var r = r
            r.t = max(now, (base[id]?.t ?? 0) + 1); r.v = phone
            out[id] = r
        }
        for (id, r) in base where r.x != true && here[id] == nil && r.usable(base) {
            out[id] = ShareRecord(k: r.k, t: max(now, r.t + 1), v: phone, x: true)
        }
        for (id, r) in online where r.beats(out[id]) { out[id] = r }
        return out
    }
}

extension LocalEngine {
    private func bad(_ m: String) -> APIError { APIError(message: m) }
    /// Tells this phone's changes from everyone else's.
    static func phoneName() -> String {
        if let p = UserDefaults.standard.string(forKey: "groupPhone") { return p }
        let p = String(UUID().uuidString.lowercased().prefix(8)); UserDefaults.standard.set(p, forKey: "groupPhone"); return p
    }
    private static func cents(_ v: Double) -> Int { Int((v * 100).rounded()) }

    func groupLink(_ g: SplitGroup) -> String? { g.share.flatMap { s in GroupServer.current.map { "\($0.url)/#\(s.secret)" } } }

    /// This phone's group, the way friends see it.
    func shareRecords(_ g: SplitGroup) -> [String: ShareRecord] {
        var out = ["name": ShareRecord(k: "g", n: g.name)]
        for m in g.members { out[m.id] = ShareRecord(k: "m", n: m.name, l: m.gone == true ? true : nil, j: m.joined == true ? true : nil, pp: m.paypal) }
        for e in g.expenses {
            out[e.id] = ShareRecord(k: "e", n: String(e.title.prefix(80)), c: Self.plain(e.category), d: e.date, a: Self.cents(e.total), f: e.payer, s: e.shares.mapValues(Self.cents).filter { $0.value > 0 },
                                    w: e.weights, b: e.by ?? g.me, at: e.createdAt)
        }
        for p in g.payments { out[p.id] = ShareRecord(k: "p", d: p.date, a: Self.cents(p.amount), f: p.from, o: p.to, h: p.cash ? true : nil, b: p.by ?? g.me, at: p.createdAt) }
        return out
    }

    /// Friends don't have your own categories, so those go out as Other.
    private static func plain(_ c: String) -> String { Categorize.base.contains { $0.id == c } ? c : "other" }

    /// Takes over what others changed, and says what that was. False when you're no longer in the group.
    private func take(_ gi: Int, _ all: [String: ShareRecord], _ news: inout [String]) -> Bool {
        let here = shareRecords(data.groups![gi]), me = data.groups![gi].me
        let changed = all.filter { id, r in r.usable(all) && !(r.x == true && here[id] == nil) && !r.same(here[id]) }.sorted { ($0.value.at ?? "", $0.key) < ($1.value.at ?? "", $1.key) }
        guard !changed.isEmpty else { return true }
        if let n = changed.first(where: { $0.key == "name" })?.value.n { data.groups![gi].name = String(n.prefix(40)) }
        let group = data.groups![gi].name
        if let r = all[me], r.x == true || r.l == true { news.append("You're no longer in \(group). It stays here, but doesn't update"); return false }
        func euro(_ v: Double) -> String { String(format: "€%.2f", v) }
        func say(_ by: String?, _ s: String) { if by != me { news.append((by.map { data.groups![gi].name($0) } ?? "Someone") + s) } }

        for (id, r) in changed where r.k == "m" {
            let i = data.groups![gi].members.firstIndex { $0.id == id }
            if r.x == true {            // removed; whoever is still part of a bill stays with their name
                guard let i else { continue }
                if all.values.contains(where: { $0.x != true && ($0.f == id || $0.o == id || $0.s?[id] != nil) }) { data.groups![gi].members[i].gone = true } else { data.groups![gi].members.remove(at: i) }
                continue
            }
            let m = GroupMember(id: id, name: String(r.n!.prefix(40)), gone: r.l, joined: r.j, paypal: GroupMember.paypalName(r.pp))
            if id != me && m.joined == true && i.map({ data.groups![gi].members[$0].joined != true }) ?? true { news.append("\(m.name) joined \(group)") }
            if let i { data.groups![gi].members[i] = m } else { data.groups![gi].members.append(m) }
        }
        for (id, r) in changed where r.k == "e" {
            let old = data.groups![gi].expenses.first { $0.id == id }
            data.groups![gi].expenses.removeAll { $0.id == id }
            guard r.x != true, let a = r.a, let s = r.s, let payer = r.f, let title = r.n, let day = r.d, let c = r.c else {
                if let t = old?.txId { dropPart(t) }
                if let s = old?.splitId { dropSplit(s) }
                if let old { news.append("\(old.title) was removed from \(group)") }
                continue
            }
            var e = GroupExpense(id: id, title: String(title.prefix(80)), category: old.map { Self.plain($0.category) == c } == true ? old!.category : Self.plain(c), date: day, total: Double(a) / 100,
                                 payer: payer, shares: s.mapValues { Double($0) / 100 }, weights: r.w, createdAt: r.at ?? old?.createdAt ?? Day.nowStamp(), by: r.b)
            let mine = e.shares[me] ?? 0
            if payer == me, mine < e.total, let sid = old?.splitId, let i = data.splits?.firstIndex(where: { $0.id == sid }) {
                e.splitId = sid             // your own payment: only the parts change
                // A friend typed another total and parts that don't fit what you really paid: it stays as it was.
                if let old, e.weights == nil, r2(mine + data.splits![i].total - e.total) < 0 { e.total = old.total; e.shares = old.shares; e.weights = old.weights }
                data.splits![i].owed = r2(data.splits![i].total - (e.shares[me] ?? 0)); data.splits![i].people = max(2, e.shares.count)
            } else if let sid = old?.splitId { dropSplit(sid) }
            if payer != me && mine > 0 {    // your part of it is your spending
                let tx = old?.txId ?? "friend:" + UUID().uuidString.lowercased()
                add(min(day, Day.today), -mine, e.title, "friend", hint: e.title, txId: tx, category: e.category == "other" ? nil : e.category)        // Other: Aeonic may know better
                if let i = data.transactions.firstIndex(where: { $0.id == tx }) {
                    if let old, old.category != e.category { data.transactions[i].categoryOverride = e.category }
                    var picks = data.storePicks ?? [:]
                    picks[tx] = data.transactions[i].merchant == e.title ? nil : e.title
                    data.storePicks = picks
                }
                e.txId = tx
            } else if let t = old?.txId { dropPart(t) }
            data.groups![gi].expenses.append(e)
            let part = payer == me ? ", paid by you" : mine > 0 ? ", your part is \(euro(mine))" : ""
            if let old { if old.total != e.total || old.shares[me] != e.shares[me] { news.append("\(e.title) changed in \(group): \(euro(e.total))\(part)") } }
            else { say(r.b, " added \(e.title) in \(group): \(euro(e.total))\(part)") }
        }
        for (id, r) in changed where r.k == "p" {
            let old = data.groups![gi].payments.first { $0.id == id }
            guard r.x != true, let a = r.a, let from = r.f, let to = r.o, let day = r.d else {
                if let old { giveBack(old); data.groups![gi].payments.removeAll { $0.id == id }; if old.from == me || old.to == me { news.append("A repayment of \(euro(old.amount)) was removed from \(group)") } }
                continue
            }
            var p = GroupPayment(id: id, from: from, to: to, amount: Double(a) / 100, date: day, cash: r.h == true, createdAt: r.at ?? old?.createdAt ?? Day.nowStamp(), by: r.b)
            if let old, old.amount == p.amount { p.txId = old.txId; p.oldCategory = old.oldCategory } else if let old { giveBack(old) }
            data.groups![gi].payments.removeAll { $0.id == id }
            data.groups![gi].payments.append(p)
            if old == nil && (from == me || to == me) { say(from == me ? to : from, from == me ? " got \(euro(p.amount)) from you in \(group)" : " paid you \(euro(p.amount)) in \(group)") }
        }
        updateGroupBills()
        return true
    }

    // MARK: Sending and getting

    var sharesGroups: Bool { (data.groups ?? []).contains { $0.share != nil && $0.gone != true } }
    /// Something here that friends don't have yet.
    var groupsWaiting: Bool {
        (data.groups ?? []).contains { g in g.gone != true && g.share.map { !$0.sent || Self.unsent(g, $0, shareRecords(g)) } ?? false }
    }
    private static func unsent(_ g: SplitGroup, _ s: GroupShare, _ here: [String: ShareRecord]) -> Bool {
        here.contains { !$0.value.same(s.base[$0.key]) } || s.base.contains { $0.value.x != true && here[$0.key] == nil && $0.value.usable(s.base) }
    }

    /// Brings one group up to date: what others did comes in, what you did goes out.
    private func syncGroup(_ id: String, _ news: inout [String], _ changed: inout Bool) async throws {
        guard let server = GroupServer.current else { return }
        // The groups moved to another server: this phone brings its copy along, and the link stays the same.
        if let i = data.groups?.firstIndex(where: { $0.id == id }), let s = data.groups![i].share, s.server != server.name {
            data.groups![i].share!.server = server.name; data.groups![i].share!.rev = nil; data.groups![i].share!.sent = false
            try commit()
        }
        for _ in 0..<8 {
            guard let share = data.groups?.first(where: { $0.id == id })?.share, let lock = GroupLock(secret: share.secret) else { return }
            let got = try await server.get(lock.box, rev: share.sent ? share.rev : nil)
            // Something may have happened while that was on its way.
            guard let gi = data.groups?.firstIndex(where: { $0.id == id }), var s = data.groups![gi].share else { return }
            guard s == share else { continue }
            var online = s.base
            switch got {
            case .same: break
            case .new(let rev, let box): online = try lock.open(box); s.rev = rev
            case .none:
                online = [:]
                if s.rev != nil {               // it was there before: someone turned the link off
                    data.groups![gi].share = nil; changed = true
                    try commit()
                    news.append("The link for \(data.groups![gi].name) was turned off. It stays here, but doesn't update"); return
                }
            }
            let before = data.groups![gi]
            let all = GroupShare.merge(base: s.base, here: shareRecords(before), online: online, now: Int64(Date().timeIntervalSince1970 * 1000), phone: groupPhone)
            guard take(gi, all, &news) else { data.groups![gi].share = nil; changed = true; try commit(); return }
            if data.groups![gi] != before { changed = true }
            s.base = all; s.sent = all == online
            if data.groups![gi] != before || s != share { data.groups![gi].share = s; try commit() }
            if s.sent {
                if Self.unsent(data.groups![gi], s, shareRecords(data.groups![gi])) { continue }
                return
            }
            guard let rev = try await server.put(lock.box, rev: s.rev, box: lock.close(all)) else { continue }     // someone was faster: once more
            guard let i = data.groups?.firstIndex(where: { $0.id == id }), let now = data.groups![i].share, now.base == all else { continue }
            data.groups![i].share!.rev = rev; data.groups![i].share!.sent = true
            try commit()
            if !Self.unsent(data.groups![i], data.groups![i].share!, shareRecords(data.groups![i])) { return }
        }
        throw bad("Shared groups are busy. Aeonic tries again in a moment.")
    }

    /// Brings every shared group up to date.
    func syncGroups() async -> (news: [String], changed: Bool, error: String?) {
        if groupsBusy { groupsAgain = true; return ([], false, nil) }
        groupsBusy = true; defer { groupsBusy = false }
        var news: [String] = [], changed = false, error: String?
        repeat {
            groupsAgain = false; error = nil
            for g in (data.groups ?? []) where g.share != nil && g.gone != true {
                do { try await syncGroup(g.id, &news, &changed) } catch let e { error = e.localizedDescription }
            }
        } while groupsAgain && error == nil
        return (news, changed, error)
    }

    /// Makes the link for a group. `name` is what friends see you as.
    func shareGroup(_ id: String, name: String) async throws -> String {
        guard GroupServer.current != nil else { throw bad("Sharing isn't set up.") }
        guard let gi = data.groups?.firstIndex(where: { $0.id == id && $0.gone != true }) else { throw bad("That group is gone.") }
        if data.groups![gi].share == nil {
            let g = data.groups![gi], n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !n.isEmpty else { throw bad("Enter your name.") }
            guard !g.members.contains(where: { $0.id != g.me && $0.gone != true && $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { throw bad("Someone in the group is already called \(n).") }
            if let m = g.members.firstIndex(where: { $0.id == g.me }) { data.groups![gi].members[m].name = n; data.groups![gi].members[m].joined = true }
            data.groups![gi].share = GroupShare(secret: GroupLock.newSecret(), server: GroupServer.current?.name)
            do { var n: [String] = [], c = false; try await syncGroup(id, &n, &c) } catch {
                if let i = data.groups?.firstIndex(where: { $0.id == id }) { data.groups![i].share = nil; try commit() }     // no link that goes nowhere
                throw error
            }
        }
        guard let g = data.groups?.first(where: { $0.id == id }), let link = groupLink(g) else { throw bad("Couldn't make the link. Try again.") }
        return link
    }

    /// Turns the link off for everyone. The group stays on each phone as it is, but no longer updates.
    func unshareGroup(_ id: String) async throws {
        guard let server = GroupServer.current, let s = data.groups?.first(where: { $0.id == id })?.share, let lock = GroupLock(secret: s.secret) else { return }
        try await server.delete(lock.box)
        if let i = data.groups?.firstIndex(where: { $0.id == id }) { data.groups![i].share = nil; try commit() }
    }

    private func fetch(_ text: String) async throws -> (String, String, [String: ShareRecord]) {
        guard let server = GroupServer.current else { throw bad("Sharing isn't set up.") }
        guard let secret = GroupLock.secret(in: text), let lock = GroupLock(secret: secret) else { throw bad("That isn't a link to a group.") }
        guard case .new(let rev, let box) = try await server.get(lock.box, rev: nil) else { throw bad("This link was turned off. Ask for a new one.") }
        return (secret, rev, try lock.open(box))
    }

    /// What a link leads to, before you join.
    func lookAtLink(_ text: String) async throws -> J {
        if let s = GroupLock.secret(in: text), let g = data.groups?.first(where: { $0.share?.secret == s && $0.gone != true }) { return ["name": g.name, "group": g.id, "people": [J]()] }
        let (_, _, all) = try await fetch(text)
        let people = all.filter { $0.value.k == "m" && $0.value.l != true && $0.value.usable(all) }.sorted { ($0.value.n!, $0.key) < ($1.value.n!, $1.key) }
        let before = known(in: all).map { data.groups![$0].me }        // you had it on this iPhone: the same person again
        return ["name": all["name"]?.n ?? "Group", "group": NSNull(), "me": before.flatMap { me in people.contains { $0.key == me } ? me : nil } ?? NSNull(), "people": people.map { ["id": $0.key, "name": $0.value.n!, "joined": $0.value.j ?? false] as J }]
    }

    /// A group you deleted, or whose link was turned off, that a new link leads back to.
    private func known(in all: [String: ShareRecord]) -> Int? {
        data.groups?.lastIndex { ($0.gone == true || $0.share == nil) && all[$0.me]?.k == "m" }
    }

    /// Joins the group behind a link, as one of the people in it or as someone new. A group that's still on this iPhone
    /// from before goes on where it was, so your part of its bills doesn't count twice.
    func joinGroup(_ text: String, member: String?, name: String) async throws -> String {
        let (secret, rev, all) = try await fetch(text)
        if let g = data.groups?.first(where: { $0.share?.secret == secret && $0.gone != true }) { return g.id }
        if let i = known(in: all), case let me = data.groups![i].me, member == me || member == nil && (all[me]?.l == true || all[me]?.x == true) {
            let new = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            if member == nil && all.contains(where: { $0.key != me && $0.value.k == "m" && $0.value.l != true && $0.value.n?.caseInsensitiveCompare(new) == .orderedSame }) {
                throw bad("Someone in the group is already called \(new). If that's you, choose it from the list.")
            }
            var now = all
            if all[me]?.x == true { now[me] = nil } else { now[me]?.l = nil }
            data.groups![i].gone = nil
            data.groups![i].share = GroupShare(secret: secret, base: all, rev: rev, sent: true, server: GroupServer.current?.name)
            var known: [String] = []
            _ = take(i, now, &known)
            if let m = data.groups![i].members.firstIndex(where: { $0.id == me }) { data.groups![i].members[m].joined = true; data.groups![i].members[m].gone = nil; if member == nil && !new.isEmpty { data.groups![i].members[m].name = new } }
            try commit()
            let id = data.groups![i].id
            var n: [String] = [], c = false
            try? await syncGroup(id, &n, &c)
            return id
        }
        var g = SplitGroup(id: UUID().uuidString.lowercased(), name: "Group", me: "", members: [], createdAt: Day.nowStamp())
        if let member, all[member]?.k == "m" { g.me = member } else {
            let n = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            guard !n.isEmpty else { throw bad("Enter your name.") }
            guard !all.values.contains(where: { $0.k == "m" && $0.l != true && $0.n?.caseInsensitiveCompare(n) == .orderedSame }) else { throw bad("Someone in the group is already called \(n). If that's you, choose it from the list.") }
            g.me = UUID().uuidString.lowercased()
        }
        data.groups = (data.groups ?? []) + [g]
        let gi = data.groups!.count - 1
        var known: [String] = []
        data.groups![gi].share = GroupShare(secret: secret, base: all, rev: rev, sent: true, server: GroupServer.current?.name)
        _ = take(gi, all, &known)
        if let m = data.groups![gi].members.firstIndex(where: { $0.id == g.me }) { data.groups![gi].members[m].joined = true; data.groups![gi].members[m].gone = nil }
        else { data.groups![gi].members.append(GroupMember(id: g.me, name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)), joined: true)) }
        try commit()
        var n: [String] = [], c = false
        try? await syncGroup(g.id, &n, &c)      // offline now: it goes out later
        return g.id
    }
}
