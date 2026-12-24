import Foundation

/// How often something is paid.
enum Every: String, Codable, CaseIterable {
    case week, twoWeeks = "two_weeks", month, quarter, halfYear = "half_year", year

    var months: Int? { switch self { case .week, .twoWeeks: nil; case .month: 1; case .quarter: 3; case .halfYear: 6; case .year: 12 } }
    var days: Int { switch self { case .week: 7; case .twoWeeks: 14; case .month: 30; case .quarter: 91; case .halfYear: 182; case .year: 365 } }
    /// The days that can lie between two payments: months differ in length, and banks wait for weekends and holidays.
    var gap: ClosedRange<Int> { switch self { case .week: 6...8; case .twoWeeks: 13...15; case .month: 26...36; case .quarter: 84...98; case .halfYear: 170...196; case .year: 350...380 } }
    /// How late a payment can be before it has probably ended.
    var grace: Int { switch self { case .week: 3; case .twoWeeks: 5; case .month: 10; case .quarter: 20; case .halfYear: 30; case .year: 45 } }
    func perMonth(_ amount: Double) -> Double { months.map { amount / Double($0) } ?? amount * 365.25 / 12 / Double(days) }

    /// The payment after `last`, normally made on the `day`th. It can have come a little early or late, so what counts is
    /// the first planned day that's clearly after it.
    func next(after last: String, day: Int) -> String {
        guard let step = months else { return Day.add(last, days: days) }
        for k in 0...2 {
            let m = AskPeriod.shift(String(last.prefix(7)), k * step), end = Day.monthBounds(m).1
            let d = min(String(format: "%@-%02d", m, day), end)
            if Day.between(last, d) > days / 2 { return d }
        }
        return Day.add(last, days: days)
    }
}

/// What you changed about a regular payment, or one you added yourself.
struct RegularChoice: Codable, Hashable {
    var id: String
    var name: String?           // only for your own
    var category: String?
    var amount: Double?
    var every: Every?
    var next: String?           // the day you said it's next due; counted on from there
    var hidden: Bool?           // "not a regular payment"
}

/// Something you pay again and again.
struct Regular {
    enum State: String { case due, late, onItsWay = "on_its_way", ended }
    var id: String
    var name: String
    var raw: String?            // the bank's text, for the logo
    var category: String
    var amount: Double
    var every: Every
    var last: String?
    var next: String
    var state = State.due
    var varies = false          // not the same amount every time
    var guessed = false         // paid once so far; it's a known subscription
    var own = false
    var history: [(date: String, amount: Double)] = []

    var json: J {
        ["id": id, "name": name, "raw": raw ?? NSNull(), "category": category, "amount": amount, "every": every.rawValue, "last": last ?? NSNull(), "next": next, "state": state.rawValue,
         "monthly": r2(every.perMonth(amount)), "varies": varies, "guessed": guessed, "own": own, "history": history.map { ["date": $0.date, "amount": $0.amount] as J }]
    }
}

/// Days banks move no money: weekends and the European bank holidays.
enum BankDay {
    static func closed(_ d: String) -> Bool {
        guard let x = Day.date(d) else { return false }
        if [1, 7].contains(Day.cal.component(.weekday, from: x)) { return true }
        if ["01-01", "05-01", "12-25", "12-26"].contains(String(d.suffix(5))) { return true }
        let easter = easterSunday(Int(d.prefix(4)) ?? 2000)
        return d == Day.add(easter, days: -2) || d == Day.add(easter, days: 1)
    }
    static func onOrAfter(_ d: String) -> String {
        var x = d
        while closed(x) { x = Day.add(x, days: 1) }
        return x
    }
    static func easterSunday(_ y: Int) -> String {
        let a = y % 19, b = y / 100, c = y % 100, h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7, m = (a + 11 * h + 22 * l) / 451, n = h + l - 7 * m + 114
        return String(format: "%04d-%02d-%02d", y, n / 31, n % 31 + 1)
    }
}

