import SwiftUI

/// What you tapped in Insights (a category or a store), to show every transaction behind it.
struct TxFilter: Hashable, Identifiable {
    let title: String
    let month: String               // the month you were looking at
    var category: String            // for the icon
    var store: String? = nil        // for the logo
    var categories: Set<String> = []
    var stores: Set<String> = []
    var spendingOnly = true         // the same money the charts count
    var id: String { (store == nil ? "c-" : "s-") + title }
}

/// Every transaction for one category or store: the month you came from, or all time.
struct FilteredTransactions: View {
    @EnvironmentObject var model: AppModel
    let filter: TxFilter
    @State private var items: [Transaction] = []
    @State private var allTime = false
    @State private var loaded = false
    @State private var editing: Transaction?
    @Namespace private var zoom

    private var total: Double { items.reduce(0) { $0 - $1.amount } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header.appear(0)
                Picker("Show", selection: $allTime.animation(Motion.spring)) {
                    Text(Dates.month(filter.month)).tag(false)
                    Text("All time").tag(true)
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: allTime)
                if items.isEmpty && loaded {
                    Text(allTime ? "No transactions yet." : "No transactions in \(Dates.month(filter.month)).")
                        .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 20)
                }
                DayList(items: items, zoom: zoom) { editing = $0 }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .navigationTitle(filter.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .screenBackground()
        .task(id: allTime) { await load() }
        .onChange(of: model.lastUpdated) { _, _ in Task { await load() } }
        .sheet(item: $editing) { t in
            CategorizeSheet(t: t) { await load() }.zoomFrom(t.id, in: zoom)
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            if let s = filter.store { StoreMark(store: s, raw: items.first?.rawName, category: filter.category, size: 52) }
            else { CategoryIcon(category: filter.category, size: 52) }
            VStack(alignment: .leading, spacing: 2) {
                RollingMoney(value: abs(total)).font(.system(size: 32, weight: .bold, design: .rounded))
                Text("\(items.count) transaction\(items.count == 1 ? "" : "s")"
                     + (items.count > 1 ? " · about \(Money.format(abs(total) / Double(items.count))) each" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    private func load() async {
        do {
            let all: [Transaction] = try await model.api.get("api/transactions", query: ["month": allTime ? "all" : filter.month])
            let spend = Set((model.state?.categories ?? []).filter { ["needs", "wants"].contains($0.group) }.map(\.id))
            let hits = all.filter {
                (filter.categories.isEmpty || filter.categories.contains($0.category))
                    && (filter.stores.isEmpty || filter.stores.contains($0.merchant))
                    && (!filter.spendingOnly || spend.contains($0.category))
            }
            guard !Task.isCancelled else { return }
            withAnimation(Motion.spring) { items = hits; loaded = true }
        } catch { if !Task.isCancelled { model.message = error.localizedDescription } }
    }
}

/// Transactions grouped by day, newest first.
struct DayList: View {
    let items: [Transaction]
    let zoom: Namespace.ID
    var fresh: [String: Color] = [:]        // just arrived or just changed: lit up for a moment
    var firstIndex = 1              // where these cards come in the screen's entrance animation
    let onTap: (Transaction) -> Void

    private static func title(_ day: String) -> String {
        if day == AppModel.dayString(Date()) { return "Today" }
        if day == AppModel.dayString(Calendar.current.date(byAdding: .day, value: -1, to: Date())!) { return "Yesterday" }
        let year = String(day.prefix(4))
        return Dates.long(day) + (year == AppModel.monthString(Date()).prefix(4) ? "" : " \(year)")
    }

    var body: some View {
        let days = Dictionary(grouping: items, by: \.date).sorted { $0.key > $1.key }
        ForEach(Array(days.enumerated()), id: \.element.key) { i, group in
            let txs = group.value
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(Self.title(group.key))
                    Spacer()
                    let out = txs.filter { $0.amount < 0 }.reduce(0) { $0 - $1.amount }
                    if out > 0 && txs.count > 1 { Text(Money.format(out)).monospacedDigit().fontWeight(.regular) }       // the day's total
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 4)
                VStack(spacing: 0) {
                    ForEach(Array(txs.enumerated()), id: \.element.id) { n, t in
                        Button { onTap(t) } label: { TxLine(t: t) }.buttonStyle(.press)
                            .background((fresh[t.id] ?? .clear).opacity(0.2), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .zoomSource(t.id, in: zoom)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        if n < txs.count - 1 { Divider().padding(.leading, 64).padding(.trailing, 10) }
                    }
                }
                .clipped()
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .modifier(FirstFewAppear(index: i, first: firstIndex))
            .scrollFade()
        }
    }
}

/// Only the days you see first rise in. The rest are built while you scroll, where an animation would just be in the way.
private struct FirstFewAppear: ViewModifier {
    let index: Int, first: Int
    func body(content: Content) -> some View {
        if index < 3 { content.appear(index + first) } else { content }
    }
}
