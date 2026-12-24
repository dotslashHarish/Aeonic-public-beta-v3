import Foundation

// What you can really spend, and how to put money aside: worked out from your balance, your pay, the bills still to
// come and what you want to save each month. Budgets are a plan; this is the money itself.

/// Your money from today until you're next paid (or the end of the month if Aeonic sees no regular pay).
struct Outlook: Sendable {
    var bank: Double?                   // nil: no bank connected
    var cash = 0.0
    var payday: String?                 // when the next pay is likely
    var bills: [(name: String, amount: Double, date: String, category: String)] = []    // still to be paid before then
    var goal = 0.0                      // what you want to save each month (the Saving budget)
    var toSave = 0.0                    // what's still missing of it this month
    var days = 1                        // days it has to last, today included
    var usualDay = 0.0                  // what you normally spend on everyday things in a day
    var money: Double { r2((bank ?? 0) + cash) }
    var billTotal: Double { r2(bills.reduce(0) { $0 + $1.amount }) }
    var free: Double { r2(money - billTotal - toSave) }
}

/// What's in the bank minus the regular bills that still leave it this calendar month. Cash and savings goals stay out of it.
struct SafeToSpend: Sendable, Equatable {
    struct Bill: Sendable, Equatable, Identifiable {
        let name: String, raw: String?, category: String, amount: Double, date: String
        var late = false            // expected before today and not seen yet
        var varies = false
        var id: String { name + date + "\(amount)" }
    }
    var bank: Double?               // nil: no bank connected
    var waiting = 0.0               // payments the bank hasn't booked, where its balance doesn't count them yet
    var bills: [Bill] = []          // still to be paid this month, the next one first
    var known = 0                   // regular bills Aeonic knows of, due or not
    var soon: Bill?                 // the biggest bill in the first days of next month
    var end: String                 // the last day of this month
    var billTotal: Double { r2(bills.reduce(0) { $0 + $1.amount }) }
    var amount: Double? { bank.map { r2($0 - waiting - billTotal) } }
}

/// Your bank balance on the day you were last paid.
struct PaydayBalance: Sendable, Equatable {
    let amount: Double, date: String, payday: Bool
    var billsPaid = 0.0         // bills and savings that have left your account since
}

/// How your balance compares with spending evenly until payday. Bills and savings are kept apart, so paying your rent
/// never makes you look behind.
struct Pace: Sendable, Equatable {
    let aside: Double           // still needed for bills and savings
    let expected: Double        // what you'd have now, spending evenly
    let ahead: Double           // below zero: behind
    let behind: Bool            // enough to worry about, not just a few euros

    /// `left` of `total` days still to go, today included.
    init(balance: Double, start: PaydayBalance, aside: Double, left: Int, total: Int) {
        let toSpend = max(0, start.amount - start.billsPaid - aside)
        self.aside = aside
        expected = r2(aside + toSpend * Double(min(left, total)) / Double(max(1, total)))
        ahead = r2(balance - expected)
        behind = ahead < -max(10, start.amount * 0.02)
    }
}

/// A typical month of yours, and how to get a fixed amount out of it.
struct SavingPlan: Sendable {
    struct Cut: Sendable { let category: String; let now: Double; let limit: Double; var saved: Double { r2(now - limit) } }
    var goal: Double
    var income: Double, bills: Double, everyday: Double
    var cuts: [Cut] = []
    var leftover: Double { r2(income - bills - everyday) }          // before changing anything
    var saved: Double { r2(cuts.reduce(0) { $0 + $1.saved }) }
    var missing: Double { max(0, r2(goal - leftover - saved)) }     // can't be found by cutting back
}

extension LocalEngine {
    private func nextMonth(_ d: String) -> String {
        let m = AskPeriod.shift(String(d.prefix(7)), 1)
        return min(m + "-" + d.suffix(2), Day.monthBounds(m).1)
    }

    /// Regular pay: the same sender in at least two of the last months.
    private func lastPayday(_ today: String) -> String? {
        Dictionary(grouping: listTx(Day.add(today, days: -100), today).filter { $0.category == "income" && $0.amount >= 100 }, by: \.merchant)
            .filter { Set($0.value.map(\.month)).count >= 2 }.max { $0.value[0].amount < $1.value[0].amount }?.value.map(\.date).max()
    }

