import Foundation

// Ask Aeonic: the part that knows your numbers. Apple's on-device model only works out what you're asking
// (AskAI.swift). Every answer is looked up, added up and written here, so the AI can't make a figure up or mix two up.

/// A stretch of days a question is about.
struct AskPeriod: Equatable, Sendable {
    var start: String
    var end: String
    var name: String        // reads after "in"/"on" already included: "in November", "this week", "yesterday"

    static func month(_ m: String, today: String) -> AskPeriod {
        let (s, e) = Day.monthBounds(m)
        let cur = String(today.prefix(7))
        if m == cur { return AskPeriod(start: s, end: today, name: "so far this month") }
        let year = m.prefix(4) == cur.prefix(4) ? "" : " " + m.prefix(4)
        return AskPeriod(start: s, end: e, name: "in " + monthNames[(Int(m.suffix(2)) ?? 1) - 1] + year)
    }
    static func thisMonth(_ today: String = Day.today) -> AskPeriod { month(String(today.prefix(7)), today: today) }
    static func shift(_ m: String, _ d: Int) -> String {
        let p = m.split(separator: "-").compactMap { Int($0) }, n = p[0] * 12 + p[1] - 1 + d
        return String(format: "%04d-%02d", n / 12, n % 12 + 1)
    }

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    private static let months = ["jan(?:uary|uar)?", "feb(?:ruary|ruar)?", "mar(?:ch)?|m[äa]rz", "apr(?:il)?", "may|mai", "june?|juni", "july?|juli",
                                 "aug(?:ust)?", "sep(?:t|tember)?", "o[ck]t(?:ober)?", "nov(?:ember)?", "de[cz](?:ember)?"]

    /// "ctober" and "novmber" still mean October and November: long month names may be one letter off.
    static func fixMonths(_ q: String) -> String {
        func near(_ a: [Character], _ b: [Character]) -> Bool {
            if abs(a.count - b.count) > 1 { return false }
            var row = Array(0...b.count)
            for i in a.indices {
                var prev = row[0]; row[0] = i + 1
                for j in b.indices { let keep = row[j + 1]; row[j + 1] = min(row[j + 1] + 1, row[j] + 1, prev + (a[i] == b[j] ? 0 : 1)); prev = keep }
            }
            return row[b.count] <= 1
        }
        let long = monthNames.map { $0.lowercased() }.filter { $0.count >= 6 }
        return q.split(separator: " ", omittingEmptySubsequences: false).map { w in
            let bare = w.filter(\.isLetter)
            guard bare.count >= 5, !long.contains(bare), let m = long.first(where: { near(Array(bare), Array($0)) }) else { return String(w) }
            return w.replacingOccurrences(of: bare, with: m)
        }.joined(separator: " ")
    }

