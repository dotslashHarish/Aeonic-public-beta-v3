import Charts
import SwiftUI

// Transactions: month by month. Budget: your own limits, and where the money went.

struct TransactionsTab: View {
    var body: some View {
        MonthPage(title: "Transactions") { month, months in MonthlyTransactions(month: month, months: months) }
    }
}

/// Budget and insights in one place: what's left, your limits, and where the money went.
struct BudgetTab: View {
    var body: some View {
        MonthPage(title: "Budget", opensOnThisMonth: true) { month, months in BudgetPanel(month: month.wrappedValue, months: months) }
            #if os(iOS)
            .askAeonic()
            #endif
    }
}

/// A scrolling screen with the month switcher on top. Swipe right for the month before, left for the month after.
struct MonthPage<Content: View>: View {
    @EnvironmentObject var model: AppModel
    let title: String
    var opensOnThisMonth = false
    @ViewBuilder let content: (Binding<String>, [MonthTotal]) -> Content
    @State private var months: [MonthTotal] = []
    @State private var month: String = AppModel.monthString(Date())
    @State private var slide: CGFloat = 0       // the page follows your finger a little
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func neighbour(_ d: Int) -> String? {
        guard let i = months.firstIndex(where: { $0.month == month }), months.indices.contains(i + d) else { return nil }
        return months[i + d].month
    }

    #if os(iOS)
    private var swipe: MonthSwipe {
        MonthSwipe { x in
            guard !reduceMotion && !CalmAnimations.never else { return }
            slide = x * (neighbour(x > 0 ? -1 : 1) == nil ? 0.12 : 0.45)      // stiffer when there's no month that way
        } onEnd: { step in
            guard step != 0, let next = neighbour(step) else { withAnimation(Motion.spring) { slide = 0 }; return }
            if !reduceMotion && !CalmAnimations.never { slide = step > 0 ? 90 : -90 }                    // the new month comes in from its side
            withAnimation(Motion.spring) { month = next; slide = 0 }
        }
    }
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                MonthSwitcher(month: $month, months: months)
                VStack(alignment: .leading, spacing: 16) { content($month, months) }.offset(x: slide)
            }
            .sensoryFeedback(.selection, trigger: month)
            .padding(16)        // the same space under the title as on Overview
        }
        #if os(iOS)
        .gesture(swipe)
        #endif
        .tabTitle(title)
        .screenBackground()
        .task(id: model.lastUpdated) { await loadMonths() }       // a split or new payment changes the totals too
        .logoRefresh(refresh)
    }

    @MainActor private func refresh() async {
        await model.pullToRefresh()
        await loadMonths()
    }

    func loadMonths() async {
        do {
            let m: [MonthTotal] = try await model.api.get("api/months")
            let firstLoad = months.isEmpty
            months = m
            // Open on the newest month that has spending, so the charts are never blank at the start of a month.
            if firstLoad, !opensOnThisMonth, let cur = m.first(where: { $0.month == month }), cur.spent == 0,
               let latest = m.last(where: { $0.spent > 0 }) {
                month = latest.month
            }
        } catch { if !Task.isCancelled { model.message = error.localizedDescription } }
    }
}

/// ‹ November 2026 › with the arrows limited to months you have data for.
struct MonthSwitcher: View {
    @Binding var month: String
    let months: [MonthTotal]
    var index: Int? { months.firstIndex { $0.month == month } }
    @State private var backTaps = 0
    @State private var forwardTaps = 0
    @State private var direction = 1
    var body: some View {
        HStack {
            Button { step(-1) } label: {
                Image(systemName: "chevron.left").font(.body.weight(.semibold)).frame(width: 40, height: 40)
                    .symbolEffect(.bounce, options: .nonRepeating, value: backTaps)
            }
            .disabled((index ?? 0) <= 0)
            .accessibilityLabel("Previous month")
            Spacer()
            Text(Dates.month(month)).font(.headline)
                .contentTransition(.numericText(countsDown: direction < 0))
                .animation(Motion.spring, value: month)
            Spacer()
            Button { step(1) } label: {
                Image(systemName: "chevron.right").font(.body.weight(.semibold)).frame(width: 40, height: 40)
                    .symbolEffect(.bounce, options: .nonRepeating, value: forwardTaps)
            }
            .disabled(index == nil || index! >= months.count - 1)
            .accessibilityLabel("Next month")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        #if os(iOS)
        .glassEffect(.regular.interactive(), in: Capsule())
        #else
        .background(Theme.card, in: Capsule())
        #endif
    }
    func step(_ d: Int) {
        guard let i = index, months.indices.contains(i + d) else { return }
        direction = d
        if d < 0 { backTaps += 1 } else { forwardTaps += 1 }
        withAnimation(Motion.spring) { month = months[i + d].month }
    }
}

// MARK: Transactions, month by month

struct MonthlyTransactions: View {
    @EnvironmentObject var model: AppModel
    @Binding var month: String
    let months: [MonthTotal]
    @State private var items: [Transaction] = []
    @State private var loaded = ""          // the month the list is showing
    @State private var fresh: [String: Color] = [:]
    @State private var search = ""
    @State private var only: String?        // one category, picked above the list
    @State private var showAdd = false
    @State private var editing: Transaction?
    @Namespace private var zoom