    /// What was in the bank at the end of the day you were last paid; without regular pay, on the 1st of this month.
    /// Worked back from today's balance through everything your bank reported since. Cash stays out of it.
    func paydayBalance(_ today: String = Day.today) -> PaydayBalance? {
        let balances = data.ebAccounts.compactMap(\.balance)
        guard !balances.isEmpty else { return nil }
        let pay = lastPayday(today), day = pay ?? String(today.prefix(7)) + "-01"
        let bank = allTx().filter { $0.source == "enablebanking" }
        // Nothing from that long ago: the sum would be a guess.
        guard let first = bank.map(\.date).min(), first <= day else { return nil }
        let since = bank.filter { $0.date > day && $0.date <= today && (!$0.pending || balanceCountsPending) }.reduce(0) { $0 + $1.paid }
        let bills = bank.filter { $0.date > day && $0.date <= today && !$0.pending && (Spending.isBill($0.category) || $0.category == "savings") }.reduce(0) { $0 - $1.paid }
        return PaydayBalance(amount: r2(balances.reduce(0, +) - since), date: day, payday: pay != nil, billsPaid: r2(max(0, bills)))
    }

    /// Some banks report a balance that already has unbooked payments taken off.
    private static func countsPending(_ a: EBAccount) -> Bool { ["XPCD", "ITAV", "CLAV"].contains(a.balanceType ?? "") }
    private var balanceCountsPending: Bool {
        !data.ebAccounts.isEmpty && data.ebAccounts.allSatisfy(Self.countsPending)
    }

    func outlook(_ today: String = Day.today) -> Outlook {
        var o = Outlook()
        let balances = data.ebAccounts.compactMap(\.balance)
        o.bank = balances.isEmpty ? nil : r2(balances.reduce(0, +))
        o.cash = r2(walletBalance())

        // The next pay is a month after the last.
        if let last = lastPayday(today) {
            let next = nextMonth(last)
            if next > today { o.payday = next } else if Day.between(next, today) <= 10 { o.payday = Day.add(today, days: 1) }     // due any day now
        }
        let end = o.payday.map { Day.add($0, days: -1) } ?? Day.monthBounds(String(today.prefix(7))).1
        o.days = max(1, Day.between(today, end) + 1)

        // A bill that has just left your account but isn't booked yet isn't still to come, if your balance already counts it.
        let unbooked = balanceCountsPending ? listTx(Day.add(today, days: -10), today).filter { $0.pending && $0.paid < 0 }.map { -$0.paid } : []
        for r in regulars(today) where r.state != .ended && r.category != "savings" {
            var due = r.next
            if r.state == .onItsWay || unbooked.contains(where: { abs($0 - r.amount) <= r.amount * 0.03 }) {
                guard balanceCountsPending else { o.bills.append((r.name, r.amount, today, r.category)); continue }
                continue
            }
            // Something weekly can come more than once before your next pay.
            while due <= end { o.bills.append((r.name, r.amount, max(due, today), r.category)); due = r.every.next(after: due, day: Day.day(due)) }
        }
        o.bills.sort { $0.date < $1.date }

        let (s, e) = Day.monthBounds(String(today.prefix(7)))
        o.goal = budgets()["savings"] ?? 0
        o.toSave = max(0, r2(o.goal - (summarize(s, e).byCat["savings"] ?? 0)))
        o.usualDay = r2(typicalMonth(today).filter { Spending.isEveryday($0.key) }.values.reduce(0, +) / 30)
        return o
    }