extension LocalEngine {
    private static let contracts: Set<String> = ["housing", "phone", "subs", "insurance"]
    private static let daily: Set<String> = ["groceries", "dining", "drugstore", "shopping", "fun", "cashout", "friends", "income", "pending"]

    /// Everything you pay again and again, the next one first. Found in your payments, with what you changed or added.
    func regulars(_ today: String = Day.today) -> [Regular] {
        let rows = allTx().filter { $0.paid < 0 && $0.date <= today && $0.date >= Day.add(today, days: -800) }
        let booked = rows.filter { t in
            !t.pending && t.source != "friend" && !["Card payment", "Bank transfer", "Cash", "Unknown"].contains(t.merchant)
                && t.merchant.range(of: #"\b(atm|bank|card) fee"#, options: [.regularExpression, .caseInsensitive]) == nil
                && (!Self.daily.contains(t.category) || Categorize.kindOfStore[t.merchant] == "sub")
        }
        var found: [Regular] = []
        for (store, list) in Dictionary(grouping: booked, by: \.merchant) {
            let ts = Array(list.sorted { ($0.date, $0.createdAt) < ($1.date, $1.createdAt) })
            if let r = series(store, store, ts, exact: false, today: today) { found.append(r); continue }
            // A store you also buy other things from: look at each amount on its own.
            var groups: [[Tx]] = []
            for t in ts.sorted(by: { $0.paid > $1.paid }) {
                if let l = groups.last?.last, abs(t.paid - l.paid) <= max(0.05, -l.paid * 0.02) { groups[groups.count - 1].append(t) } else { groups.append([t]) }
            }
            for g in groups where g.count > 1 {
                if let r = series("\(store)|\(Int((-g[0].paid).rounded()))", store, g.sorted { $0.date < $1.date }, exact: true, today: today) { found.append(r) }
            }
        }
        found = withChoices(found, rows, today)
        // Left your account already, but not booked yet. Each unbooked payment belongs to one at most.
        var waiting = rows.filter { $0.pending && $0.date >= Day.add(today, days: -10) }
        for i in found.indices where found[i].state != .ended && Day.between(today, found[i].next) <= 6 {
            let r = found[i]
            guard let w = waiting.firstIndex(where: { ($0.merchant == r.name || ["Card payment", "Bank transfer"].contains($0.merchant)) && abs(-$0.paid - r.amount) <= max(0.02, r.amount * (r.varies && $0.merchant == r.name ? 0.35 : 0.03)) }) else { continue }
            found[i].state = .onItsWay; found[i].next = waiting[w].date
            waiting.remove(at: w)
        }
        return found.sorted { $0.next != $1.next ? $0.next < $1.next : $0.amount != $1.amount ? $0.amount > $1.amount : $0.name < $1.name }
    }

    /// Whether these payments follow a rhythm up to the latest one.
    private func series(_ id: String, _ store: String, _ ts: [Tx], exact: Bool, today: String) -> Regular? {
        guard let last = ts.last else { return nil }
        let cat = last.category, contract = Self.contracts.contains(cat), sub = Categorize.kindOfStore[store] == "sub", latest = -last.paid
        func close(_ a: Double, _ share: Double) -> Bool { abs(a - latest) <= max(0.05, latest * share) }
        var run = [last], every: Every?
        for t in ts.dropLast().reversed() {
            let gap = Day.between(t.date, run[0].date)
            if every == nil { every = Every.allCases.first { $0.gap.contains(gap) } ?? ((55...68).contains(gap) && contract ? .month : nil) }
            // One month can be missing: your records may have a hole, or it was free.
            guard let e = every, e.gap.contains(gap) || (e == .month && (55...68).contains(gap)), close(-t.paid, exact || !(contract || sub || ts.count > 3) ? 0.02 : 0.35) else { break }
            run.insert(t, at: 0)
        }
        if let e = every, run.count > 1 {
            let same = run.allSatisfy { close(-$0.paid, 0.02) }
            // Buying the same thing twice at a shop isn't a rhythm yet.
            let steady = same && (run.count >= 3 || ["other", "health", "savings"].contains(cat))
            let enough = switch e {
                case .week, .twoWeeks: run.count >= 4 && same
                case .month: contract || sub ? true : ["other", "health", "uni", "savings", "insurance"].contains(cat) ? same || run.count >= 4 : same && run.count >= 3
                // Two payments of a subscription months apart are more likely a break than a rhythm.
                case .quarter, .halfYear: sub ? run.count >= 3 : contract || cat == "uni" || steady
                case .year: contract || sub || cat == "uni" || steady
            }
            if enough {
                let recent = run.suffix(6).map { Day.day($0.date) }, count = Dictionary(recent.map { ($0, 1) }, uniquingKeysWith: +)
                let day = count.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }[0].key
                let amount = same || !["housing", "phone"].contains(cat) ? latest : run.suffix(3).reduce(0) { $0 - $1.paid } / Double(min(3, run.count))
                var r = Regular(id: id, name: store, raw: last.rawName, category: cat, amount: r2(amount), every: e, last: last.date, next: "", varies: !same,
                                history: run.suffix(12).reversed().map { ($0.date, r2(-$0.paid)) })
                let planned = e.next(after: last.date, day: day)
                r.next = sub || run.contains { BankDay.closed($0.date) } ? planned : BankDay.onOrAfter(planned)
                return settled(r, today)
            }
        }
        // A subscription you've only just started. Apple and Google sell single things too, so those need a second one.
        if sub && !exact && ts.count == 1 && !["Apple", "Google"].contains(store) {
            let e: Every = (store == "Amazon Prime" && latest >= 40) || (store == "Disney+" && latest >= 60) ? .year : .month
            return settled(Regular(id: id, name: store, raw: last.rawName, category: cat, amount: r2(latest), every: e, last: last.date, next: e.next(after: last.date, day: Day.day(last.date)),
                                   guessed: true, history: [(last.date, r2(latest))]), today)
        }
        return nil
    }