    var shown: [Transaction] {
        let q = search.lowercased()
        let items = only == nil ? items : items.filter { $0.category == only }
        return q.isEmpty ? items : items.filter { $0.merchant.lowercased().contains(q) || $0.rawName.lowercased().contains(q) }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {     // days are built as you reach them
            MonthBarsCard(months: months, selected: $month, moneyIn: items.filter { $0.amount > 0 }.reduce(0) { $0 + $1.amount }, count: items.count)
                .appear(0)

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search stores", text: $search).textInputAutocapitalizationNever().dictates($search, search: true)
                }
                .padding(.horizontal, 14).frame(height: 42)
                .background(Theme.card, in: Capsule())
                Button { showAdd = true } label: {
                    Image(systemName: "plus").font(.body.weight(.bold)).frame(width: 42, height: 42)
                }
                #if os(iOS)
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                #else
                .buttonStyle(.ink)
                #endif
                .accessibilityLabel("Add a transaction")
            }

            if chips.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(nil, "All")
                        ForEach(chips, id: \.self) { chip($0, model.state?.label(for: $0) ?? $0) }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
                .sensoryFeedback(.selection, trigger: only)
            }

            if shown.isEmpty {
                Text(search.isEmpty ? "No transactions in \(Dates.month(month))." : "Nothing matches “\(search)”.")
                    .font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20).frame(maxWidth: .infinity)
            }
            DayList(items: shown, zoom: zoom, fresh: fresh, firstIndex: 2) { editing = $0 }
            Text("Tap a transaction to split it, change its category, or see everything from that store.").font(.caption).foregroundStyle(.secondary)
        }
        .task(id: month) { await load() }
        .onChange(of: chips) { _, now in if let o = only, !now.contains(o) { only = nil } }
        .onChange(of: model.lastUpdated) { _, _ in Task { await load() } }
        .sheet(isPresented: $showAdd) { AddTransactionView { await load() } }
        .sheet(item: $editing) { t in
            CategorizeSheet(t: t) { await load() }
                .zoomFrom(t.id, in: zoom)   // opens out of the row you tapped
        }
    }

    /// This month's categories, the ones you spent most on first.
    private var chips: [String] {
        Dictionary(grouping: items, by: \.category).mapValues { $0.reduce(0) { $0 + abs($1.amount) } }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    private func chip(_ id: String?, _ label: String) -> some View {
        let on = only == id
        return Button { withAnimation(Motion.spring) { only = on ? nil : id } } label: {
            HStack(spacing: 6) {
                if let id { Image(systemName: Theme.style(id).icon).font(.caption.weight(.semibold)).foregroundStyle(on ? Theme.onAccent : Theme.style(id).color) }
                Text(label).font(.subheadline.weight(.medium)).foregroundStyle(on ? Theme.onAccent : .primary)
            }
            .padding(.horizontal, 13).frame(height: 34)
            .background(on ? Theme.accent : Theme.card, in: Capsule())
        }
        .buttonStyle(.press)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    func load() async {
        do {
            let t: [Transaction] = try await model.api.get("api/transactions", query: ["month": month])
            guard !Task.isCancelled else { return }
            guard t != items || loaded != month else { return }
            guard loaded == month, !items.isEmpty else { items = t; loaded = month; return }
            // Same month, something new: rows slide in and make room, and what's new or changed lights up.
            let before = Dictionary(items.map { ($0.id, $0.category) }, uniquingKeysWith: { a, _ in a })
            let news = t.filter { before[$0.id] != $0.category }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                items = t
                if news.count <= 8 { fresh = Dictionary(news.map { ($0.id, Theme.style($0.category).color) }, uniquingKeysWith: { a, _ in a }) }
            }
            guard !fresh.isEmpty else { return }
            Task { try? await Task.sleep(for: .seconds(2)); withAnimation(.easeOut(duration: 0.7)) { fresh = [:] } }
        } catch { if !Task.isCancelled { model.message = error.localizedDescription } }
    }
}

extension View {
    @ViewBuilder func textInputAutocapitalizationNever() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        self
        #endif
    }
}