    /// Counts every bill once: one that's paid has its next date in another month, and one that has left your account but
    /// isn't booked yet is either off the balance already or among the payments still waiting.
    func safeToSpend(_ today: String = Day.today) -> SafeToSpend {
        let end = Day.monthBounds(String(today.prefix(7))).1, balances = data.ebAccounts.compactMap(\.balance)
        var out = SafeToSpend(bank: balances.isEmpty ? nil : r2(balances.reduce(0, +)), end: end)
        let counted = Set(data.ebAccounts.filter { Self.countsPending($0) }.map(\.uid))
        let unbooked = data.transactions.filter { $0.pending && $0.source == "enablebanking" && $0.amount < 0 && $0.date <= today }
        out.waiting = r2(unbooked.filter { !($0.accountId.map(counted.contains) ?? balanceCountsPending) }.reduce(0) { $0 - $1.amount })
        var later: [SafeToSpend.Bill] = []
        for r in regulars(today) where r.state != .ended && r.category != "savings" {
            out.known += 1
            func bill(_ d: String, late: Bool = false) -> SafeToSpend.Bill { .init(name: r.name, raw: r.raw, category: r.category, amount: r.amount, date: d, late: late, varies: r.varies) }
            var due = r.next
            if r.state == .onItsWay {
                if !unbooked.contains(where: { $0.date == r.next && abs(-$0.amount - r.amount) <= max(0.02, r.amount * 0.35) }) { out.bills.append(bill(today)) }     // the bank doesn't know of it yet
                guard r.every.months == nil else { continue }
                due = r.every.next(after: due, day: Day.day(due))
            }
            // Something weekly can come more than once before the month ends.
            while due <= end { out.bills.append(bill(max(due, today), late: due < today)); due = r.every.next(after: due, day: Day.day(due)) }
            if due <= Day.add(end, days: 5) { later.append(bill(due)) }
        }
        out.bills.sort { $0.date != $1.date ? $0.date < $1.date : $0.amount > $1.amount }
        out.soon = later.max { $0.amount < $1.amount }
        return out
    }

    /// What your rent usually costs, from the last payments booked as rent.
    func usualRent(_ today: String = Day.today) -> [Double] {
        Array(Set(listTx(Day.add(today, days: -100), today).filter { $0.category == "housing" && $0.amount <= -100 }.map { -$0.amount }))
    }

    /// The last full months (up to three); the month your records start in only counts if it's nearly whole.
    private func fullMonths(_ today: String) -> [String] {
        guard let first = allTx().map(\.date).min() else { return [] }
        let cur = String(today.prefix(7))
        return (1...3).map { AskPeriod.shift(cur, -$0) }.filter { $0 > first.prefix(7) || ($0 == first.prefix(7) && Day.day(first) <= 5) }
    }
    /// The middle of three months, so one big purchase doesn't count as normal.
    private func typical(_ v: [Double]) -> Double {
        v.isEmpty ? 0 : v.count >= 3 ? v.sorted()[v.count / 2] : v.reduce(0, +) / Double(v.count)
    }
    /// Spending per category, and "income", in a typical month.
    func typicalMonth(_ today: String = Day.today) -> [String: Double] {
        let all = fullMonths(today).map { m -> [String: Double] in
            let (s, e) = Day.monthBounds(m), x = summarize(s, e)
            var by = x.byCat.filter { ["needs", "wants"].contains(Categorize.group[$0.key] ?? "") }; by["income"] = x.income
            return by
        }
        return Dictionary(uniqueKeysWithValues: Set(all.flatMap(\.keys)).map { k in (k, r2(max(0, typical(all.map { $0[k] ?? 0 })))) })
    }

    /// How to save `goal` every month. Nil until there's a full month to go by.
    func savingPlan(_ goal: Double, today: String = Day.today) -> SavingPlan? {
        let t = typicalMonth(today)
        guard !fullMonths(today).isEmpty else { return nil }
        var p = SavingPlan(goal: goal, income: t["income"] ?? 0, bills: r2(t.filter { Spending.isBill($0.key) }.values.reduce(0, +)),
                           everyday: r2(t.filter { Spending.isEveryday($0.key) }.values.reduce(0, +)))
        let need = r2(goal - p.leftover)
        guard need > 0 else { return p }
        // How much of each category you can realistically go without. Food shopping least, wants most; fixed bills not at all.
        let most: [String: Double] = ["groceries": 0.15, "transport": 0.25, "drugstore": 0.25, "subs": 0.3, "other": 0.3]
        let room = t.compactMap { k, v -> (String, Double, Double)? in
            guard k != "income", k == "subs" || Spending.isEveryday(k), v >= 15 else { return nil }
            return (k, v, v * (most[k] ?? (Categorize.group[k] == "wants" ? 0.4 : 0.15)))
        }
        let share = min(1, need / max(1, room.reduce(0) { $0 + $1.2 }))
        p.cuts = room.map { k, v, cut in SavingPlan.Cut(category: k, now: v, limit: max(0, ((v - cut * share) / 5).rounded(.down) * 5)) }
            .filter { $0.saved >= 1 }.sorted { $0.saved != $1.saved ? $0.saved > $1.saved : $0.category < $1.category }
        return p
    }
}
