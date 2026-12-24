import Foundation

/// Spending per category for several months next to each other.
struct Trends: Equatable {
    let months: [String]                    // oldest first, the last one is this month
    let full: [Bool]                        // whether a month is complete, so it can be compared
    let byCategory: [String: [Double]]      // one amount per month
    let categories: [String]                // the ones you spent most on first

    /// `spent` is every purchase: its date, category and amount. `first` is the day your records start.
    init(_ spent: [(date: String, category: String, amount: Double)], count: Int, today: String) {
        let now = String(today.prefix(7)), first = spent.map(\.date).min() ?? today
        let wanted = (0..<max(1, count)).reversed().map { AskPeriod.shift(now, -$0) }.filter { $0 >= first.prefix(7) }
        months = wanted.isEmpty ? [now] : wanted
        // This month isn't over, and the month your records start in only counts if it's nearly whole.
        full = months.map { $0 != now && ($0 != first.prefix(7) || Day.day(first) <= 5) }
        let place = Dictionary(uniqueKeysWithValues: months.enumerated().map { ($1, $0) })
        var by: [String: [Double]] = [:]
        for s in spent {
            guard let i = place[String(s.date.prefix(7))] else { continue }
            by[s.category, default: Array(repeating: 0, count: months.count)][i] += s.amount
        }
        byCategory = by.mapValues { $0.map(r2) }.filter { $0.value.contains { $0 > 0.005 } }
        categories = byCategory.sorted { let a = $0.value.reduce(0, +), b = $1.value.reduce(0, +); return a != b ? a > b : $0.key < $1.key }.map(\.key)
    }

    /// Amounts per month for one category, or for several added up.
    func amounts(_ cats: [String]) -> [Double] {
        months.indices.map { i in r2(cats.reduce(0) { $0 + (byCategory[$1]?[i] ?? 0) }) }
    }
    /// A normal month: the complete ones only, or what there is if none is complete yet.
    func average(_ cats: [String]) -> Double {
        let a = amounts(cats), whole = a.indices.filter { full[$0] }
        let use = whole.isEmpty ? Array(a.indices) : whole
        return r2(use.reduce(0) { $0 + a[$1] } / Double(use.count))
    }
    /// The last complete month, which is what gets compared unless you pick one.
    var latest: Int? { full.lastIndex(of: true) }
    /// The complete month before this one, or the one after it for the first month there is.
    func other(_ i: Int) -> Int? {
        guard full.indices.contains(i), full[i] else { return nil }
        return full[..<i].lastIndex(of: true) ?? full[(i + 1)...].firstIndex(of: true)
    }
    /// How much more or less than in that other month. Nil when there's nothing fair to compare with.
    func difference(_ cats: [String], in i: Int) -> (amount: Double, than: Int)? {
        guard let o = other(i) else { return nil }
        let a = amounts(cats)
        return (r2(a[i] - a[o]), o)
    }
}

/// Two months next to each other, category by category.
struct MonthPair: Equatable {
    struct Row: Equatable, Identifiable { let id: String; let now: Double, before: Double; var change: Double { r2(now - before) } }
    let rows: [Row]                 // the ones you spend most on first
    let upTo: Int?                  // this month isn't over, so both only count up to this day
    let startsOn: String?           // your records start during one of the two
    var now: Double { r2(rows.reduce(0) { $0 + $1.now }) }
    var before: Double { r2(rows.reduce(0) { $0 + $1.before }) }

    init(_ spent: [(date: String, category: String, amount: Double)], _ month: String, with other: String, today: String) {
        let running = [month, other].contains(String(today.prefix(7))), day = Day.day(today)
        upTo = running && day < Day.day(Day.monthBounds(String(today.prefix(7))).1) ? day : nil
        let first = spent.map(\.date).min() ?? today
        startsOn = [month, other].contains(String(first.prefix(7))) && Day.day(first) > 5 ? first : nil
        var a: [String: Double] = [:], b: [String: Double] = [:]
        for s in spent where upTo == nil || Day.day(s.date) <= upTo! {
            if s.date.hasPrefix(month) { a[s.category, default: 0] += s.amount } else if s.date.hasPrefix(other) { b[s.category, default: 0] += s.amount }
        }
        rows = Set(a.keys).union(b.keys).map { Row(id: $0, now: r2(a[$0] ?? 0), before: r2(b[$0] ?? 0)) }.filter { $0.now > 0.004 || $0.before > 0.004 }
            .sorted { max($0.now, $0.before) != max($1.now, $1.before) ? max($0.now, $0.before) > max($1.now, $1.before) : $0.id < $1.id }
    }
    /// The months you have records of, newest first.
    static func months(_ spent: [(date: String, category: String, amount: Double)], today: String) -> [String] {
        let now = String(today.prefix(7)), first = String((spent.map(\.date).min() ?? today).prefix(7))
        return (0..<24).map { AskPeriod.shift(now, -$0) }.filter { $0 >= first }
    }
}