struct TxLine: View {
    @EnvironmentObject var model: AppModel
    let t: Transaction
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            StoreMark(store: t.merchant, raw: t.rawName, category: t.category, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(t.merchant).font(.body.weight(.medium)).lineLimit(1)
                    if t.source == "cash" { Pill(text: "cash") }
                    if t.source == "friend" { Pill(text: "friend paid") }
                    if t.pending == 1 && t.category != "pending" { Pill(text: "pending") }
                }
                Text((model.state?.label(for: t.category) ?? t.category)
                     + (t.splitGroup.map { " · \($0)" } ?? "")
                     + (t.splitPeople.map { " · your part of \(Money.format(-(t.fullAmount ?? t.amount)))" + (t.splitGroup == nil ? ", split by \($0)" : "") } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text((t.amount > 0 ? "+" : "") + Money.format(t.amount)).font(.system(.body, design: .rounded, weight: .semibold)).monospacedDigit()
                .foregroundStyle(t.amount > 0 ? Theme.accent : .primary)
                .layoutPriority(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Monthly spending as bars; tap a bar to open that month. Newest months on the right, scrolls sideways
/// when there are many, so bars never get squeezed on a phone.
struct MonthBarsCard: View {
    let months: [MonthTotal]
    @Binding var selected: String
    var moneyIn = 0.0
    var count = 0
    @State private var grown = false
    private static let abbr: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM"; f.locale = Locale(identifier: "en_GB"); return f }()

    func short(_ m: String) -> String { Dates.date(m + "-01").map { Self.abbr.string(from: $0) } ?? m }

    var body: some View {
        Card {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Spent").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    RollingMoney(value: months.first { $0.month == selected }?.spent ?? 0).font(.system(size: 34, weight: .bold, design: .rounded))
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    if moneyIn > 0 { Text("+\(Money.format(moneyIn)) in").foregroundStyle(Theme.accent) }
                    Text("\(count) transaction\(count == 1 ? "" : "s")").foregroundStyle(.secondary)
                    #if os(iOS)
                    NavigationLink { TrendsView() } label: { Label("Trends", systemImage: "chart.bar.xaxis.ascending").fontWeight(.medium).foregroundStyle(Theme.accent) }
                    #endif
                }
                .font(.subheadline).monospacedDigit().contentTransition(.numericText()).animation(Motion.spring, value: count)
                .padding(.bottom, 5)
            }
            if months.allSatisfy({ $0.spent == 0 }) {
                Text("No spending recorded yet.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                let top = max(1, months.map(\.spent).max() ?? 1)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .bottom, spacing: 10) {
                            ForEach(Array(months.enumerated()), id: \.element.id) { i, m in
                                let on = m.month == selected
                                Button { withAnimation(Motion.spring) { selected = m.month } } label: {
                                    VStack(spacing: 6) {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(on ? Theme.chart : Theme.chart.opacity(0.25))
                                            .frame(width: 40, height: max(4, 76 * m.spent / top * (grown ? 1 : 0)))
                                            // Bars spring up one after another, newest first.
                                            .animation(.spring(response: 0.6, dampingFraction: 0.72).delay(0.1 + 0.05 * Double(min(months.count - 1 - i, 8))), value: grown)
                                        Text(short(m.month)).font(.caption2.weight(on ? .bold : .regular))
                                            .foregroundStyle(on ? .primary : .secondary)
                                    }
                                    .frame(minWidth: 44)
                                }
                                .buttonStyle(.plain)
                                .id(m.month)
                                .accessibilityLabel("\(Dates.month(m.month)): \(Money.format(m.spent, whole: true)) spent")
                            }
                        }
                        .frame(height: 100, alignment: .bottom)
                        .padding(.horizontal, 2)
                    }
                    .onAppear { proxy.scrollTo(selected, anchor: .trailing) }
                    .onReveal { grown = true } reset: { grown = false }
                    .onChange(of: selected) { _, m in withAnimation { proxy.scrollTo(m, anchor: .center) } }
                }
            }
        }
    }
}

