#if os(iOS)
import SwiftUI

/// The Overview: how much of your last pay is still in the bank, four numbers, and what you spent each day.
struct OverviewPage: View {
    @EnvironmentObject var model: AppModel
    let state: AppState
    @State private var money: WidgetSnapshot?       // the same numbers the widget shows
    @State private var start: PaydayBalance?
    @State private var days: [SpendDay] = []
    @State private var due: Double?                 // bills that still leave the bank this month
    @State private var working = false
    @State private var accounts = false
    @AppStorage(WidgetBridge.rentKey) private var rent = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: 16) {
            Button { accounts = true } label: { BalanceRing(balance: state.balance?.total, start: start, pace: pace) }
                .buttonStyle(.press).disabled(state.balance == nil)
                .accessibilityHint("Explains the ring and shows your accounts")
                .padding(.vertical, 6)
                .appear(0)
            tiles.appear(1)
            SpendCalendar(days: days).appear(2)
        }
        .task(id: model.lastUpdated) { await load() }
        .onChange(of: rent) { _, _ in Task { await load(); if let e = model.engine { await WidgetBridge.update(e) } } }
        .sheet(isPresented: $working) { WorkedOutSheet(money: money) }
        .sheet(isPresented: $accounts) { AccountsSheet(state: state, start: start, pace: pace) }
    }

    private var pace: Pace? {
        guard let b = state.balance?.total, let s = start, s.amount > 0, let m = money, let until = m.until, let from = Dates.date(s.date) else { return nil }
        let left = m.days(on: Date()), total = Calendar.current.dateComponents([.day], from: from, to: until).day ?? 0
        guard left > 0, total > 0 else { return nil }
        // Rent you chose not to count per day still has to be paid, so it's set aside here.
        return Pace(balance: b, start: s, aside: m.bills + m.toSave + (m.rentLeftOut ?? 0), left: left, total: total)
    }

    // MARK: Four tiles

    private var tiles: some View {
        let known = money.map { ($0.hasBank || $0.money != 0) && $0.days(on: Date()) > 0 } ?? false
        let n = money?.days(on: Date()) ?? 0, short = (money?.free ?? 0) < 0
        let day = money?.until?.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_GB"))) ?? ""
        // Very large text: one tile per row, so nothing is cut off.
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: textSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 12) {
            Button { AppRouter.shared.tab = .budget; AppRouter.shared.regular = true } label: {
                Tile(label: "Bills paid", sub: (due ?? 0) >= 0.5 ? "\(Money.format(due ?? 0, whole: true)) still due" : "in \(Dates.monthName(state.month))") {
                    RollingMoney(value: state.billsSpent ?? 0, whole: true)
                }
            }
            .accessibilityHint("Shows your regular payments and when they're next due")
            Button { working = true } label: {
                Tile(label: known ? "Until \(day)" : "Per day", sub: !known ? "Connect your bank" : short ? "short" : (n == 1 ? "today" : "a day") + (money?.rentLeftOut == nil ? "" : ", without rent"),
                     warn: known && (short || money?.rentLeftOut != nil)) {
                    // Rounded so it never promises more than there is.
                    if known, let m = money { RollingMoney(value: short ? (-m.free).rounded(.up) : m.perDay(on: Date()).rounded(.down), whole: true).foregroundStyle(short ? Theme.bad : .primary) }
                    else { Text("–") }
                }
            }
            .accessibilityHint("Shows how it's worked out")
            Button { AppRouter.shared.tab = .budget } label: {
                Tile(label: "Spent", sub: "in \(Dates.monthName(state.month))") { RollingMoney(value: state.summary.spent, whole: true) }
            }
            .accessibilityHint("Opens Budget")
            Button { AppRouter.shared.tab = .cash } label: {
                Tile(label: "Wallet", sub: "Cash") { RollingMoney(value: state.cash.balance) }
            }
            .accessibilityHint("Opens Cash")
        }
        .buttonStyle(.press)
    }

    private func load() async {
        guard let engine = model.engine else { return }
        let m = await WidgetBridge.snapshot(engine), p = await engine.paydayBalance(), usual = await engine.usualRent()
        let still = await engine.safeToSpend().bills.filter { Spending.isBill($0.category) }.reduce(0) { $0 + $1.amount }
        let month = AppModel.monthString(Date())
        let txs: [Transaction]? = try? await model.api.get("api/transactions", query: ["month": month])
        guard !Task.isCancelled else { return }
        let d = txs.map { SpendDay.month(month, $0, spending: Set(state.categories.filter { ["needs", "wants"].contains($0.group) }.map(\.id)), usualRent: usual) } ?? days
        if money == nil { money = m; start = p; days = d; due = still } else { withAnimation(Motion.spring) { money = m; start = p; days = d; due = still } }
    }
}

