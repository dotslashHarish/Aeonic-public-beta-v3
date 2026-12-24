#if os(iOS)
import SwiftUI

private extension Every {
    var label: String { switch self { case .week: "Every week"; case .twoWeeks: "Every 2 weeks"; case .month: "Every month"; case .quarter: "Every 3 months"; case .halfYear: "Every 6 months"; case .year: "Every year" } }
}

private enum When {
    /// "Mon 4 Jan", with the year when it isn't this one or the next few months.
    static func day(_ s: String) -> String {
        guard let d = Dates.date(s) else { return s }
        let far = Day.between(Day.today, s) > 300
        return d.formatted((far ? Date.FormatStyle.dateTime.day().month(.abbreviated).year() : .dateTime.weekday(.abbreviated).day().month(.abbreviated)).locale(Locale(identifier: "en_GB")))
    }
    static func inDays(_ s: String) -> String {
        let n = Day.between(Day.today, s)
        return n == 0 ? "today" : n == 1 ? "tomorrow" : n < 60 ? "in \(n) days" : "in \(Int((Double(n) / 30.4).rounded())) months"
    }
}

/// Subscriptions, rent and everything else you pay again and again, with the day each one is expected next.
struct RegularView: View {
    @EnvironmentObject var model: AppModel
    @State private var data: RegularList?
    @State private var show = Show.all
    @State private var editing: RegularPayment?
    @State private var adding = false
    @Environment(\.dynamicTypeSize) private var type

    enum Show: String, CaseIterable, Identifiable { case all = "All", subs = "Subscriptions", bills = "Bills"; var id: String { rawValue } }

    private var shown: [RegularPayment] { (data?.payments ?? []).filter { show == .all || ($0.category == "subs") == (show == .subs) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let data {
                    if data.payments.isEmpty {
                        ContentUnavailableView {
                            Label("Nothing regular yet", systemImage: "calendar")
                        } description: { Text("Once you've paid something twice in the same rhythm, it shows up here with its next date. You can also add one yourself.") }
                        actions: { Button("Add a payment") { adding = true }.buttonStyle(.ink) }
                        .padding(.top, 60)
                    } else {
                        Picker("Show", selection: $show.animation(Motion.spring)) { ForEach(Show.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                        let live = shown.filter { $0.state != "ended" }
                        total(live)
                        ForEach(months(live), id: \.title) { m in section(m.title, m.items) }
                        let ended = shown.filter { $0.state == "ended" }
                        if !ended.isEmpty { section("Not paid lately", ended) }
                        if live.isEmpty && ended.isEmpty { Text("Nothing here.").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 30) }
                    }
                    if data.removed > 0 {
                        Button("Put back the \(data.removed == 1 ? "one" : "\(data.removed)") you removed") {
                            Task { await model.perform("They're back") { let _: OK = try await model.api.send("POST", "api/regular", body: ["action": "restore"]) } }
                        }
                        .font(.subheadline).frame(maxWidth: .infinity).padding(.top, 4)
                    }
                } else { ProgressView().frame(maxWidth: .infinity, minHeight: 300) }
            }
            .padding(16)
        }
        .navigationTitle("Regular payments").navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Add a payment") } }
        .sheet(isPresented: $adding) { RegularEditor() }
        .sheet(item: $editing) { RegularEditor(payment: $0) }
        .sensoryFeedback(.selection, trigger: show)
        .task(id: model.lastUpdated) {
            guard let d: RegularList = try? await model.api.get("api/regular") else { return }
            withAnimation(data == nil ? nil : Motion.spring) { data = d }
        }
    }