/// Change one transaction's category, or every purchase at that store.
struct CategorizeSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var height = PresentationDetent.medium
    @Environment(\.dismiss) private var dismiss
    let t: Transaction
    var onDone: () async -> Void
    @State private var category = ""
    @State private var wholeStore = false
    @State private var newCategory = false
    var group: String { model.state?.categories.first { $0.id == t.category }?.group ?? "" }

    var body: some View {
        NavigationStack {
            AppForm {
                Section {
                    HStack(spacing: 12) {
                        StoreMark(store: t.merchant, raw: t.rawName, category: t.category, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.merchant).font(.headline)
                            Text(Money.format(t.amount)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        // The category you're giving it, changing as you choose.
                        if !category.isEmpty {
                            CategoryIcon(category: category, size: 36)
                                .contentTransition(.symbolEffect(.replace))
                                .animation(Motion.spring, value: category)
                                .id("category").accessibilityHidden(true)
                        }
                    }
                    NavigationLink {
                        StorePicker { name, _ in
                            Task {
                                await model.setStore(t, to: name)
                                await onDone()
                                dismiss()
                            }
                        }
                    } label: { LabeledContent("Store", value: t.rawName == "Card payment" && t.merchant == "Card payment" ? "Choose" : t.merchant) }
                    LabeledContent("Date", value: Dates.long(t.date))
                    Text(t.rawName).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                #if os(iOS)
                if t.splitPeople != nil || (t.amount < 0 && t.source != "friend" && ["needs", "wants"].contains(group)) {
                    Section {
                        NavigationLink { SplitEditor(t: t) { dismiss() }.task { try? await Task.sleep(for: .milliseconds(450)); height = .large } } label: {
                            Label(t.splitGroup.map { "Split in \($0)" } ?? t.splitPeople.map { "Split by \($0) people" } ?? "Split with friends", systemImage: "person.2.fill")
                        }
                    }
                }
                if let g = t.splitGroup, let id = t.splitGroupId {
                    Section { Button { dismiss(); AppRouter.shared.open(group: id) } label: { Label(t.source == "friend" ? "A friend paid. See it in \(g)" : "See it in \(g)", systemImage: "arrow.up.right") } }
                }
                #endif
                Section {
                    Picker("Category", selection: $category) {
                        if category == "pending" { Text("Choose…").tag("pending") }
                        ForEach(model.state?.choices ?? []) { Text($0.label).tag($0.id) }
                    }
                    #if os(iOS)
                    Button { newCategory = true } label: { Label("New category", systemImage: "plus.circle") }
                    #endif
                    if t.pending == 0 && t.merchant != "Card payment" {
                        Toggle("Every purchase at \(t.merchant)", isOn: $wholeStore).tint(Theme.accent)
                    }
                } footer: {
                    if t.pending == 1 {
                        Text("Your bank hasn't booked this payment yet. Aeonic keeps the category you choose when it does.")
                    } else {
                        Text(wholeStore ? "Past and future purchases at \(t.merchant) use this category." : "Only this transaction changes.")
                    }
                }
                Section("See all transactions") {
                    let spending = ["needs", "wants"].contains(group), month = String(t.date.prefix(7))
                    let label = model.state?.label(for: t.category) ?? t.category
                    NavigationLink {
                        FilteredTransactions(filter: TxFilter(title: t.merchant, month: month, category: t.category, store: t.merchant,
                                                              stores: [t.merchant], spendingOnly: spending))
                    } label: { Label(t.merchant, systemImage: "storefront.fill") }
                    NavigationLink {
                        FilteredTransactions(filter: TxFilter(title: label, month: month, category: t.category,
                                                              categories: [t.category], spendingOnly: spending))
                    } label: { Label(label, systemImage: Theme.style(t.category).icon) }
                }
            }
            .navigationTitle("Transaction")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            if wholeStore { await model.setStoreCategory(t.merchant, to: category) }
                            else { await model.setCategory(t, to: category) }
                            await onDone()
                            dismiss()
                        }
                    }
                    .disabled(category.isEmpty || category == "pending")
                }
            }
            .onAppear { if category.isEmpty { category = t.category } }
            #if os(iOS)
            .sheet(isPresented: $newCategory) { CategoryEditor { id in category = id } }
            #endif
        }
        .presentationDetents([.medium, .large], selection: $height)
    }
}

// MARK: Where the money went

struct Slice: Identifiable {
    let id: String
    let label: String
    let amount: Double
    let color: Color
}

/// Every category you spent on, each in its own colour. The list underneath has the amounts.
struct CategoryDonutCard: View {
    let state: AppState
    let zoom: Namespace.ID
    let onOpen: (TxFilter) -> Void
    @State private var picked: String?

