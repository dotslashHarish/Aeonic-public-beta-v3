#if os(iOS)
import SwiftUI

private func euros(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")) }
private func plain(_ v: Double) -> String { String(format: "%.2f", v) }

/// How a bill is shared: evenly between the people you tick, by typing each part, or by shares (two for a couple).
struct ShareDraft: Equatable {
    enum Mode: String, CaseIterable, Identifiable { case evenly = "Evenly", amounts = "Amounts", shares = "Shares"; var id: String { rawValue } }
    var mode = Mode.evenly
    var on: Set<String> = []
    var amounts: [String: String] = [:]
    var weights: [String: Int] = [:]

    init(_ people: [GroupPerson] = []) {
        on = Set(people.map(\.id)); weights = Dictionary(people.map { ($0.id, 1) }, uniquingKeysWith: { a, _ in a })
    }
    /// The way an existing bill was split, to change it.
    init(_ people: [GroupPerson], bill: GroupBill) {
        on = Set(bill.shares.keys); amounts = bill.shares.mapValues(plain)
        weights = Dictionary(people.map { p in (p.id, bill.weights.map { $0[p.id] ?? 0 } ?? (bill.shares[p.id] == nil ? 0 : 1)) }, uniquingKeysWith: { a, _ in a })
        mode = bill.weights.map { Set($0.values).count > 1 ? .shares : .evenly } ?? .amounts
    }

    func parts(_ total: Double, _ people: [GroupPerson]) -> [String: Double] {
        switch mode {
        case .evenly: SplitGroup.divide(total, people.filter { on.contains($0.id) }.map { ($0.id, 1) })
        case .shares: SplitGroup.divide(total, people.map { ($0.id, weights[$0.id] ?? 0) })
        case .amounts: people.reduce(into: [:]) { if let v = euros(amounts[$1.id] ?? ""), v > 0 { $0[$1.id] = v } }
        }
    }
    /// Money not given to anyone yet; below zero when it's too much.
    func missing(_ total: Double, _ people: [GroupPerson]) -> Double {
        ((total - parts(total, people).values.reduce(0, +)) * 100).rounded() / 100
    }
    /// What the engine needs to know.
    func body(_ total: Double, _ people: [GroupPerson]) -> [String: Any] {
        switch mode {
        case .evenly: ["weights": Dictionary(uniqueKeysWithValues: people.filter { on.contains($0.id) }.map { ($0.id, 1) })]
        case .shares: ["weights": weights.filter { $0.value > 0 }]
        case .amounts: ["amounts": parts(total, people)]
        }
    }
}

/// Everyone in the group with their part of the bill.
struct ShareRows: View {
    let people: [GroupPerson]
    let total: Double
    @Binding var draft: ShareDraft

    var body: some View {
        let parts = draft.parts(total, people), missing = draft.missing(total, people)
        Section {
            Picker("How to split", selection: $draft.mode.animation(Motion.spring)) { ForEach(ShareDraft.Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            ForEach(people) { p in
                switch draft.mode {
                case .evenly:
                    let on = draft.on.contains(p.id)
                    Button { withAnimation(Motion.quick) { if on { draft.on.remove(p.id) } else { draft.on.insert(p.id) } } } label: {
                        HStack(spacing: 12) {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Theme.accent : Color.secondary).contentTransition(.symbolEffect(.replace))
                            Text(p.name).foregroundStyle(Color.primary)
                            Spacer()
                            Text(Money.format(parts[p.id] ?? 0)).monospacedDigit().foregroundStyle(on ? Color.primary : Color.secondary).contentTransition(.numericText())
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                case .amounts:
                    AmountRow(title: p.name, text: Binding { draft.amounts[p.id] ?? "" } set: { draft.amounts[p.id] = $0 })
                case .shares:
                    Stepper(value: Binding { draft.weights[p.id] ?? 0 } set: { draft.weights[p.id] = $0 }, in: 0...20) {
                        HStack {
                            Text(p.name)
                            Spacer()
                            Text("\(draft.weights[p.id] ?? 0) ×").foregroundStyle(.secondary)
                            Text(Money.format(parts[p.id] ?? 0)).monospacedDigit()
                        }
                    }
                }
            }
        } footer: {
            if draft.mode == .amounts && abs(missing) > 0.004 {
                Text(missing > 0 ? "\(Money.format(missing)) still to share." : "\(Money.format(-missing)) too much.").foregroundStyle(Theme.amber)
            } else if draft.mode == .evenly { Text("Tap someone to leave them out.") }
        }
        .onChange(of: draft.mode) { old, new in
            // Start typing from the amounts you were just looking at.
            if new == .amounts { var d = draft; d.mode = old; draft.amounts = d.parts(total, people).mapValues(plain) }
        }
    }
}

/// Split one of your payments in one of your groups. Only your part then counts as your spending.
struct SplitEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let t: Transaction
    var startIn: String? = nil                  // opened from this group
    var onSaved: () -> Void
    @State private var groups: [GroupInfo] = []
    @State private var chosen = ""              // a group's id
    @State private var draft = ShareDraft()
    @State private var started = false
    @State private var made: SplitBill?         // the split you made before, when you're changing it
    @State private var saving = false
    @State private var error: String?
    @State private var newGroup = false
    @State private var inviting: GroupInfo?     // just split, but friends can't see this group yet
    @State private var adding: GroupInfo?       // a group with only you in it gets people first

    private var total: Double { -(t.fullAmount ?? t.amount) }
    private var group: GroupInfo? { groups.first { $0.id == chosen } }
    private var members: [GroupPerson] { group.map { g in g.members.filter { !$0.gone || draft.on.contains($0.id) } } ?? [] }
    private var mine: Double { group.map { draft.parts(total, members)[$0.me] ?? 0 } ?? total }
    private var back: Double { max(0, draft.parts(total, members).values.reduce(0, +) - mine) }
    private var valid: Bool {
        group != nil && abs(draft.missing(total, members)) < 0.005 && back > 0.004
    }

    var body: some View {
        AppForm {
            Section {
                HStack(spacing: 12) {
                    StoreMark(store: t.merchant, raw: t.rawName, category: t.category, size: 40)
                    Text(t.merchant).font(.headline).lineLimit(1)
                    Spacer()
                    Text(Money.format(total)).font(.system(.title3, design: .rounded, weight: .bold)).monospacedDigit()
                }
            }
            if started {
                Section {
                    ForEach(groups) { g in row(g.id, g.name, g.friends) { GroupBadge(name: g.name, size: 34) } }
                    Button { newGroup = true } label: { Label { Text("New group").foregroundStyle(Theme.accent) } icon: { Image(systemName: "plus").foregroundStyle(Theme.accent) } }
                } header: { Text("Split with") } footer: {
                    if groups.isEmpty { Text("Make a group for the people you share this with, like Flat or Berlin trip. Everything you split there shows up in Groups.") }
                    else if let made, made.group == nil { Text("Split by \(made.people) people so far, without a group. Choose one and save.") }
                    else if group == nil { Text("Choose the group it belongs to.") }
                }
                if let g = group, g.alone {
                    Section { Button { adding = g } label: { Label("Add people to \(g.name)", systemImage: "person.badge.plus").foregroundStyle(Theme.accent) } } footer: { Text("Only you are in \(g.name) so far. Add who shares this with you.") }
                } else if group != nil { ShareRows(people: members, total: total, draft: $draft) }
                if group != nil || made != nil { Section {
                    LabeledContent("Counts as your spending") { Text(Money.format(mine)).foregroundStyle(Color.primary).monospacedDigit().contentTransition(.numericText()) }
                    if group != nil { LabeledContent("You get back") { Text(Money.format(back)).foregroundStyle(Theme.accent).monospacedDigit().contentTransition(.numericText()) } }
                } footer: { if let error { Text(error).foregroundStyle(Theme.bad) } } }
                if let made {
                    Section {
                        Button("Remove split", role: .destructive) { Task { await remove(made) } }.disabled(saving)
                    } footer: { Text("The full \(Money.format(total)) counts as your spending again.") }
                }
            }
        }
        .navigationTitle("Split").navigationBarTitleDisplayMode(.inline)
        .keyboardDone()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(t.splitPeople == nil ? "Split" : "Save") { Task { await save() } }.disabled(!valid || saving || !started)
            }
        }
        .sensoryFeedback(.selection, trigger: chosen)
        .sheet(isPresented: $newGroup) { GroupEditor { id in Task { await load(); pick(id) } } }
        .sheet(item: $inviting, onDismiss: onSaved) { InviteSheet(group: $0, split: t.merchant) }
        .sheet(item: $adding) { g in GroupEditor(group: g) { id in Task { await load(); pick(id) } } }
        .task { if !started { await start() } }
    }

    private func row<Mark: View>(_ id: String, _ name: String, _ detail: String, @ViewBuilder mark: () -> Mark) -> some View {
        Button { withAnimation(Motion.spring) { pick(id) } } label: {
            HStack(spacing: 12) {
                mark()
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.body.weight(.medium)).foregroundStyle(Color.primary).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if chosen == id { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.accent) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(chosen == id ? .isSelected : [])
    }

    private func pick(_ id: String) {
        chosen = id
        guard let g = group else { return }
        let bill = g.expenses.first { $0.txId == t.id }
        draft = bill.map { ShareDraft(g.members, bill: $0) } ?? ShareDraft(g.members.filter { !$0.gone })
    }

    private func load() async { if let g: [GroupInfo] = try? await model.api.get("api/groups") { groups = g.sorted { $0.lastUsed > $1.lastUsed } } }

    private func start() async {
        await load()
        if t.splitPeople != nil, let l: SplitList = try? await model.api.get("api/splits") { made = l.splits.first { $0.txId == t.id } }
        // Only the group it's in already, or the one you came from. Otherwise the choice is yours.
        if let id = [made?.group, startIn].compactMap({ $0 }).first(where: { id in groups.contains { $0.id == id } }) { pick(id) }
        DispatchQueue.main.async { started = true }
    }

    private func save() async {
        saving = true; defer { saving = false }
        do {
            guard let g = group else { return }
            let _: OK = try await model.api.send("PATCH", "api/groups/\(g.id)", body: ["action": "split", "tx_id": t.id].merging(draft.body(total, members)) { a, _ in a })
            // A split friends never hear about looks finished but isn't: the link comes right after, once per group.
            let asked = UserDefaults.standard.stringArray(forKey: "groupsAsked") ?? [], hidden = GroupServer.current != nil && g.onlyHere
            let ask = hidden && !asked.contains(g.id)
            if !ask { model.message = hidden ? "\(t.merchant) is in \(g.name), only on this iPhone. Send friends the link in Groups" : "\(t.merchant) is in \(g.name). Your part is \(Money.format(mine))" }
            await model.refresh()
            if ask { UserDefaults.standard.set(asked + [g.id], forKey: "groupsAsked"); inviting = g } else { onSaved() }
        } catch { self.error = error.localizedDescription }
    }

    private func remove(_ s: SplitBill) async {
        saving = true; defer { saving = false }
        do {
            let _: OK = try await model.api.send("DELETE", "api/splits/\(s.id)")
            model.message = "Split removed"
            await model.refresh()
            onSaved()
        } catch { self.error = error.localizedDescription }
    }
}
#endif