    private func total(_ live: [RegularPayment]) -> some View {
        let end = Day.add(Day.today, days: 30), due = live.reduce(0) { $0 + Double($1.times(until: end)) * $1.amount }, month = live.reduce(0) { $0 + $1.monthly }
        return VStack(alignment: .leading, spacing: 2) {
            Text("In the next 30 days").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            RollingMoney(value: due).font(.system(size: 34, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
            Text("Usually about \(Money.format(month, whole: true)) a month").font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func months(_ live: [RegularPayment]) -> [(title: String, items: [RegularPayment])] {
        let now = live.filter { $0.state != "due" }, rest = Dictionary(grouping: live.filter { $0.state == "due" }) { String($0.next.prefix(7)) }
        return (now.isEmpty ? [] : [("Expected now", now)]) + rest.keys.sorted().map { (Dates.month($0), rest[$0] ?? []) }
    }

    private func section(_ title: String, _ items: [RegularPayment]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(.secondary).padding(.leading, 6).padding(.top, 6)
            VStack(spacing: 0) {
                ForEach(items) { p in
                    Button { editing = p } label: { row(p) }.buttonStyle(.press)
                        .contextMenu { Button(role: .destructive) { remove(p) } label: { Label("Remove from this list", systemImage: "trash") } }
                    if p.id != items.last?.id { Divider().padding(.leading, 66) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    private func row(_ p: RegularPayment) -> some View {
        HStack(spacing: 12) {
            StoreMark(store: p.name, raw: p.raw, category: p.category, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.body.weight(.medium)).lineLimit(type.isAccessibilitySize ? 2 : 1)
                Text("\(p.varies ? "About " : "")\(Money.format(p.amount)) \((Every(rawValue: p.every)?.label ?? "").lowercased())").font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(type.isAccessibilitySize ? 3 : 1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                switch p.state {
                case "on_its_way": Text("On its way").font(.body.weight(.semibold)).foregroundStyle(Theme.accent); Text("not booked yet").font(.caption).foregroundStyle(.secondary)
                case "late": Text(When.day(p.next)).font(.body.weight(.semibold)).foregroundStyle(Theme.amber); Text("not seen yet").font(.caption).foregroundStyle(.secondary)
                case "ended": Text(p.last.map(When.day) ?? "").font(.body.weight(.medium)).foregroundStyle(.secondary); Text("last paid").font(.caption).foregroundStyle(.secondary)
                default: Text(When.day(p.next)).font(.body.weight(.semibold)); Text(When.inDays(p.next)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).layoutPriority(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func remove(_ p: RegularPayment) {
        Task { await model.perform("\(p.name) is off the list") { let _: OK = try await model.api.send("POST", "api/regular", body: ["action": "remove", "id": p.id]) } }
    }
}

/// Change a regular payment, or add one.
struct RegularEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var payment: RegularPayment?
    @State private var name = ""
    @State private var category = "other"
    @State private var amount = ""
    @State private var every = Every.month
    @State private var next = Date()
    @State private var ready = false
    @State private var saving = false
    @State private var error: String?

    private var value: Double { Double(amount.replacingOccurrences(of: ",", with: ".")) ?? 0 }
    private var editable: Bool { payment?.own ?? true }

    var body: some View {
        NavigationStack {
            AppForm {
                Section {
                    if editable {
                        NavigationLink { StorePicker { n, c in name = n; if let c { category = c } } } label: { LabeledContent("What for", value: name.isEmpty ? "Choose or type" : name) }
                        Picker("Category", selection: $category) { ForEach((model.state?.choices ?? []).filter { ["needs", "wants", "save"].contains($0.group) && $0.id != "pending" }) { Text($0.label).tag($0.id) } }
                    } else {
                        HStack(spacing: 12) { StoreMark(store: name, category: category, size: 40); Text(name).font(.headline) }
                    }
                    AmountRow(title: "Amount", text: $amount)
                    Picker("How often", selection: $every) { ForEach(Every.allCases, id: \.self) { Text($0.label).tag($0) } }
                    DatePicker("Next date", selection: $next, in: (Dates.date(Day.add(Day.today, days: -every.grace)) ?? Date())..., displayedComponents: .date)
                } footer: {
                    if let error { Text(error).foregroundStyle(Theme.bad) }
                    else if payment?.guessed == true { Text("You've paid this once so far, so how often is a guess. Change it if it's wrong.") }
                    else if payment == nil { Text("For something Aeonic hasn't seen in your payments yet.") }
                    else if !editable { Text("Worked out from your payments. Your bank can book it a day or two later.") }
                }
                if let p = payment {
                    if !p.history.isEmpty {
                        Section("Paid so far") {
                            ForEach(Array(p.history.enumerated()), id: \.offset) { _, h in
                                LabeledContent(Dates.long(h.date)) { Text(Money.format(h.amount)).monospacedDigit() }
                            }
                        }
                    }
                    Section { Button("Remove from this list", role: .destructive) { send(["action": "remove", "id": p.id], "\(p.name) is off the list") } } footer: { Text("Your payments stay as they are.") }
                }
            }
            .keyboardDone()
            .navigationTitle(payment == nil ? "New regular payment" : "Regular payment").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(payment == nil ? "Add" : "Save") {
                        var b: [String: Any] = ["amount": value, "every": every.rawValue, "next": AppModel.dayString(next)]
                        if let p = payment { b["id"] = p.id }
                        if editable { b["name"] = name; b["category"] = category }
                        send(b, payment == nil ? "\(name) added" : "Saved")
                    }
                    .disabled(name.isEmpty || value <= 0 || saving)
                }
            }
        }
        .onAppear {
            guard !ready else { return }
            ready = true
            guard let p = payment else { return }
            name = p.name; category = p.category; amount = String(format: "%.2f", p.amount); every = Every(rawValue: p.every) ?? .month
            next = Dates.date(p.state == "ended" ? Day.today : p.next) ?? Date()
        }
    }

    private func send(_ body: [String: Any], _ said: String) {
        saving = true
        Task {
            defer { saving = false }
            do {
                let _: OK = try await model.api.send("POST", "api/regular", body: body)
                model.message = said
                await model.refresh()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