    var slices: [Slice] {
        let cats = state.categories.filter { $0.group == "needs" || $0.group == "wants" }
            .map { ($0, state.summary.byCat[$0.id] ?? 0) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
        return cats.map { c in Slice(id: c.0.id, label: c.0.label, amount: c.1, color: Theme.style(c.0.id).color) }
    }

    private func filter(_ s: Slice) -> TxFilter {
        TxFilter(title: s.label, month: state.month, category: s.id, categories: [s.id])
    }
    private func open(_ s: Slice) {
        withAnimation(Motion.quick) { picked = s.id }
        onOpen(filter(s))
    }

    var body: some View {
        let data = slices
        let total = data.reduce(0) { $0 + $1.amount }
        Card(title: "Spent by category", trailing: total > 0 ? Money.format(total, whole: true) : nil) {
            if data.isEmpty {
                Text("No spending in \(Dates.month(state.month)).").font(.subheadline).foregroundStyle(.secondary)
            } else {
                let focus = data.first { $0.id == picked }
                DonutChart(items: data.map { .init(id: $0.id, value: $0.amount, color: $0.color) }, highlighted: picked, thickness: 30) { id in
                    if let s = data.first(where: { $0.id == id }) { open(s) }
                }
                    .sensoryFeedback(.selection, trigger: picked) { _, new in new != nil }
                    .onReveal { withAnimation(Motion.spring) { picked = nil } }
                    .frame(width: 210, height: 210)
                    .overlay {
                        VStack(spacing: 2) {
                            Text(Money.format(focus?.amount ?? total, whole: true)).font(.title3.weight(.bold)).monospacedDigit()
                                .contentTransition(.numericText(value: focus?.amount ?? total))
                            Text(focus?.label ?? "spent").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                .multilineTextAlignment(.center).frame(maxWidth: 120)
                        }
                        .animation(Motion.spring, value: picked)
                        .allowsHitTesting(false)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .accessibilityElement()
                    .accessibilityLabel(data.map { "\($0.label) \(Int(($0.amount / total * 100).rounded())) percent" }.joined(separator: ", "))
                VStack(spacing: 2) {
                    ForEach(data) { s in
                        Button { open(s) } label: {
                            HStack(spacing: 10) {
                                CategoryIcon(category: s.id, size: 26)
                                Text(s.label).font(.subheadline).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(Money.format(s.amount)).font(.subheadline).monospacedDigit()
                                Text("\(Int((s.amount / total * 100).rounded()))%").font(.caption).foregroundStyle(.secondary)
                                    .monospacedDigit().frame(width: 38, alignment: .trailing)
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 6).padding(.horizontal, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.press)
                        .zoomSource(filter(s).id, in: zoom)
                    }
                }
            }
        }
    }
}

/// Where you shopped: a pie with the five biggest stores, each with its logo, and the rest as one slice, then every store with its amount.
struct StoreBarsCard: View {
    let state: AppState
    let zoom: Namespace.ID
    let onOpen: (TxFilter) -> Void
    @State private var showAll = false
    @State private var picked: String?

    /// The stores with a slice and a colour of their own. The rest share one grey slice.
    private static let inPie = 5
    private static let rest = "Other"
    /// Rent and insurance aren't shops and would dwarf the rest of the pie. They stay in the list below it.
    private static let notShops: Set<String> = ["housing", "insurance"]

    var body: some View {
        let all = state.summary.stores.filter { $0.total > 0 }
        let shops = all.filter { !Self.notShops.contains($0.category) }
        let colors = Dictionary(zip(shops.prefix(Self.inPie).map(\.merchant), Theme.slots), uniquingKeysWith: { a, _ in a })
        let stores = showAll ? all : Array(all.prefix(8))
        let top = max(1, all.first?.total ?? 1)
        Card(title: "Spent by store", trailing: all.isEmpty ? nil : "\(all.count) store\(all.count == 1 ? "" : "s")") {
            if all.isEmpty {
                Text("No purchases in \(Dates.month(state.month)).").font(.subheadline).foregroundStyle(.secondary)
            } else {
                if !shops.isEmpty { VStack(spacing: 12) { pie(shops, colors) }.revealWhenSeen() }
                VStack(spacing: 4) {
                    ForEach(stores) { s in
                        Button { open(s) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(alignment: .center, spacing: 10) {
                                    StoreMark(store: s.merchant, raw: s.raw, category: s.category, size: 28)
                                    Text(s.merchant).font(.subheadline.weight(.medium)).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(Money.format(s.total)).font(.subheadline).monospacedDigit()
                                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                Meter(fraction: s.total / top, tint: colors[s.merchant] ?? Theme.other, height: 8)
                                Text("\(s.count) purchase\(s.count == 1 ? "" : "s") · \(state.label(for: s.category))")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.press)
                        .zoomSource("s-" + s.merchant, in: zoom)
                        .accessibilityElement(children: .combine)
                    }
                    if all.count > 8 {
                        Button(showAll ? "Show top 8" : "Show all \(all.count) stores") { withAnimation(Motion.spring) { showAll.toggle() } }
                            .font(.subheadline.weight(.medium))
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: picked) { _, new in new != nil }
        .onReveal { withAnimation(Motion.spring) { picked = nil } }
    }

    private func open(_ s: StoreStat) {
        withAnimation(Motion.quick) { picked = s.merchant }
        onOpen(TxFilter(title: s.merchant, month: state.month, category: s.category, store: s.merchant, stores: [s.merchant]))
    }

    @ViewBuilder
    private func pie(_ shops: [StoreStat], _ colors: [String: Color]) -> some View {
        let total = shops.reduce(0) { $0 + $1.total }
        let main = Array(shops.prefix(Self.inPie)), others = shops.dropFirst(Self.inPie)
        let items = main.map { DonutChart.Item(id: $0.merchant, value: $0.total, color: colors[$0.merchant] ?? Theme.other) }
            + (others.isEmpty ? [] : [DonutChart.Item(id: Self.rest, value: others.reduce(0) { $0 + $1.total }, color: Theme.other)])
        let amount = items.first { $0.id == picked }?.value ?? total
        let size: CGFloat = 188, ring = size / 2 + 24
        DonutChart(items: items, highlighted: items.contains { $0.id == picked } ? picked : nil, thickness: 28) { id in
            if let s = main.first(where: { $0.merchant == id }) { open(s) }
            else { withAnimation(Motion.spring) { picked = picked == id ? nil : id; showAll = true } }      // the stores in it are in the list
        }
            .frame(width: size, height: size)
            .overlay {
                VStack(spacing: 2) {
                    Text(Money.format(amount, whole: true)).font(.title3.weight(.bold)).monospacedDigit()
                        .contentTransition(.numericText(value: amount))
                    Text(items.first { $0.id == picked }.map { $0.id == Self.rest ? "in \(others.count) other store\(others.count == 1 ? "" : "s")" : $0.id } ?? "in stores").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: 104)
                }
                .allowsHitTesting(false)
            }
            .overlay {
                ForEach(Array(logos(main, total).enumerated()), id: \.element.0.merchant) { i, spot in
                    let (s, turn) = spot
                    Button { open(s) } label: { StoreMark(store: s.merchant, raw: s.raw, category: s.category, size: 30) }
                        .buttonStyle(.press)
                        .scaleEffect(picked == s.merchant ? 1.15 : 1)
                        .modifier(PopIn(delay: 0.35 + 0.07 * Double(i)))
                        .offset(x: sin(turn * 2 * .pi) * (ring + (picked == s.merchant ? 7 : 0)),
                                y: -cos(turn * 2 * .pi) * (ring + (picked == s.merchant ? 7 : 0)))
                        .accessibilityHidden(true)
                }
                if let last = items.last, last.id == Self.rest {
                    let turn = 1 - last.value / max(total, 0.01) / 2
                    Text(Self.rest).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .modifier(PopIn(delay: 0.35 + 0.07 * Double(main.count)))
                        .offset(x: sin(turn * 2 * .pi) * ring, y: -cos(turn * 2 * .pi) * ring)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: size + 82, height: size + 82)
            .frame(maxWidth: .infinity)
        if shops.count < state.summary.stores.filter({ $0.total > 0 }).count {
            Text("The chart leaves out rent and insurance.").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    /// Each store's logo sits beside the middle of its slice. Biggest first; one that would overlap another is left out.
    private func logos(_ shops: [StoreStat], _ total: Double) -> [(StoreStat, Double)] {
        var out: [(StoreStat, Double)] = [], at = 0.0
        for s in shops {
            let part = s.total / max(total, 0.01), mid = at + part / 2
            at += part
            let clear = out.allSatisfy { let d = abs($0.1 - mid); return min(d, 1 - d) > 0.05 }
            if clear { out.append((s, mid)) }
        }
        return out
    }
}

/// Pops a small view in with a bounce when its screen opens.
struct PopIn: ViewModifier {
    var delay: Double
    @State private var shown = false
    func body(content: Content) -> some View {
        content.scaleEffect(shown ? 1 : 0.01).opacity(shown ? 1 : 0)
            .onReveal { withReveal(.spring(response: 0.45, dampingFraction: 0.62).delay(delay)) { shown = true } } reset: { shown = false }
    }
}

// MARK: Budget

struct BudgetPanel: View {
    @EnvironmentObject var model: AppModel
    let month: String
    var months: [MonthTotal] = []
    @Namespace private var zoom
    @State private var state: AppState?     // the month you're looking at
    @State private var open: TxFilter?      // the category or store you tapped
    @State private var editing = false
    var spent: Double { state?.summary.spent ?? 0 }
    var limit: Double { state?.spendBudget ?? 0 }       // what you can spend this month

    var thisMonth: Bool { month == AppModel.monthString(Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let s = state {
                Button { editing = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(thisMonth ? "Left this month" : "Left in \(Dates.month(month))").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                                RollingMoney(value: limit - spent).font(.system(size: 34, weight: .bold, design: .rounded))
                                    .fixedSize()
                                    .foregroundStyle(limit - spent < 0 ? Theme.bad : .primary)
                                #if os(iOS)
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 12) { ForEach(rings(s)) { BudgetRings.Legend(ring: $0) } }
                                    VStack(alignment: .leading, spacing: 4) { ForEach(rings(s)) { BudgetRings.Legend(ring: $0) } }
                                }
                                #endif
                            }
                            .layoutPriority(1)   // the amount keeps its full size
                            Spacer(minLength: 0)
                            #if os(iOS)
                            BudgetRings(rings: rings(s))
                            #endif
                        }
                        #if os(macOS)
                        Meter(fraction: limit > 0 ? spent / limit : 0, tint: spent > limit ? Theme.bad : (spent >= limit * 0.8 ? Theme.warn : Theme.chart))
                        #endif
                        HStack(alignment: .firstTextBaseline) {
                            Text(budgetLine(s)).font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Label("Adjust", systemImage: "slider.horizontal.3").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                }
                .buttonStyle(.press)
                .accessibilityHint("Opens your monthly budget")
                .appear(0).scrollFade()
                #if os(iOS)
                BudgetLinks(month: month).appear(1).scrollFade()
                #endif
                CategoryDonutCard(state: s, zoom: zoom) { open = $0 }.appear(1).scrollFade()
                StoreBarsCard(state: s, zoom: zoom) { open = $0 }.appear(4).scrollFade()
                insights
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 300)
            }
        }
        .navigationDestination(item: $open) { f in FilteredTransactions(filter: f).zoomFrom(f.id, in: zoom) }
        #if os(iOS)
        .sheet(isPresented: $editing) { BudgetEditor(showsMonth: thisMonth) }
        #endif
        .task(id: "\(month) \(model.lastUpdated?.timeIntervalSince1970 ?? 0)") { await load() }
    }

    /// The month's recap and weekly reports.
    @ViewBuilder var insights: some View {
        #if os(iOS)
        // This month isn't over, so it's last month's recap then.
        let done = thisMonth ? AskPeriod.shift(month, -1) : month
        if done < AppModel.monthString(Date()), !thisMonth || months.contains(where: { $0.month == done && $0.spent > 0 }) {
            Button { AppRouter.shared.recapMonth = done } label: { link("\(Dates.month(done)) recap", "sparkles") }
                .buttonStyle(.press)
                .appear(7)
        }
        #endif
        NavigationLink { ReportsView().zoomFrom("reports", in: zoom) } label: {
            link("Weekly reports", "calendar").zoomSource("reports", in: zoom)
        }
        .buttonStyle(.press)
        .appear(7)
    }

    private func link(_ title: String, _ icon: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    func load() async {
        do {
            let s: AppState = try await model.api.get("api/state", query: ["month": month])
            guard !Task.isCancelled else { return }     // you've already moved on to another month
            // The rings and slices stretch to the new month instead of starting over.
            if state == nil { state = s } else { withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { state = s } }
        } catch { if !Task.isCancelled { model.message = error.localizedDescription } }
    }

    #if os(iOS)
    /// Needs and Wants against the limits you set. Pending payments count as Wants until they're booked.
    func rings(_ s: AppState) -> [BudgetRings.Ring] {
        [("Needs", "needs", Theme.chart), ("Wants", "wants", Theme.chartSecond)].map { name, group, color in
            let cats = s.categories.filter { $0.group == group }
            return BudgetRings.Ring(id: name, used: cats.reduce(0) { $0 + (s.summary.byCat[$1.id] ?? 0) },
                                    budget: cats.reduce(0) { $0 + (s.budgets[$1.id] ?? 0) }, color: color)
        }
    }
    #endif

    /// "€989 spent of €1,180". The amount per day is on the Overview, from your real balance, so there's only one.
    func budgetLine(_ s: AppState) -> String {
        "\(Money.format(spent, whole: true)) spent of \(Money.format(limit, whole: true))"
    }
}

#if os(iOS)
/// Everything about your budget in one place: the month's total, every category and what you want to save.
struct BudgetEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let showsMonth: Bool                        // opened from this month: shows what's left of it
    @State private var total = ""               // empty: the categories are added up
    @State private var amounts: [String: String] = [:]      // only what you've changed
    @State private var ready = false
    @State private var busy = false
    @State private var adding = false
    @State private var unused = false           // the categories you haven't spent anything on are open
    @State private var steps = 0
    @FocusState private var typing: String?

    private var groups: [(String, [Category])] {
        let all = model.state?.choices ?? []
        return [("Needs", all.filter { $0.group == "needs" }), ("Wants", all.filter { $0.group == "wants" }),
                ("Saving", (model.state?.categories ?? []).filter { $0.group == "save" })]
    }
    private var used: [String: Double] { model.state?.summary.byCat ?? [:] }
    /// Needs and Wants with nothing spent yet, together at the end. While that's all of them, as on the 1st, they stay where they are.
    private var untouched: [Category] {
        let all = groups.filter { $0.0 != "Saving" }.flatMap(\.1), none = all.filter { abs(used[$0.id] ?? 0) < 0.005 }
        return none.count == all.count ? [] : none
    }
    private var spent: Double? { showsMonth ? model.state?.summary.spent : nil }
    private func text(_ id: String) -> String { amounts[id] ?? model.state?.budgets[id].map(Self.plain) ?? "" }

    static func plain(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v) }
    private func number(_ s: String?) -> Double { max(0, Double((s ?? "").replacingOccurrences(of: ",", with: ".")) ?? 0) }
    private var limit: Double { number(total) }
    private var categories: Double { groups.filter { $0.0 != "Saving" }.flatMap(\.1).reduce(0) { $0 + number(text($1.id)) } }
    private var budget: Double { limit > 0 ? limit : categories }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 16) {
                    let rest = untouched, hidden = Set(rest.map(\.id))
                    top
                    ForEach(groups.map { ($0.0, $0.1.filter { !hidden.contains($0.id) }) }.filter { !$0.1.isEmpty }, id: \.0) { name, cats in
                        if name == "Saving" { notSpent(rest) }
                        Card(title: name, trailing: Money.format(budgeted(cats), whole: true) + "/mo") {
                            rows(cats)
                            if name == "Saving" { Text("What you want to put aside each month. Ask Aeonic keeps it out of what you can spend.").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if !groups.contains(where: { $0.0 == "Saving" && !$0.1.isEmpty }) { notSpent(rest) }
                    Button { adding = true } label: {
                        Label("Add category", systemImage: "plus.circle.fill").font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 16).foregroundStyle(Theme.accent)
                            .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    }
                    .buttonStyle(.press)
                }
                .padding(16)
            }
            .sheet(isPresented: $adding) {
                CategoryEditor { id in Task { unused = true; try? await Task.sleep(for: .milliseconds(450)); typing = id } }      // straight to its budget
            }
            .onAppear {
                guard !ready else { return }
                ready = true
                total = model.state?.totalBudget.map(Self.plain) ?? ""
            }
            .keyboardDone()
            .screenBackground()
            .navigationTitle("Monthly budget").navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.selection, trigger: steps)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        busy = true
                        let each = Dictionary(uniqueKeysWithValues: groups.flatMap(\.1).map { ($0.id, number(text($0.id))) })
                        Task {
                            await model.saveBudgets(each.merging(["total": limit]) { $1 })
                            dismiss()
                        }
                    }
                    .disabled(busy)
                }
            }
        }
    }

    private var top: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("€").font(.system(size: 30, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                TextField(Self.plain(categories.rounded()), text: $total)
                    .font(.system(size: 48, weight: .bold, design: .rounded)).monospacedDigit()
                    .keyboardType(.decimalPad).focused($typing, equals: "total").dictatesAmount($total).fixedSize()
                    .accessibilityLabel("Monthly budget in euros")
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
            .onTapGesture { typing = "total" }
            if let spent {
                let left = budget - spent
                Text(left >= 0 ? "\(Money.format(left, whole: true)) left"
                               : "\(Money.format(-left, whole: true)) over already")
                    .font(.subheadline.weight(.medium)).foregroundStyle(left < 0 ? Theme.bad : .primary)
            }
            Text(note).font(.footnote).foregroundStyle(limit > 0 && categories > limit + 0.5 ? Theme.warn : .secondary).multilineTextAlignment(.center)
            if limit > 0 {
                Button("Use my categories instead (\(Money.format(categories, whole: true)))") { total = "" }.font(.footnote.weight(.semibold)).tint(Theme.accent)
            }
        }
        .padding(.vertical, 8)
    }

    private func budgeted(_ cats: [Category]) -> Double { cats.reduce(0) { $0 + number(text($1.id)) } }

    private func rows(_ cats: [Category]) -> some View {
        ForEach(Array(cats.enumerated()), id: \.element.id) { i, c in
            row(c)
            if i < cats.count - 1 { Divider() }
        }
    }

    /// Closed until you open it. How many there are and what they add up to always shows, so no budget is hidden.
    @ViewBuilder private func notSpent(_ cats: [Category]) -> some View {
        if !cats.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Button { withAnimation(Motion.spring) { unused.toggle() } } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nothing spent yet").font(.headline).foregroundStyle(Color.primary)
                            Text("\(cats.count) categor\(cats.count == 1 ? "y" : "ies") · \(Money.format(budgeted(cats), whole: true)) budgeted")
                                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(unused ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                .accessibilityValue(unused ? "Open" : "Closed")
                if unused { rows(cats) }
            }
            .padding(18)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    private func row(_ c: Category) -> some View {
        let v = number(text(c.id)), u = used[c.id] ?? 0, saving = c.group == "save"
        return HStack(spacing: 12) {
            CategoryIcon(category: c.id, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.label).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                Text("\(Money.format(u, whole: true)) \(saving ? "saved" : "spent")").font(.caption).foregroundStyle(!saving && u > v ? Theme.bad : .secondary)
            }
            Spacer(minLength: 4)
            step("minus", c, -5).disabled(v <= 0)
            TextField("0", text: Binding(get: { text(c.id) }, set: { amounts[c.id] = $0 }))
                .keyboardType(.decimalPad).multilineTextAlignment(.center).monospacedDigit().font(.body.weight(.semibold))
                .frame(width: 56).focused($typing, equals: c.id)
                .dictatesAmount(Binding { text(c.id) } set: { amounts[c.id] = $0 })
                .accessibilityLabel("\(c.label) budget in euros")
            step("plus", c, 5)
        }
        .contentShape(Rectangle())
        .onTapGesture { typing = c.id }
    }

    /// Goes to the next five euros; hold to keep going.
    private func step(_ icon: String, _ c: Category, _ d: Double) -> some View {
        Button {
            let v = number(text(c.id))
            amounts[c.id] = Self.plain(max(0, d > 0 ? (v / 5).rounded(.down) * 5 + 5 : (v / 5).rounded(.up) * 5 - 5))
            steps += 1
        } label: {
            Image(systemName: icon).font(.subheadline.weight(.bold)).frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.08), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).buttonRepeatBehavior(.enabled)
        .accessibilityLabel("\(d > 0 ? "Raise" : "Lower") \(c.label) by 5 euros")
    }

    private var note: String {
        if limit <= 0 { return "Your categories added up. Type a number to set one limit for the whole month instead." }
        let gap = limit - categories
        if abs(gap) < 0.5 { return "Your categories add up to exactly this." }
        return gap > 0 ? "Your categories use \(Money.format(categories, whole: true)) of it."
                       : "Your categories add up to \(Money.format(-gap, whole: true)) more than this."
    }
}
#endif