    private func settled(_ r: Regular, _ today: String) -> Regular {
        var r = r
        let late = Day.between(r.next, today)
        r.state = late > r.every.grace ? .ended : late > 0 ? .late : .due
        return r
    }

    /// Puts in what you changed, takes out what you removed, and adds your own.
    private func withChoices(_ found: [Regular], _ rows: [Tx], _ today: String) -> [Regular] {
        var out: [Regular] = []
        let choices = Dictionary((data.regulars ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        for var r in found {
            guard let c = choices[r.id] else { out.append(r); continue }
            if c.hidden == true { continue }
            if let a = c.amount { r.amount = a; r.varies = false }
            if let k = c.category { r.category = k }
            if let e = c.every, e != r.every { r.every = e; r.next = e.next(after: r.last ?? today, day: Day.day(r.last ?? today)) }
            if let n = c.next { r.next = Self.counted(n, r.every, paid: r.last) }
            r.guessed = false
            out.append(settled(r, today))
        }
        for c in data.regulars ?? [] where c.id.hasPrefix("own:") {
            guard let name = c.name, let amount = c.amount, let every = c.every, let start = c.next else { continue }
            // Once your payments show the same thing, that one takes over.
            if out.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame && abs($0.amount - amount) <= amount * 0.15 }) { continue }
            let paid = rows.filter { t in !t.pending && t.date >= Day.add(start, days: -min(6, every.days / 2)) && t.merchant.caseInsensitiveCompare(name) == .orderedSame && abs(-t.paid - amount) <= max(0.05, amount * 0.35) }
            var r = Regular(id: c.id, name: name, category: c.category ?? "other", amount: amount, every: every, last: paid.map(\.date).max(), next: Self.counted(start, every, paid: paid.map(\.date).max()),
                            own: true, history: paid.prefix(12).map { ($0.date, r2(-$0.paid)) })
            // Nothing of that name in your payments, like cash or a bank that isn't connected: it's taken as paid on the day.
            if paid.isEmpty { while r.next < today { r.next = Self.after(r.next, every, Day.day(start)) } }
            out.append(settled(r, today))
        }
        return out
    }
    private static func after(_ d: String, _ e: Every, _ day: Int) -> String {
        guard let m = e.months else { return Day.add(d, days: e.days) }
        let x = AskPeriod.shift(String(d.prefix(7)), m)
        return min(String(format: "%@-%02d", x, day), Day.monthBounds(x).1)
    }
    /// The first planned day after the last payment, counted from the day you gave.
    private static func counted(_ start: String, _ e: Every, paid: String?) -> String {
        var d = start
        guard let paid else { return d }
        while Day.between(paid, d) <= min(6, e.days / 2) { d = after(d, e, Day.day(start)) }
        return d
    }