    /// Every period named in a question, in the order it's named. Done here rather than by the AI: dates must be exact.
    static func find(in question: String, today: String = Day.today) -> [AskPeriod] {
        let q = fixMonths(question.lowercased()), cur = String(today.prefix(7)), full = NSRange(q.startIndex..., in: q)
        var hits: [(Int, AskPeriod)] = []
        func each(_ p: String, _ make: ([String]) -> AskPeriod?) {
            guard let re = try? NSRegularExpression(pattern: p) else { return }
            for m in re.matches(in: q, range: full) {
                let g = (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: q).map { String(q[$0]) } ?? "" }
                if let r = make(g) { hits.append((m.range.location, r)) }
            }
        }
        each(#"\b(?:this|current|diese[nm]?) (?:month|monat)\b"#) { _ in thisMonth(today) }
        each(#"\b(?:last|previous|letzte[nm]?|vorige[nm]?) (?:month|monat)\b"#) { _ in month(shift(cur, -1), today: today) }
        each(#"\b(?:this|current|diese[r]?) (?:week|woche)\b"#) { _ in AskPeriod(start: Day.week(today).0, end: today, name: "so far this week") }
        each(#"\b(?:last|previous|letzte[r]?) (?:week|woche)\b"#) { _ in
            let w = Day.week(Day.add(today, days: -7)); return AskPeriod(start: w.0, end: w.1, name: "last week") }
        each(#"\b(?:today|heute)\b"#) { _ in AskPeriod(start: today, end: today, name: "today") }
        each(#"\b(?:yesterday|gestern)\b"#) { _ in let d = Day.add(today, days: -1); return AskPeriod(start: d, end: d, name: "yesterday") }
        each(#"\b(?:this|dieses) (?:year|jahr)\b"#) { _ in AskPeriod(start: "\(today.prefix(4))-01-01", end: today, name: "so far this year") }
        each(#"\b(?:last|letztes) (?:year|jahr)\b"#) { _ in let y = (Int(today.prefix(4)) ?? 2000) - 1
            return AskPeriod(start: "\(y)-01-01", end: "\(y)-12-31", name: "in \(y)") }
        each(#"\b(?:last|past|letzten) (\d{1,3}) (days?|weeks?|months?|tagen?|wochen|monaten?)\b"#) { g in
            guard let n = Int(g[1]), n > 0 else { return nil }
            if g[2].hasPrefix("mon") { return AskPeriod(start: Day.monthBounds(shift(cur, -(n - 1))).0, end: today, name: "in the last \(n) months") }
            let days = g[2].hasPrefix("w") ? n * 7 : n
            return AskPeriod(start: Day.add(today, days: -(days - 1)), end: today, name: "in the last \(n) \(g[2].hasPrefix("w") ? "weeks" : "days")") }
        each(#"\b(?:all time|ever|overall|altogether|in total since|insgesamt)\b"#) { _ in AskPeriod(start: "0000-01-01", end: today, name: "in total") }
        for (i, p) in months.enumerated() {
            // "may" is also a verb, so it only counts as a month after a word like "in".
            let lead = i == 4 ? #"\b(in|im|for|during|since|seit|last|and|und|vs|than|of|to)\s+"# : #"(?:\b(in|im|since|seit)\s+)?\b"#
            each(lead + "(?:\(p))\\b\\.?(?:\\s+(20\\d\\d))?") { g in
                let y = Int(g[2]) ?? { let this = Int(cur.prefix(4))!; return i + 1 > Int(cur.suffix(2))! ? this - 1 : this }()
                let m = String(format: "%04d-%02d", y, i + 1), one = month(m, today: today)
                guard ["since", "seit"].contains(g[1]) else { return one }
                return AskPeriod(start: one.start, end: today, name: "since \(monthNames[i])\(y == Int(cur.prefix(4)) ? "" : " \(y)")")
            }
        }
        var out: [AskPeriod] = []
        for h in hits.sorted(by: { $0.0 < $1.0 }) where !out.contains(h.1) { out.append(h.1) }
        return out
    }
}

/// What a question is after. The names are what the AI picks from.
enum AskKind: String, CaseIterable, Sendable {
    case spent = "how_much_spent", compare = "compare_two_periods", biggest = "biggest_purchases", stores = "top_stores"
    case categories = "top_categories", last = "last_time_at_store", budget = "budget_left", afford = "can_i_afford"
    case income = "money_received", balance = "bank_balance_or_cash", owed = "friends_and_owed_money"
    case regular = "subscriptions_and_regular_payments", tips = "how_am_i_doing_or_overview", save = "save_money_every_month", other = "something_else"
}

struct AskPlan: Sendable {
    var kind: AskKind
    var category: String?
    var also: String?               // a second category: "food" is groceries and eating out
    var store: String?
    var periods: [AskPeriod] = []
    var amount: Double?
}

struct AskRow: Identifiable, Sendable {
    let id = UUID()
    var title: String
    var detail: String = ""
    var amount: Double
    var store: String?
    var category: String
    var raw: String?                // the bank's text, for the logo
}

struct AskTip: Identifiable, Sendable { let id = UUID(); var title: String; var detail: String }

struct AskAnswer: Sendable {
    var text: String                // the answer, with Aeonic's own figures
    var rows: [AskRow] = []
    var tips: [AskTip] = []
    var apply: [String: Double] = [:]   // budgets this plan suggests, to set with one tap
    var by: String? = nil           // the online AI that wrote it, if one did
}

extension LocalEngine {
    /// Categories to choose from, as "label", and how to get back to the id.
    func askCategories() -> [(id: String, label: String)] {
        Categorize.categories.filter { ["needs", "wants", "save"].contains($0.group) && $0.id != "pending" }.map { ($0.id, $0.label) }
    }

    /// A store you've really used that's named in the question ("rewe", "mcdonalds", "h&m").
    func askStore(in question: String) -> String? {
        func plain(_ s: String) -> String {
            " " + s.lowercased().replacingOccurrences(of: "'s", with: "s").replacingOccurrences(of: "’s", with: "s")
                .map { $0.isLetter || $0.isNumber || $0 == "&" ? String($0) : " " }.joined().split(separator: " ").joined(separator: " ") + " "
        }
        let q = plain(question)
        let labels = Set(askCategories().map { plain($0.label) })
        return Set(allTx().map(\.merchant)).filter { m in
            let p = plain(m)
            return p.count > 3 && !labels.contains(p) && m != "Card payment" && m != "Cash" && q.contains(p)
        }.max { $0.count < $1.count }
    }

    func answer(_ p: AskPlan, today: String = Day.today) -> AskAnswer {
        let period = p.periods.first ?? .thisMonth(today)
        let label = p.also != nil ? "food" : p.category.flatMap { Categorize.label[$0] }
        let cats = [p.category, p.also].compactMap { $0 }
        let place = p.store.map { (["housing", "insurance"].contains(Categorize.catOfKnown[$0] ?? "") ? "on " : "at ") + $0 } ?? label.map { "on \($0)" } ?? ""
        func join(_ parts: String...) -> String { parts.filter { !$0.isEmpty }.joined(separator: " ") }
        /// Purchases the plan is about. Like everywhere in Aeonic, moving money and saving aren't spending.
        func rows(_ x: AskPeriod) -> [Tx] {
            listTx(x.start, x.end).filter { t in
                if let s = p.store { return t.merchant == s && t.category != "income" }
                if !cats.isEmpty { return cats.contains(t.category) }
                return ["needs", "wants"].contains(Categorize.group[t.category] ?? "")
            }
        }
        /// Rent and insurance aren't things you go shopping for.
        func bought(_ x: AskPeriod) -> [Tx] { rows(x).filter { p.store != nil || !cats.isEmpty || !["housing", "insurance", "uni"].contains($0.category) } }
        func sum(_ x: AskPeriod) -> Double { r2(rows(x).reduce(0) { $0 - $1.amount }) }
        func row(_ t: Tx) -> AskRow { AskRow(title: t.merchant, detail: askDay(t.date), amount: -t.amount, store: t.merchant, category: t.category, raw: t.rawName) }
        func times(_ n: Int) -> String { n == 1 ? "1 purchase" : "\(n) purchases" }

        switch p.kind {
        case .spent:
            let list = rows(period), total = sum(period), count = list.filter { $0.amount < 0 }.count
            guard count > 0 else { return AskAnswer(text: join("You haven't spent anything", place, period.name) + ".") }
            var a = AskAnswer(text: join("You spent \(eur(total))", place, period.name) + ", in \(times(count)).")
            if p.store == nil && cats.isEmpty {
                let by = Dictionary(grouping: list, by: \.category).mapValues { r2($0.reduce(0) { $0 - $1.amount }) }.sorted { $0.value > $1.value }
                a.rows = by.prefix(4).map { AskRow(title: Categorize.label[$0.key] ?? $0.key, amount: $0.value, category: $0.key) }
            } else {
                a.rows = list.sorted { $0.amount < $1.amount }.prefix(4).map(row)
            }
            return a

        case .compare:
            let cur = String(today.prefix(7))
            var one = p.periods.first ?? .thisMonth(today)
            var two = p.periods.count > 1 ? p.periods[1] : AskPeriod.month(AskPeriod.shift(String(one.start.prefix(7)), -1), today: today)
            if one == two { two = .month(AskPeriod.shift(cur, -1), today: today) }
            if p.periods.count == 1, one.start.prefix(7) != cur { two = one; one = .thisMonth(today) }      // "more than in October?" means now
            if p.periods.count > 1 && one.start < two.start { swap(&one, &two) }      // the newer one first
            let x = sum(one), y = sum(two), d = r2(x - y)
            let verdict = abs(d) < 0.01 ? "That's the same." : "That's \(eur(abs(d))) \(d > 0 ? "more" : "less") than \(askTitle(two.name))."
            var a = AskAnswer(text: join("You spent \(eur(x))", place, one.name) + " and \(eur(y)) \(two.name). " + verdict)
            a.rows = [AskRow(title: askTitle(one.name), amount: x, category: p.category ?? "other"), AskRow(title: askTitle(two.name), amount: y, category: p.category ?? "other")]
            // Half a month against a whole one isn't fair, so also say where the other month stood on this day.
            if one.end == today && one.start.hasSuffix("-01") && two.start.hasSuffix("-01") && two.end == Day.monthBounds(String(two.start.prefix(7))).1 && String(one.start.prefix(7)) == cur {
                let sameDay = min(two.end, String(two.start.prefix(8)) + today.suffix(2))
                let then = sum(AskPeriod(start: two.start, end: sameDay, name: "")), g = r2(x - then)
                if sameDay < two.end { a.text = join("You spent \(eur(x))", place, one.name) + ". By the same day \(two.name) it was \(eur(then)), so you're \(abs(g) < 0.01 ? "level" : eur(abs(g)) + (g > 0 ? " ahead" : " below")). The whole month came to \(eur(y))." }
            }
            return a

        case .biggest:
            let list = bought(period).filter { $0.amount < 0 }.sorted { $0.amount < $1.amount }.prefix(5)
            guard let top = list.first else { return AskAnswer(text: join("No purchases", place, period.name) + ".") }
            var a = AskAnswer(text: join("Your biggest purchase", place, period.name, "was \(eur(-top.amount)) at \(top.merchant), \(askDay(top.date))") + ".")
            a.rows = list.map(row)
            return a

        case .stores:
            let by = Dictionary(grouping: bought(period), by: \.merchant).map { (m, ts) in (m, r2(ts.reduce(0) { $0 - $1.amount }), ts) }
                .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(5)
            guard let top = by.first else { return AskAnswer(text: join("No purchases", place, period.name) + ".") }
            var a = AskAnswer(text: join("You spent the most", label.map { "on \($0)" } ?? "", "at \(top.0)", period.name) + ": \(eur(top.1)).")
            a.rows = by.map { AskRow(title: $0.0, detail: times($0.2.filter { $0.amount < 0 }.count), amount: $0.1, store: $0.0, category: $0.2[0].category, raw: $0.2[0].rawName) }
            return a

        case .categories:
            let by = Dictionary(grouping: rows(period), by: \.category).mapValues { r2($0.reduce(0) { $0 - $1.amount }) }.filter { $0.value > 0 }.sorted { $0.value > $1.value }
            guard let top = by.first else { return AskAnswer(text: "No purchases \(period.name).") }
            var a = AskAnswer(text: "Most of your money went to \(Categorize.label[top.key] ?? top.key) \(period.name): \(eur(top.value)) of \(eur(by.reduce(0) { $0 + $1.value })).")
            a.rows = by.prefix(5).map { AskRow(title: Categorize.label[$0.key] ?? $0.key, amount: $0.value, category: $0.key) }
            return a

        case .last:
            let all = AskPeriod(start: "0000-01-01", end: today, name: "")
            let list = rows(p.periods.first ?? all).filter { $0.amount < 0 }
            guard let t = list.first else { return AskAnswer(text: "I can't find a purchase \(place.isEmpty ? "like that" : place).") }
            return AskAnswer(text: "You last paid \(p.store == nil ? "at \(t.merchant)" + (place.isEmpty ? "" : " (\(label ?? ""))") : place) \(askDay(t.date)): \(eur(-t.amount)).",
                             rows: list.prefix(4).map(row))

        case .budget where !cats.isEmpty:
            let by = monthSoFar(today), limit = cats.reduce(0) { $0 + (budgets()[$1] ?? 0) }, used = r2(cats.reduce(0) { $0 + (by[$1] ?? 0) })
            let left = r2(limit - used), days = Day.day(Day.monthBounds(String(today.prefix(7))).1) - Day.day(today) + 1
            return AskAnswer(text: left >= 0 ? "You have \(eur(left)) left of your \(eur(limit)) budget for \(label ?? "that") this month, about \(eur(left / Double(days))) a day."
                                             : "You're \(eur(-left)) over your \(eur(limit)) budget for \(label ?? "that") this month.")

        case .budget:
            let o = outlook(today), limit = spendBudgetTotal(budgets()), m = Day.monthBounds(String(today.prefix(7))), left = r2(limit - summarize(m.0, m.1).spent)
            let plan = left >= 0 ? "You're \(eur(left)) under your \(eur(limit)) budget for the month." : "You're \(eur(-left)) over your \(eur(limit)) budget for the month, though."
            guard o.bank != nil else { return AskAnswer(text: plan + " Connect your bank in Settings and I can tell you what you can really spend.") }
            let text = o.free > 0 ? "You can spend about \(eur(o.free)) \(askUntil(o)): \(eur(o.free / Double(o.days))) a day for \(askDays(o.days)). \(plan)"
                                  : "Nothing is free to spend \(askUntil(o)): you're \(eur(-o.free)) short of your bills and savings. \(plan)"
            return AskAnswer(text: text, rows: askMoney(o))

        case .afford:
            let cost = p.amount ?? 0, o = outlook(today), after = r2(o.free - cost)
            guard o.bank != nil else {
                let left = r2(spendBudgetTotal(budgets()) - monthSoFar(today).filter { ["needs", "wants"].contains(Categorize.group[$0.key] ?? "") }.values.reduce(0, +))
                return AskAnswer(text: "I can't see your bank balance, so I can only go by your budget: you have \(eur(left)) left this month. Connect your bank in Settings for a real answer.")
            }
            let day = r2(max(0, after) / Double(o.days)), usual = o.usualDay
            var text: String
            if cost > o.money { text = "No. It costs more than you have: \(eur(o.money)) in the bank and in cash." }
            else if after < 0 && o.free <= 0 { text = "Better not: you're already \(eur(-o.free)) short of your bills and savings \(askUntil(o))." }
            else if after < 0 { text = "Not without touching your bills or savings: \(eur(o.free)) is free \(askUntil(o)), so you'd be \(eur(-after)) short." }
            else if usual > 0 && day < usual { text = "You can, but it gets tight: \(eur(after)) would be left \(askUntil(o)). That's \(eur(day)) a day, and you usually spend about \(eur(usual))." }
            else { text = "Yes. \(eur(after)) would be left \(askUntil(o)), about \(eur(day)) a day" + (usual > 0 ? ". You usually spend around \(eur(usual))." : ".") }
            let t = typicalMonth(today), short = r2(t.filter { $0.key != "income" }.values.reduce(0, +) - (t["income"] ?? 0))
            if after >= 0 && (t["income"] ?? 0) > 0 && short >= 20 { text += " Keep in mind that in a typical month you spend \(eur(short)) more than comes in." }
            if after < 0 && o.goal >= 10 { text += " Saving \(eur(o.goal)) a month, you'd have it together in \(askMonths(Int((cost / o.goal).rounded(.up))))." }
            if let c = p.category, let lim = budgets()[c], lim > 0 {
                let now = monthSoFar(today)[c] ?? 0, over = r2(now + cost - lim)
                if now > lim { text += " Just so you know, \(label ?? c) is already \(eur(r2(now - lim))) over its budget." }
                else if over > 0 { text += " It would put \(label ?? c) \(eur(over)) over its budget." }
            }
            return AskAnswer(text: text, rows: askMoney(o))

        case .save:
            let goal = p.amount ?? budgets()["savings"] ?? 0
            guard goal > 0 else { return AskAnswer(text: "Tell me how much you'd like to save, like \"How can I save 200 euros a month?\"") }
            guard let s = savingPlan(goal, today: today) else { return AskAnswer(text: "I need one full month of your payments before I can plan that. Ask me again after the 1st.") }
            let o = outlook(today)
            let month = "In a typical month \(eur(s.income)) comes in and \(eur(r2(s.bills + s.everyday))) goes out: \(eur(s.bills)) for bills and \(eur(s.everyday)) for everyday things."
            var a = AskAnswer(text: "")
            if s.leftover >= goal {
                a.text = "You can already do it. \(month) That leaves \(eur(s.leftover)), so \(eur(goal)) is there without cutting anything."
            } else {
                let gap = s.leftover >= 0 ? "That leaves \(eur(s.leftover)), so you need to free up \(eur(goal - s.leftover)) more." : "That's \(eur(-s.leftover)) more than you earn, so you'd need to free up \(eur(goal - s.leftover)) in total."
                a.text = "\(month) \(gap) " + (s.cuts.isEmpty ? "" : s.missing < 1 ? "These monthly limits get you there:" : "These monthly limits are about as far as cutting back can go. They free up \(eur(s.saved)), which still leaves \(eur(s.missing)) to find:")
                a.rows = s.cuts.map { AskRow(title: Categorize.label[$0.category] ?? $0.category, detail: "instead of \(eur($0.now)), saves \(eur($0.saved))", amount: $0.limit, category: $0.category) }
            }
            if let d = o.payday, s.missing < goal { a.tips.append(AskTip(title: "Move it on payday", detail: "Set up a standing order for \(eur(max(0, r2(goal - s.missing)))) right after your pay arrives, around \(askDate(d)). What's gone first can't be spent.")) }
            let week = r2(s.cuts.reduce(s.everyday) { Spending.isEveryday($1.category) ? $0 - $1.saved : $0 } * 12 / 52)
            if !s.cuts.isEmpty { a.tips.append(AskTip(title: "About \(eur(week)) a week", detail: "That's what these limits leave for everyday things, down from \(eur(r2(s.everyday * 12 / 52))).")) }
            if s.missing >= 1 { a.tips.append(AskTip(title: "The rest has to come from somewhere else", detail: "\(eur(s.missing)) a month more income, or lower bills: rent, phone and insurance are \(eur(s.bills)) together.")) }
            a.apply = Dictionary(uniqueKeysWithValues: s.cuts.map { ($0.category, $0.limit) })
            a.apply["savings"] = goal
            return a

        case .income:
            let list = listTx(period.start, period.end).filter { $0.category == "income" && $0.amount > 0 }
            guard !list.isEmpty else {
                let before = listTx("0000-01-01", period.start).first { $0.category == "income" && $0.amount > 0 }
                return AskAnswer(text: "No money came in \(period.name)." + (before.map { " The last was \(eur($0.amount)) from \($0.merchant) \(askDay($0.date))." } ?? ""))
            }
            let total = eur(list.reduce(0) { $0 + $1.amount })
            return AskAnswer(text: "\(total) came in \(period.name).", rows: list.sorted { $0.amount > $1.amount }.prefix(5).map {
                AskRow(title: $0.merchant, detail: askDay($0.date), amount: $0.amount, store: $0.merchant, category: "income") })

        case .balance:
            let cash = r2(walletBalance())
            guard let bal = askBalance() else { return AskAnswer(text: "You have \(eur(cash)) in cash. Connect your bank in Settings to see its balance too.") }
            return AskAnswer(text: "You have \(eur(bal)) in the bank and \(eur(cash)) in cash: \(eur(bal + cash)) in total.")

        case .owed:
            let open = (data.groups ?? []).filter { $0.gone != true }.flatMap { g in g.debts().filter { $0.from == g.me || $0.to == g.me }.map { (g, $0) } }
            guard !open.isEmpty else { return AskAnswer(text: "Nobody owes you anything, and you don't owe anyone. To share a bill, tap it in Transactions and choose a group.") }
            let back = r2(open.filter { $0.1.to == $0.0.me }.reduce(0) { $0 + $1.1.amount }), owe = r2(open.filter { $0.1.from == $0.0.me }.reduce(0) { $0 + $1.1.amount })
            let said = [back > 0 ? "you get back \(eur(back))" : nil, owe > 0 ? "you owe \(eur(owe))" : nil].compactMap { $0 }.joined(separator: " and ")
            return AskAnswer(text: said.prefix(1).uppercased() + said.dropFirst() + ".", rows: open.map { g, d in
                AskRow(title: g.name(d.from == g.me ? d.to : d.from), detail: "\(d.to == g.me ? "owes you" : "you owe"), \(g.name)", amount: d.to == g.me ? d.amount : -d.amount, category: "friends") })

        case .regular:
            let subs = p.category == "subs"
            let list = recurring(today).filter { !subs || $0["category"] as? String == "subs" }
            guard !list.isEmpty else { return AskAnswer(text: "I haven't found any \(subs ? "subscriptions" : "regular payments") that repeat every month yet.") }
            let total = eur(list.reduce(0) { $0 + ($1["monthly"] as? Double ?? 0) })
            var a = AskAnswer(text: "Your \(subs ? "subscriptions" : "regular payments") come to about \(total) a month.")
            let how = ["week": "every week", "two_weeks": "every 2 weeks", "month": "every month", "quarter": "every 3 months", "half_year": "every 6 months", "year": "every year"]
            a.rows = list.sorted { ($0["next"] as? String ?? "") < ($1["next"] as? String ?? "") }.prefix(8).map { AskRow(title: $0["merchant"] as? String ?? "", detail: "\(how[$0["every"] as? String ?? ""] ?? ""), next on \(Day.said($0["next"] as? String ?? ""))", amount: $0["amount"] as? Double ?? 0, store: $0["merchant"] as? String, category: $0["category"] as? String ?? "other", raw: $0["raw"] as? String) }
            return a

        case .tips:
            let w = Day.week(today)
            var a = answer(AskPlan(kind: .budget), today: today)
            a.rows = []
            a.tips = advice(w.0, w.1, today: today).prefix(4).map { AskTip(title: $0["title"] as? String ?? "", detail: $0["detail"] as? String ?? "") }
            return a

        case .other:
            return AskAnswer(text: "I can only answer questions about your own money: what you spent, where, your budget, income, balance and what friends owe you.")
        }
    }

    private func monthSoFar(_ today: String) -> [String: Double] {
        let m = Day.monthBounds(String(today.prefix(7))); return summarize(m.0, m.1).byCat
    }
    private func askDate(_ d: String) -> String { "\(Day.day(d)) \(AskPeriod.monthNames[(Int(d.dropFirst(5).prefix(2)) ?? 1) - 1])" }
    private func askDays(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }
    private func askMonths(_ n: Int) -> String { n == 1 ? "a month" : "\(n) months" }
    private func askUntil(_ o: Outlook) -> String { o.payday.map { "until your next pay around \(askDate($0))" } ?? "until the end of the month" }
    /// How the free amount comes about, line by line.
    private func askMoney(_ o: Outlook) -> [AskRow] {
        var rows = [AskRow(title: "In the bank", amount: o.bank ?? 0, category: "income")]
        if o.cash > 0 { rows.append(AskRow(title: "Cash", amount: o.cash, category: "cashout")) }
        rows += o.bills.prefix(5).map { AskRow(title: $0.name, detail: "bill due around \(askDate($0.date))", amount: -$0.amount, store: $0.name, category: $0.category) }
        if o.toSave > 0 { rows.append(AskRow(title: "Still to save", detail: "of \(eur(o.goal)) a month", amount: -o.toSave, category: "savings")) }
        return rows
    }

    private func askBalance() -> Double? {
        let b = data.ebAccounts.compactMap(\.balance)
        return b.isEmpty ? nil : r2(b.reduce(0, +))
    }
    private func askTitle(_ s: String) -> String {
        let t = s.hasPrefix("in ") ? String(s.dropFirst(3)) : s
        return t.prefix(1).uppercased() + t.dropFirst()
    }
    private func askDay(_ d: String) -> String {
        let p = d.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return d }
        let today = Day.today
        if d == today { return "today" }
        if d == Day.add(today, days: -1) { return "yesterday" }
        return "on \(p[2]) \(AskPeriod.monthNames[p[1] - 1])" + (d.prefix(4) == today.prefix(4) ? "" : " \(p[0])")
    }
}

/// Amounts typed in a question.
enum AskNumbers {
    static func find(_ s: String) -> [Double] {
        guard let re = try? NSRegularExpression(pattern: #"\d[\d.,]*"#) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            guard let r = Range(m.range, in: s) else { return nil }
            var t = String(s[r]); while t.last == "." || t.last == "," { t.removeLast() }
            // 1,234.56 and 1.234,56 are the same amount
            if let i = t.lastIndex(where: { $0 == "." || $0 == "," }) {
                let tail = t[t.index(after: i)...]
                t = tail.count == 3 ? t.filter(\.isNumber) : t[..<i].filter(\.isNumber) + "." + tail
            }
            return Double(t)
        }
    }
}