/// A big tile: a label, one number, and a word on what it is.
private struct Tile<Value: View>: View {
    let label: String, sub: String
    var warn = false
    @ViewBuilder var value: Value
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            value.font(.system(.title, design: .rounded, weight: .bold)).monospacedDigit().foregroundStyle(.primary)
            Text(sub).font(.footnote).foregroundStyle(warn ? Theme.orange : .secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: Ring

/// What's in the bank, against what was there when you were last paid. The first part is set aside for bills and
/// savings, and the line is where you'd be spending evenly. Orange when you're well behind it.
private struct BalanceRing: View {
    let balance: Double?
    let start: PaydayBalance?
    let pace: Pace?
    @State private var shown = 0.0
    @State private var change: Double?      // shown for a few seconds after the balance moves
    private let size: CGFloat = 244, width: CGFloat = 21

    private var part: Double {
        guard let b = balance, let s = start, s.amount > 0 else { return 0 }
        return min(1, max(0, b / s.amount))
    }
    private func share(_ v: Double) -> Double { guard let s = start, s.amount > 0 else { return 0 }; return min(1, max(0, v / s.amount)) }
    private var tint: Color { pace?.behind == true ? Theme.orange : Theme.chart }
    private var standing: String? {
        guard let p = pace else { return against }
        return abs(p.ahead) < 5 ? "on track" : "\(Money.format(abs(p.ahead), whole: true)) \(p.ahead > 0 ? "ahead" : "behind")"
    }
    private var against: String? {
        guard balance != nil, let s = start, s.amount > 0 else { return nil }
        return "of \(Money.format(s.amount, whole: true)) \(s.payday ? "on payday" : "on \(Dates.dayMonth(s.date))")"
    }

    var body: some View {
        ZStack {
            Circle().inset(by: width / 2).stroke(tint.opacity(0.22), lineWidth: width)
            RingArc(fraction: part * shown, inset: width / 2)
                .stroke(tint, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .animation(Motion.fill, value: part)
            if let p = pace {
                let aside = min(part, share(p.aside))
                RingArc(fraction: aside * shown, inset: width / 2)
                    .stroke(Theme.chartSecond, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .animation(Motion.fill, value: aside)
                Capsule().fill(Color.primary)
                    .overlay { Capsule().stroke(Theme.bg, lineWidth: 2) }
                    .frame(width: 6, height: width + 14)
                    .offset(y: -(size - width) / 2)
                    .rotationEffect(.degrees(360 * share(p.expected) * shown))
                    .opacity(shown)
                    .animation(Motion.fill, value: p.expected)
            }
            VStack(spacing: 3) {
                ZStack {
                    if let c = change {
                        Label(Money.format(abs(c)), systemImage: c < 0 ? "arrow.down" : "arrow.up")
                            .font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(c < 0 ? Theme.orange : Theme.chart)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    } else { Text("In the bank").font(.subheadline).foregroundStyle(.secondary).transition(.opacity) }
                }
                .frame(height: 22)
                if let b = balance {
                    RollingMoney(value: b).font(.system(size: 36, weight: .bold, design: .rounded)).foregroundStyle(b < 0 ? Theme.bad : .primary)
                    if let standing { Text(standing).font(.footnote.weight(pace == nil ? .regular : .medium)).foregroundStyle(pace?.behind == true ? Theme.orange : .secondary) }
                } else {
                    Text("–").font(.system(size: 36, weight: .bold, design: .rounded))
                    Text("Connect your bank\nin Settings").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .lineLimit(2).minimumScaleFactor(0.5)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)        // it has to fit inside the ring
            .frame(width: size - width * 2 - 28)
        }
        .frame(width: size, height: size)
        .frame(maxWidth: .infinity)
        .contentShape(Circle())
        .onReveal { withReveal(.spring(response: 0.9, dampingFraction: 0.85).delay(0.1)) { shown = 1 } } reset: { shown = 0 }
        .onChange(of: balance) { old, new in
            guard let old, let new, abs(new - old) >= 0.01 else { return }
            withAnimation(Motion.spring) { change = new - old }
        }
        .task(id: change) {
            guard change != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { withAnimation(Motion.spring) { change = nil } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(balance.map { "In the bank: \(Money.format($0))" } ?? "No bank connected")
        .accessibilityValue([against.map { "\(Int((part * 100).rounded())) percent \($0)" }, pace.map { "\(Money.format($0.aside, whole: true)) set aside for bills and savings" }, pace == nil ? nil : standing].compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: Calendar

struct SpendDay: Identifiable, Equatable {
    let id: String              // 2026-12-19
    let number: Int
    var spent = 0.0             // the same spending the month's total counts
    var rent = 0.0              // the part of it that's rent, left out of the colours
    var waiting = 0.0           // the part of it the bank hasn't booked yet
    var level = 0               // 0 nothing, 4 one of your most expensive days

    static func month(_ month: String, _ txs: [Transaction], spending: Set<String>, usualRent: [Double] = []) -> [SpendDay] {
        let last = Day.day(Day.monthBounds(month).1)
        var all = (1...last).map { SpendDay(id: month + String(format: "-%02d", $0), number: $0) }
        for t in txs {
            let i = Day.day(t.date) - 1
            guard all.indices.contains(i) else { continue }
            guard spending.contains(t.category) else { continue }
            all[i].spent -= t.amount
            let waits = t.category == "pending"
            if waits { all[i].waiting -= t.amount }
            // Rent the bank hasn't booked has no category yet: the usual amount gives it away.
            if t.category == "housing" || (waits && usualRent.contains { abs($0 + t.amount) <= $0 * 0.03 }) { all[i].rent -= t.amount }
        }
        // A quarter of the days you spent something on in each colour, so one big purchase doesn't make the rest look empty.
        let sorted = all.map { $0.spent - $0.rent }.filter { $0 > 0.005 }.sorted()
        for i in all.indices {
            let v = all[i].spent - all[i].rent
            guard v > 0.005, !sorted.isEmpty else { continue }
            all[i].level = min(4, 1 + (sorted.firstIndex { $0 >= v - 0.001 } ?? 0) * 4 / sorted.count)
        }
        return all
    }
}

/// The month as a calendar: the brighter a day, the more you spent. Tap one to see how much.
private struct SpendCalendar: View {
    let days: [SpendDay]
    @State private var picked: String?
    @State private var shown = false

    private var today: String { Day.today }
    private var day: SpendDay? { days.first { $0.id == picked } }
    /// Empty places before the 1st, with the week starting on Monday.
    private var before: Int {
        guard let first = days.first.flatMap({ Dates.date($0.id) }) else { return 0 }
        return (Calendar(identifier: .gregorian).component(.weekday, from: first) + 5) % 7
    }
    private static let weekdays = ["M", "T", "W", "T", "F", "S", "S"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(day.map { $0.id == today ? "Today" : Dates.long($0.id) } ?? "Day by day").font(.headline)
                Spacer(minLength: 8)
                if let d = day { Text(Money.format(d.spent == 0 ? 0 : d.spent)).font(.system(.title3, design: .rounded, weight: .bold)).monospacedDigit().contentTransition(.numericText(value: d.spent)) }
            }
            .frame(minHeight: 26)
            .accessibilityElement(children: .combine)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                ForEach(0..<7, id: \.self) { i in Text(Self.weekdays[i]).font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true) }
                ForEach(0..<before, id: \.self) { i in Color.clear.frame(height: 44).id("gap\(i)").accessibilityHidden(true) }
                ForEach(days) { d in cell(d) }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)        // seven to a row has to fit
            HStack(spacing: 6) {
                Text("Less")
                ForEach(1..<5, id: \.self) { l in RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Self.fill(l)).frame(width: 16, height: 16) }
                Text("More")
                Spacer(minLength: 6)
                if let n = note { Text(n).multilineTextAlignment(.trailing) }
            }
            .font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .ignore).accessibilityLabel(note ?? "Brighter days are days you spent more")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .sensoryFeedback(.selection, trigger: picked)
        .onReveal { withReveal(.easeOut(duration: 0.5).delay(0.2)) { shown = true } } reset: { shown = false }
    }

    private var note: String? {
        guard let d = day else { return days.allSatisfy({ abs($0.spent) < 0.005 }) && !days.isEmpty ? "Nothing spent yet" : nil }
        if d.waiting > 0.005 { return "\(Money.format(d.waiting)) not booked yet" }
        return d.rent > 0.005 ? "with \(Money.format(d.rent, whole: true)) rent" : nil
    }

    static func fill(_ level: Int) -> Color {
        level == 0 ? Color.primary.opacity(0.07) : Theme.chart.opacity([0.18, 0.4, 0.68, 1][level - 1])
    }

    private func cell(_ d: SpendDay) -> some View {
        let future = d.id > today, on = picked == d.id
        return Button { withAnimation(Motion.quick) { picked = on ? nil : d.id } } label: {
            Text("\(d.number)").font(.system(.subheadline, weight: .medium)).monospacedDigit()
                .foregroundStyle(future ? Color.secondary : d.level == 4 ? Theme.onChart : d.level == 3 ? .black : .primary)
                .frame(maxWidth: .infinity).frame(height: 44)
                .background { if !future { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.fill(d.level)).opacity(shown ? 1 : 0) } }
                .overlay { if on { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary, lineWidth: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(future)
        .accessibilityLabel(future ? Dates.long(d.id) : "\(Dates.long(d.id)), \(Money.format(d.spent))")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Details

/// Where the amount per day comes from, and whether rent counts.
private struct WorkedOutSheet: View {
    let money: WidgetSnapshot?
    @AppStorage(WidgetBridge.rentKey) private var rent = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            AppForm {
                if let s = money, s.hasBank || s.money != 0, s.days(on: Date()) > 0 {
                    let n = s.days(on: Date())
                    Section {
                        row("In the bank and cash", s.money)
                        row(s.rentLeftOut == nil ? "Bills still to come" : "Bills still to come, without rent", -s.bills)
                        row("Still to save this month", -s.toSave)
                        row(s.free < 0 ? "Missing" : "To spend", abs(s.free), strong: true)
                    } footer: {
                        Text(s.free < 0 ? "Your bills and savings come to more than you have right now." : "Shared over \(n) day\(n == 1 ? "" : "s"), until \(s.payday ? "you're paid" : "the month ends"). Change what you want to save in Budget.")
                    }
                    Section {
                        Toggle("Count rent", isOn: $rent)
                    } footer: {
                        if let r = s.rentLeftOut { Text("\(Money.format(r)) rent is due before then and isn't taken off, so keep that much aside.").foregroundStyle(Theme.orange) }
                    }
                } else {
                    Text("Connect your bank in Settings, and this shows how much you can spend each day until you're paid.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("How it's worked out").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
    private func row(_ label: String, _ v: Double, strong: Bool = false) -> some View {
        LabeledContent(label) { Text(Money.format(v == 0 ? 0 : v)).monospacedDigit().foregroundStyle(strong ? .primary : .secondary) }.fontWeight(strong ? .semibold : .regular)
    }
}

/// What the ring shows, then every account, your cash, and all of it together.
private struct AccountsSheet: View {
    let state: AppState
    let start: PaydayBalance?
    let pace: Pace?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            AppForm {
                if let p = pace, let s = start {
                    Section {
                        amount(s.payday ? "On payday, \(Dates.dayMonth(s.date))" : "On \(Dates.dayMonth(s.date))", s.amount)
                        key(Theme.chartSecond, "For bills and savings", p.aside)
                        key(p.behind ? Theme.orange : Theme.chart, "Yours to spend", max(0, (state.balance?.total ?? 0) - p.aside))
                        key(Color.primary, "On track today", p.expected, line: true)
                    } footer: {
                        Text(p.behind ? "The line is where you'd be if you spent evenly until \(s.payday ? "payday" : "the month ends"). You're \(Money.format(-p.ahead)) below it, so the ring is orange."
                             : "The line is where you'd be if you spent evenly until \(s.payday ? "payday" : "the month ends"). Paying bills doesn't count against you.")
                    }
                }
                Section {
                    ForEach(state.balance?.accounts ?? [], id: \.self) { a in amount("\(a.bank ?? "Bank")\(a.ibanEnd.map { " ··\($0)" } ?? "")", a.amount) }
                    amount("Cash", state.cash.balance)
                }
                Section { amount("Together", (state.balance?.total ?? 0) + state.cash.balance).fontWeight(.semibold) }
            }
            .navigationTitle("Your money").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
    private func key(_ c: Color, _ l: String, _ v: Double, line: Bool = false) -> some View {
        LabeledContent { Text(Money.format(v)).monospacedDigit() } label: {
            HStack(spacing: 10) { Capsule().fill(c).frame(width: line ? 4 : 12, height: line ? 16 : 12).frame(width: 12); Text(l) }
        }
    }
    private func amount(_ l: String, _ v: Double) -> some View { LabeledContent(l) { Text(Money.format(v)).monospacedDigit() } }
}
#endif