    /// Change one, add your own (without an id), or take one off the list.
    func saveRegular(_ id: String?, name: String?, category: String?, amount: Double?, every: String?, next: String?) throws {
        func bad(_ m: String) -> APIError { APIError(message: m) }
        guard let amount, amount > 0, amount <= 20000 else { throw bad("Enter how much it costs.") }
        guard let e = every.flatMap(Every.init(rawValue:)) else { throw bad("Choose how often you pay it.") }
        guard let next, Day.date(next) != nil, next >= Day.add(Day.today, days: -e.grace) else { throw bad("Choose the next date.") }
        guard category.map({ Categorize.ids.contains($0) && !["income", "pending", "cashout"].contains($0) }) ?? true else { throw bad("Choose a category.") }
        var list = data.regulars ?? []
        if let id, !id.hasPrefix("own:") {
            guard let now = regulars().first(where: { $0.id == id }) else { throw bad("That payment is gone. Pull down to refresh.") }
            var c = list.first { $0.id == id } ?? RegularChoice(id: id)
            // Only what's different is kept, so the rest still follows your payments.
            if abs(now.amount - r2(amount)) > 0.004 { c.amount = r2(amount) }
            if now.every != e { c.every = e }
            if now.next != next { c.next = next }
            if let category, category != now.category { c.category = category }
            list.removeAll { $0.id == id }; list.append(c)
        } else {
            let n = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty else { throw bad("Enter what it's for.") }
            let c = RegularChoice(id: id ?? "own:" + UUID().uuidString.lowercased(), name: String(n.prefix(60)), category: category ?? "other", amount: r2(amount), every: e, next: next)
            list.removeAll { $0.id == c.id }; list.append(c)
        }
        data.regulars = list
        try commit()
    }

    func removeRegular(_ id: String) throws {
        data.regulars = (data.regulars ?? []).filter { $0.id != id } + (id.hasPrefix("own:") ? [] : [RegularChoice(id: id, hidden: true)])
        try commit()
    }

    /// The ones you took off the list are found again.
    func restoreRegulars() throws {
        data.regulars = (data.regulars ?? []).filter { $0.hidden != true }
        try commit()
    }

    func regularsJSON(_ today: String = Day.today) -> J {
        ["payments": regulars(today).map(\.json), "removed": (data.regulars ?? []).filter { $0.hidden == true }.count]
    }

    /// The ones you still pay, for everything that counts with them. Savings are planned separately.
    func recurring(_ today: String = Day.today) -> [J] {
        regulars(today).filter { $0.state != .ended && $0.category != "savings" }
            .map { ["merchant": $0.name, "raw": $0.raw ?? NSNull(), "monthly": r2($0.every.perMonth($0.amount)), "category": $0.category, "last": $0.last ?? $0.next, "amount": $0.amount, "every": $0.every.rawValue, "next": $0.next] as J }
            .sorted { ($0["monthly"] as! Double) > ($1["monthly"] as! Double) }
    }
}
