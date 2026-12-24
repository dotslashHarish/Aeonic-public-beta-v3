#if os(iOS)
import SwiftUI

/// Several months side by side: what you spent in each, split by category. Tap a month for its amounts, or a category
/// to see only that one across all months.
struct TrendsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage("trendsMonths") private var count = 6
    @AppStorage("trendsRent") private var rent = true
    @Environment(\.dynamicTypeSize) private var type
    @State private var spent: [(date: String, category: String, amount: Double)] = []
    @State private var data: Trends?
    @State private var month: Int?          // the bar you tapped
    @State private var only: String?        // the category you tapped
    @State private var grown = false

    private var shown: [String] { (data?.categories ?? []).filter { rent || $0 != "housing" } }
    private func label(_ c: String) -> String { model.state?.label(for: c) ?? c }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Months", selection: $count) {
                    Text("3 months").tag(3); Text("6 months").tag(6); Text("1 year").tag(12)
                }
                .pickerStyle(.segmented)
                if let d = data {
                    if d.categories.isEmpty {
                        ContentUnavailableView("Nothing to compare yet", systemImage: "chart.bar.xaxis", description: Text("Once you've spent something, your months show up here."))
                    } else {
                        chart(d)
                        list(d)
                        Text(d.full.filter { $0 }.count < 2 ? "Comparisons start once there are two complete months."
                             : explained(d))
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                    }
                } else { ProgressView().frame(minHeight: 300) }
            }
            .padding(16)
        }
        .navigationTitle("Trends").navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .logoRefresh { await model.pullToRefresh() }
        .sensoryFeedback(.selection, trigger: month).sensoryFeedback(.selection, trigger: only)
        .task(id: model.lastUpdated) { await load() }
        .onChange(of: count) { _, _ in withAnimation(Motion.spring) { month = nil; build() } }
        .onChange(of: rent) { _, on in if !on && only == "housing" { withAnimation(Motion.spring) { only = nil } } }
    }

    // MARK: Months

    private func chart(_ d: Trends) -> some View {
        let cats = only.map { [$0] } ?? shown
        let totals = d.amounts(cats), top = max(totals.max() ?? 0, 1), height: CGFloat = 190
        let few = d.months.count <= 6
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading(d)).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                RollingMoney(value: month.map { totals[$0] } ?? d.average(cats), whole: true).font(.system(size: 34, weight: .bold, design: .rounded))
                Text(remark(d, cats, named: true) ?? " ").font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .combine)
            HStack(alignment: .bottom, spacing: few ? 10 : 5) {
                ForEach(Array(d.months.enumerated()), id: \.element) { i, m in
                    let on = month == nil || month == i
                    Button { withAnimation(Motion.spring) { month = month == i ? nil : i } } label: {
                        VStack(spacing: 6) {
                            if few {
                                Text(Money.format(totals[i], whole: true)).font(.caption2.weight(month == i ? .semibold : .regular)).monospacedDigit()
                                    .foregroundStyle(month == i ? .primary : .secondary).lineLimit(1).minimumScaleFactor(0.6)
                            }
                            // The category you spend most on is at the bottom of every bar, so it's easy to follow across.
                            VStack(spacing: 1.5) {
                                ForEach(cats.reversed(), id: \.self) { c in
                                    let v = max(0, d.byCategory[c]?[i] ?? 0)
                                    if v > 0 { Rectangle().fill(Theme.style(c).color).frame(height: max(1, height * v / top * (grown ? 1 : 0))) }
                                }
                            }
                            .frame(maxWidth: 46)
                            .clipShape(RoundedRectangle(cornerRadius: few ? 8 : 5, style: .continuous))
                            .frame(maxWidth: .infinity)
                            .opacity(on ? 1 : 0.35)
                            Text(Dates.shortMonth(m)).font(few ? .caption2.weight(month == i ? .bold : .regular) : .system(size: 10, weight: month == i ? .bold : .regular))
                                .foregroundStyle(month == i ? .primary : .secondary).lineLimit(1).fixedSize()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(Dates.month(m)): \(Money.format(totals[i], whole: true))\(d.full[i] ? "" : ", not a complete month")")
                    .accessibilityAddTraits(month == i ? .isSelected : [])
                }
            }
            .frame(height: height + (few ? 60 : 36), alignment: .bottom)      // room for the labels and the gaps between categories
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            if (d.byCategory["housing"] ?? []).contains(where: { $0 > 0 }) {
                Divider()
                Toggle("Count rent", isOn: $rent.animation(Motion.spring)).font(.subheadline)
            }
        }
        .padding(18)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .onReveal { withReveal(.spring(response: 0.6, dampingFraction: 0.85).delay(0.1)) { grown = true } } reset: { grown = false }
    }

    private func heading(_ d: Trends) -> String {
        let what = only.map(label) ?? "Spent"
        return month.map { "\(what) in \(Dates.monthName(d.months[$0]))" } ?? "\(what), in a normal month"
    }

    private func explained(_ d: Trends) -> String {
        let left = "This month isn't over, so it's left out."
        guard month == nil, let i = d.latest, let o = d.other(i) else { return left }
        return "Amounts are for a normal month, the average of the complete ones. Below them, \(Dates.monthName(d.months[i])) is compared with \(Dates.monthName(d.months[o])). " + left
    }

    /// "€102 more than in October". `named` says which month that is about, when you haven't picked one.
    private func remark(_ d: Trends, _ cats: [String], named: Bool = false) -> String? {
        guard let i = month ?? d.latest else { return nil }
        if !d.full[i] { return d.months[i] == AppModel.monthString(Date()) ? "so far this month" : "not a complete month" }
        guard let x = d.difference(cats, in: i) else { return nil }
        let than = Dates.monthName(d.months[x.than])
        let s = abs(x.amount) < 5 ? "About the same as in \(than)" : "\(Money.format(abs(x.amount), whole: true)) \(x.amount > 0 ? "more" : "less") than in \(than)"
        return named && month == nil ? "\(Dates.monthName(d.months[i])): \(s.prefix(1).lowercased() + s.dropFirst())" : s
    }

    // MARK: Categories

    private func list(_ d: Trends) -> some View {
        let large = type.isAccessibilitySize        // the words need the room of the small bars then
        return VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element) { n, c in
                let a = d.amounts([c]), top = max(a.max() ?? 0, 1), color = Theme.style(c).color
                Button { withAnimation(Motion.spring) { only = only == c ? nil : c } } label: {
                    HStack(spacing: 12) {
                        CategoryIcon(category: c, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(label(c)).font(.subheadline.weight(.medium)).lineLimit(large ? 2 : 1).minimumScaleFactor(0.8)
                            if let r = remark(d, [c]) { Text(r).font(.caption).foregroundStyle(.secondary).lineLimit(large ? 3 : 1).minimumScaleFactor(0.75) }
                        }
                        Spacer(minLength: 6)
                        // The same months as above, each category at its own scale, so small ones show their trend too.
                        if !large { HStack(alignment: .bottom, spacing: 2) {
                            ForEach(Array(d.months.enumerated()), id: \.element) { i, _ in
                                RoundedRectangle(cornerRadius: 1.5).fill(color.opacity(month == nil || month == i ? 1 : 0.3))
                                    .frame(width: d.months.count > 6 ? 3.5 : 6, height: max(2, 26 * max(0, a[i]) / top))
                            }
                        }
                        .frame(height: 26, alignment: .bottom).accessibilityHidden(true) }
                        Text(Money.format(month.map { a[$0] } ?? d.average([c]), whole: true)).font(.system(.subheadline, design: .rounded, weight: .semibold)).monospacedDigit()
                            .frame(minWidth: 48, alignment: .trailing)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .background(only == c ? color.opacity(0.14) : .clear)
                    .opacity(only == nil || only == c ? 1 : 0.45)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(only == c ? .isSelected : [])
                .accessibilityHint(only == c ? "Shows all categories again" : "Shows only this category above")
                if n < shown.count - 1 { Divider().padding(.leading, 60) }
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    // MARK: Data

    private func build() { data = Trends(spent, count: count, today: Day.today) }

    private func load() async {
        guard let all: [Transaction] = try? await model.api.get("api/transactions", query: ["month": "all"]), !Task.isCancelled else {
            if data == nil { build() }
            return
        }
        let spending = Set((model.state?.categories ?? []).filter { ["needs", "wants"].contains($0.group) }.map(\.id))
        spent = all.filter { spending.contains($0.category) }.map { ($0.date, $0.category, -$0.amount) }
        if data == nil { build() } else { withAnimation(Motion.spring) { build() } }
    }
}

/// What else there is on Budget: what's due next, two months compared, and the trend over many.
struct BudgetLinks: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var router = AppRouter.shared
    let month: String
    @State private var next: RegularPayment?

    var body: some View {
        VStack(spacing: 0) {
            NavigationLink { RegularView() } label: { row("Regular payments", next.map { "Next: \($0.name), \(Dates.short(max($0.next, Day.today)))" } ?? "Subscriptions, rent and other bills", "calendar") }
            Divider().padding(.leading, 66)
            NavigationLink { CompareView(month: month) } label: { row("Compare categories", "One month next to another", "arrow.left.arrow.right") }
            Divider().padding(.leading, 66)
            NavigationLink { TrendsView() } label: { row("Trends", "Up to a year at a glance", "chart.bar.xaxis.ascending") }
        }
        .buttonStyle(.press)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .navigationDestination(isPresented: $router.regular) { RegularView() }
        .task(id: model.lastUpdated) { let l: RegularList? = try? await model.api.get("api/regular"); next = l?.payments.first { $0.state == "due" } }
    }

    private func row(_ title: String, _ sub: String, _ icon: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                .frame(width: 36, height: 36).background(Theme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium))
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
    }
}
#endif
