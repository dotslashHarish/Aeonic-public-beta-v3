#if os(iOS)
import SwiftUI

/// A group's first letter on its own colour, the same one every time.
struct GroupBadge: View {
    let name: String
    var size: CGFloat = 40
    var round = false
    private static let colors: [UInt32] = [0x2563C9, 0x8B45D6, 0x1D8F4E, 0xC2407F, 0xB85F0E, 0x0F7F8C]
    var body: some View {
        let n = name.unicodeScalars.reduce(7) { ($0 &* 131 &+ Int($1.value)) & 0xFFFFFF } >> 3
        Text(name.prefix(1).uppercased()).font(.system(size: size * 0.44, weight: .bold, design: .rounded)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: Self.colors[n % Self.colors.count]), in: RoundedRectangle(cornerRadius: round ? size / 2 : size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

private extension View {
    func groupCard(_ pad: CGFloat = 16) -> some View {
        padding(pad).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }
}

private func amount(_ v: Double, _ font: Font = .system(.body, design: .rounded, weight: .semibold), sign: Bool = false) -> some View {
    Text((sign && v > 0 ? "+" : sign && v < 0 ? "−" : "") + Money.format(abs(v))).font(font).monospacedDigit()
        .foregroundStyle(v > 0 ? Theme.accent : v < 0 ? Theme.amber : Color.secondary).contentTransition(.numericText())
}

/// All your groups: what you get back, what you owe, and money that just arrived from a friend.
struct GroupsPage: View {
    @EnvironmentObject var model: AppModel
    @State private var groups: [GroupInfo]?
    @State private var adding = false
    @State private var joining = false
    @ObservedObject private var router = AppRouter.shared
    @State private var loose: [SplitBill] = []         // split before, but not in any group
    @State private var moving: Transaction?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let groups {
                    if groups.contains(where: { $0.link != nil }) { GroupSyncProblem() }
                    if groups.isEmpty {
                        ContentUnavailableView {
                            Label("No groups yet", systemImage: "person.2")
                        } description: { Text("Make one for your flat, a trip or a dinner. Then tap any payment in Transactions to split it there.") }
                        actions: {
                            Button("New group") { adding = true }.buttonStyle(.ink)
                            if GroupServer.current != nil { Button("Join with a link") { joining = true }.padding(.top, 4) }
                        }
                        .padding(.top, 60)
                    } else {
                        HStack(spacing: 12) {
                            tile("You get back", groups.reduce(0) { $0 + $1.getBack }, 1)
                            tile("You owe", groups.reduce(0) { $0 + $1.owe }, -1)
                        }
                        ForEach(groups.filter { !$0.matches.isEmpty }) { MatchCard(group: $0, named: true) }
                        VStack(spacing: 0) {
                            ForEach(groups) { g in
                                NavigationLink { GroupPage(id: g.id) } label: { row(g) }.buttonStyle(.press)
                                if g.id != groups.last?.id { Divider().padding(.leading, 68) }
                            }
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    }
                    if !loose.isEmpty { looseBills }
                    if !groups.isEmpty { latest(groups) }
                } else { ProgressView().frame(minHeight: 300) }
            }
            .padding(16)
        }
        .tabTitle("Groups")
        .screenBackground()
        .logoRefresh { await model.syncGroups(); await model.refresh() }
        .toolbar { ToolbarItem(placement: .primaryAction) {
            if GroupServer.current == nil { Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("New group") }
            else {
                Menu {
                    Button { adding = true } label: { Label("New group", systemImage: "person.2") }
                    Button { joining = true } label: { Label("Join with a link", systemImage: "link") }
                } label: { Image(systemName: "plus") }.accessibilityLabel("New group")
            }
        } }
        .sheet(isPresented: $adding) { GroupEditor { router.group = $0 } }
        .sheet(isPresented: $joining) { JoinSheet(link: "") { router.group = $0 } }
        .task { await model.syncGroups() }
        .sheet(item: $moving) { t in NavigationStack { SplitEditor(t: t) { moving = nil }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { moving = nil } } } } }
        .navigationDestination(item: $router.group) { GroupPage(id: $0).id($0) }
        .task(id: model.lastUpdated) {
            let g: [GroupInfo] = (try? await model.api.get("api/groups")) ?? groups ?? []
            let l: SplitList? = try? await model.api.get("api/splits")
            withAnimation(groups == nil ? nil : Motion.spring) { groups = g.sorted { $0.lastUsed > $1.lastUsed }; loose = (l?.splits ?? []).filter { $0.loose == true } }
        }
    }

    private func title(_ s: String) -> some View { Text(s).font(.headline).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6).padding(.top, 6) }

    /// Payments you split only by a number of people, before everything went into a group.
    private var looseBills: some View {
        VStack(spacing: 8) {
            title("Split, but not in a group")
            VStack(spacing: 0) {
                ForEach(loose) { s in
                    Button { Task { await move(s) } } label: {
                        line(s.merchant, nil, s.category, "Split by \(s.people), \(Dates.short(s.date))") { Text("Choose group").font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent) }
                    }
                    .buttonStyle(.press)
                    if s.id != loose.last?.id { Divider().padding(.leading, 66) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    /// The newest bills of all groups, so what you just split is right here.
    @ViewBuilder private func latest(_ groups: [GroupInfo]) -> some View {
        let all = groups.flatMap { g in g.expenses.map { (group: g, bill: $0) } }.sorted { ($0.bill.added ?? $0.bill.date) > ($1.bill.added ?? $1.bill.date) }.prefix(6)
        if !all.isEmpty {
            VStack(spacing: 8) {
                title("Added last")
                VStack(spacing: 0) {
                    ForEach(all, id: \.bill.id) { x in
                        NavigationLink { GroupPage(id: x.group.id) } label: {
                            line(x.bill.title, x.bill.rawName, x.bill.category, "\(x.group.name), \(x.group.name(x.bill.payer)) paid \(Money.format(x.bill.total))") {
                                if abs(x.bill.effect) < 0.005 { Text("Not you").font(.subheadline).foregroundStyle(.secondary) } else { amount(x.bill.effect, sign: true) }
                            }
                        }
                        .buttonStyle(.press)
                        if x.bill.id != all.last?.bill.id { Divider().padding(.leading, 66) }
                    }
                }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            }
        }
    }

    private func line<End: View>(_ store: String, _ raw: String?, _ category: String, _ sub: String, @ViewBuilder end: () -> End) -> some View {
        HStack(spacing: 12) {
            StoreMark(store: store, raw: raw, category: category, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(store).font(.body.weight(.medium)).lineLimit(1)
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            end().layoutPriority(1)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
    }

    private func move(_ s: SplitBill) async {
        let all: [Transaction] = (try? await model.api.get("api/transactions", query: ["month": "all"])) ?? []
        if let t = all.first(where: { $0.id == s.txId }) { moving = t } else { model.message = "That payment isn't in your transactions any more" }
    }

    private func tile(_ title: String, _ v: Double, _ sign: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            RollingMoney(value: v).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(v < 0.005 ? Color.primary : sign > 0 ? Theme.accent : Theme.amber).lineLimit(1).minimumScaleFactor(0.6)
        }
        .groupCard()
        .accessibilityElement(children: .combine)
    }

    private func row(_ g: GroupInfo) -> some View {
        let v = g.getBack - g.owe
        return HStack(spacing: 12) {
            GroupBadge(name: g.name)
            VStack(alignment: .leading, spacing: 2) {
                Text(g.name).font(.body.weight(.medium)).lineLimit(1)
                Text(g.onlyHere && GroupServer.current != nil ? "\(g.friends), not shared yet" : g.friends).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if abs(v) < 0.005 { Text(g.expenses.isEmpty ? "No bills yet" : "Even").font(.subheadline).foregroundStyle(.secondary) }
            else {
                VStack(alignment: .trailing, spacing: 2) {
                    amount(v)
                    Text(v > 0 ? "you get back" : "you owe").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14).contentShape(Rectangle())
    }
}

/// "Lena sent you €8.20": a bank payment that looks like someone settling up. One tap settles it.
struct MatchCard: View {
    @EnvironmentObject var model: AppModel
    let group: GroupInfo
    var named = false           // say which group, when they're all on one page
    var body: some View {
        ForEach(group.matches, id: \.txId) { m in
            let mine = m.to == group.me, who = group.name(mine ? m.from : m.to)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(mine ? "\(who) sent you \(Money.format(m.amount))" : "You sent \(who) \(Money.format(m.amount))").font(.headline)
                    Text("\(Dates.dayMonth(m.date)), in your bank. \(mine ? "\(who) owes you" : "You owe \(who)") \(Money.format(m.owed))\(named ? " in \(group.name)" : "").")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button { send(["action": "settle", "from": m.from, "to": m.to, "amount": m.amount, "date": m.date, "tx_id": m.txId], "Settled \(Money.format(m.amount)) with \(who)") } label: {
                        Text("Settle").fontWeight(.semibold).foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity).padding(.vertical, 11).background(Theme.accent, in: Capsule())
                    }
                    Button { send(["action": "not_for", "tx_id": m.txId], nil) } label: {
                        Text("Not for this").fontWeight(.medium).frame(maxWidth: .infinity).padding(.vertical, 11).background(Color.primary.opacity(0.1), in: Capsule())
                    }
                }
                .buttonStyle(.press)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }
    private func send(_ body: [String: Any], _ said: String?) {
        Task { await model.perform(said) { let _: OK = try await model.api.send("PATCH", "api/groups/\(group.id)", body: body) } }
    }
}

/// One group: who owes whom, and every bill and repayment.
struct GroupPage: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var group: GroupInfo?
    @State private var sheet: Sheet?

    enum Sheet: Identifiable {
        case edit, invite, pick, friend, cash, bill(GroupBill), mine(Transaction), settle(GroupOwes)
        var id: String {
            switch self { case .edit: "edit"; case .invite: "invite"; case .pick: "pick"; case .friend: "friend"; case .cash: "cash"
            case .bill(let b): b.id; case .mine(let t): t.id; case .settle(let d): d.from + d.to }
        }
    }
    private enum Item: Identifiable {
        case bill(GroupBill), paid(GroupPaid)
        var id: String { switch self { case .bill(let b): b.id; case .paid(let p): p.id } }
        var date: String { switch self { case .bill(let b): b.date; case .paid(let p): p.date } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let g = group {
                    if g.link != nil { GroupSyncProblem() }
                    MatchCard(group: g)
                    debts(g)
                    if GroupServer.current != nil && !(g.alone && g.debts.isEmpty && g.link == nil) { InviteRow(group: g) { sheet = .invite } }
                    history(g)
                } else { ProgressView().frame(maxWidth: .infinity, minHeight: 300) }
            }
            .padding(16)
        }
        .navigationTitle(group?.name ?? "").navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { sheet = .edit } label: { Image(systemName: "person.crop.circle.badge.plus") }.accessibilityLabel("People and name")
                if group?.alone != true {
                    Menu {
                        Button { sheet = .pick } label: { Label("One of my payments", systemImage: "creditcard") }
                        Button { sheet = .friend } label: { Label("A friend paid", systemImage: "person") }
                        Button { sheet = .cash } label: { Label("I paid in cash", systemImage: "banknote") }
                    } label: { Image(systemName: "plus") }.accessibilityLabel("Add a bill")
                }
            }
        }
        .sheet(item: $sheet) { s in
            if let g = group {
                switch s {
                case .edit: GroupEditor(group: g, onGone: { dismiss() }) { _ in }
                case .invite: InviteSheet(group: g)
                case .pick: PaymentPicker(group: g)
                case .friend: BillForm(group: g, friendPaid: true)
                case .cash: BillForm(group: g, friendPaid: false)
                case .bill(let b): BillForm(group: g, friendPaid: true, bill: b)
                case .mine(let t): NavigationStack { SplitEditor(t: t, startIn: g.id) { sheet = nil }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } } } }
                case .settle(let d): SettleSheet(group: g, debt: d)
                }
            }
        }
        .task(id: model.lastUpdated) {
            guard let all: [GroupInfo] = try? await model.api.get("api/groups") else { return }
            withAnimation(group == nil ? nil : Motion.spring) { group = all.first { $0.id == id } }
        }
        .logoRefresh { await model.syncGroups(); await model.refresh() }
        .task(id: group?.link) { if group?.link != nil { await GroupSync.shared.watch() } }      // what friends add appears while you're looking
    }

    @ViewBuilder private func debts(_ g: GroupInfo) -> some View {
        if g.alone && g.debts.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Only you are in \(g.name) so far").font(.headline)
                Text(GroupServer.current == nil ? "Add the people you share costs with, then split bills here." : "Send friends a link, or add their names yourself. Then you can split bills here.").font(.subheadline).foregroundStyle(.secondary)
                if GroupServer.current != nil && g.link == nil {
                    Button { sheet = .invite } label: {
                        Label("Invite friends", systemImage: "paperplane.fill").fontWeight(.semibold).foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity).padding(.vertical, 13).background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.press)
                }
                Button { sheet = .edit } label: {
                    Text("Add names").fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 11).background(Color.primary.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.press)
            }
            .groupCard()
        } else if g.debts.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Theme.accent)
                Text(g.expenses.isEmpty ? "No bills yet. Tap + to add one, or split a payment in Transactions." : "Everyone is even.").font(.subheadline)
            }
            .groupCard()
        } else {
            let mine = g.debts.filter { $0.to == g.me || $0.from == g.me }, list = mine + g.debts.filter { !mine.contains($0) }   // yours first
            VStack(spacing: 0) {
                ForEach(list, id: \.self) { d in
                    Button { sheet = .settle(d) } label: {
                        HStack(spacing: 12) {
                            GroupBadge(name: g.name(d.from == g.me ? d.to : d.from), size: 36, round: true)
                            Text(d.to == g.me ? "\(g.name(d.from)) owes you" : d.from == g.me ? "You owe \(g.name(d.to))" : "\(g.name(d.from)) owes \(g.name(d.to))").font(.body.weight(.medium)).multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            if d.to == g.me || d.from == g.me { amount(d.to == g.me ? d.amount : -d.amount) }
                            else { Text(Money.format(d.amount)).font(.system(.body, design: .rounded, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary) }
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.press).accessibilityHint("Settle up")
                    if d != list.last { Divider().padding(.leading, 62) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    @ViewBuilder private func history(_ g: GroupInfo) -> some View {
        let items = (g.expenses.map(Item.bill) + g.payments.map(Item.paid)).sorted { $0.date > $1.date }
        let months = Dictionary(grouping: items) { String($0.date.prefix(7)) }
        ForEach(months.keys.sorted(by: >), id: \.self) { m in
            Text(Dates.month(m)).font(.headline).foregroundStyle(.secondary).padding(.leading, 6).padding(.top, 6)
            VStack(spacing: 0) {
                ForEach(months[m] ?? []) { i in
                    switch i {
                    case .bill(let b): billRow(g, b)
                    case .paid(let p): paidRow(g, p)
                    }
                    if i.id != months[m]?.last?.id { Divider().padding(.leading, 66) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    private func billRow(_ g: GroupInfo, _ b: GroupBill) -> some View {
        Button { Task { await open(g, b) } } label: {
            HStack(spacing: 12) {
                StoreMark(store: b.title, raw: b.rawName, category: b.category, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(b.title).font(.body.weight(.medium)).lineLimit(1)
                    Text("\(g.name(b.payer)) paid \(Money.format(b.total)), \(Dates.short(b.date))\(b.payer == g.me && b.txId == nil && b.effect > 0.004 ? ". Cash? Tap here" : "")").font(.caption).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                if abs(b.effect) < 0.005 { Text("Not you").font(.subheadline).foregroundStyle(.secondary) } else { amount(b.effect, sign: true) }
            }
            .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .contextMenu {
            Button(role: .destructive) { send(["action": "remove_expense", "expense": b.id], "\(b.title) is no longer in \(g.name)") } label: { Label("Remove from group", systemImage: "trash") }
        }
    }

    private func paidRow(_ g: GroupInfo, _ p: GroupPaid) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.left.arrow.right").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                .frame(width: 40, height: 40).background(Theme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(g.name(p.from)) paid \(p.to == g.me ? "you" : g.name(p.to))").font(.body.weight(.medium)).lineLimit(3)
                Text("\(p.bank ? "Bank transfer" : p.cash ? "Cash" : "Settled"), \(Dates.short(p.date))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(Money.format(p.amount)).font(.system(.body, design: .rounded, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
            Menu { Button(role: .destructive) { send(["action": "undo", "payment": p.id], "Undone") } label: { Label("Undo", systemImage: "arrow.uturn.backward") } } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 30, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 11)
    }

    /// Your own payment opens where you split it; a friend's bill opens to be changed.
    private func open(_ g: GroupInfo, _ b: GroupBill) async {
        guard b.payer == g.me, b.txId != nil else { sheet = .bill(b); return }
        let all: [Transaction] = (try? await model.api.get("api/transactions", query: ["month": String(b.date.prefix(7))])) ?? []
        if let t = all.first(where: { $0.id == b.txId }) { sheet = .mine(t) } else { model.message = "That payment isn't in your transactions any more" }
    }

    private func send(_ body: [String: Any], _ said: String?) {
        Task { await model.perform(said) { let _: OK = try await model.api.send("PATCH", "api/groups/\(id)", body: body) } }
    }
}

/// Your recent payments that aren't split yet.
struct PaymentPicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: GroupInfo
    @State private var items: [Transaction]?
    @State private var search = ""

    var body: some View {
        let shown = (items ?? []).filter { search.isEmpty || $0.merchant.localizedCaseInsensitiveContains(search) }
        NavigationStack {
            AppList {
                ForEach(shown) { t in
                    NavigationLink { SplitEditor(t: t, startIn: group.id) { dismiss() } } label: {
                        HStack(spacing: 12) {
                            StoreMark(store: t.merchant, raw: t.rawName, category: t.category, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.merchant).font(.body.weight(.medium)).lineLimit(1)
                                Text(Dates.long(t.date)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text(Money.format(-t.amount)).font(.system(.body, design: .rounded, weight: .semibold)).monospacedDigit()
                        }
                    }
                }
            }
            .overlay { if items != nil && shown.isEmpty { ContentUnavailableView("No payments to split", systemImage: "creditcard") } }
            .spokenSearch(text: $search, prompt: "Search stores")
            .navigationTitle("Choose a payment").navigationBarTitleDisplayMode(.inline)
            .screenBackground()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task {
            let all: [Transaction] = (try? await model.api.get("api/transactions", query: ["month": "all"])) ?? []
            let spending = Set((model.state?.categories ?? []).filter { ["needs", "wants"].contains($0.group) }.map(\.id))
            items = Array(all.filter { $0.amount < 0 && $0.splitPeople == nil && $0.source != "friend" && spending.contains($0.category) }.prefix(150))
        }
    }
}

/// Something a friend paid for, or that you paid in cash.
struct BillForm: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: GroupInfo
    let friendPaid: Bool
    var bill: GroupBill?
    @State private var title = ""
    @State private var category = ""
    @State private var total = ""
    @State private var date = Date()
    @State private var payer = ""
    @State private var draft = ShareDraft()
    @State private var ready = false
    @State private var error: String?
    @State private var saving = false

    private var value: Double { Double(total.replacingOccurrences(of: ",", with: ".")) ?? 0 }
    /// You paid, but none of your payments belongs to it yet.
    private var waiting: Bool { bill.map { $0.payer == group.me && $0.txId == nil && $0.effect > 0.004 } ?? false }
    private var people: [GroupPerson] { group.members.filter { !$0.gone || draft.on.contains($0.id) } }
    private var valid: Bool { !title.isEmpty && !category.isEmpty && value > 0 && abs(draft.missing(value, people)) < 0.005 && !draft.parts(value, people).isEmpty }

    var body: some View {
        NavigationStack {
            AppForm {
                Section {
                    NavigationLink { StorePicker { name, cat in title = name; if let cat { category = cat } } } label: { LabeledContent("What for", value: title.isEmpty ? "Choose or type" : title) }
                    AmountRow(title: "Amount", text: $total)
                    if friendPaid {
                        Picker("Who paid", selection: $payer) { ForEach(group.members.filter { ($0.id != group.me || bill?.payer == group.me) && (!$0.gone || $0.id == payer) }) { Text($0.name).tag($0.id) } }
                    }
                    Picker("Category", selection: $category) {
                        if category.isEmpty { Text("Choose…").tag("") }
                        ForEach((model.state?.choices ?? []).filter { ["needs", "wants"].contains($0.group) }) { Text($0.label).tag($0.id) }
                    }
                    DatePicker("Date", selection: $date, in: ...Date(), displayedComponents: .date)
                }
                ShareRows(people: people, total: value, draft: $draft)
                Section {} footer: {
                    if let error { Text(error).foregroundStyle(Theme.bad) }
                    else { Text(payer == group.me && bill != nil ? "When this payment shows up in your bank, Aeonic connects the two. Paid in cash? Tap below, and it leaves your wallet." : friendPaid ? "Your part counts as your spending." : "The full amount leaves your wallet. Only your part counts as your spending.") }
                }
                if let bill, waiting {
                    Section { Button { send(["action": "paid_cash", "expense": bill.id], "\(Money.format(bill.total)) taken from your wallet") } label: { Label("I paid this in cash", systemImage: "banknote") } }
                }
                if let bill {
                    Section { Button("Remove from group", role: .destructive) { send(["action": "remove_expense", "expense": bill.id], "\(bill.title) removed") } }
                }
            }
            .keyboardDone()
            .navigationTitle(bill?.title ?? (friendPaid ? "A friend paid" : "I paid in cash")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(bill == nil ? "Add" : "Save") { save() }.disabled(!valid || saving) }
            }
        }
        .onAppear {
            guard !ready else { return }
            ready = true
            payer = bill?.payer ?? (friendPaid ? group.members.first { $0.id != group.me && !$0.gone }?.id ?? "" : group.me)
            draft = bill.map { ShareDraft(group.members, bill: $0) } ?? ShareDraft(group.members.filter { !$0.gone })
            if let b = bill { title = b.title; category = b.category; total = String(format: "%.2f", b.total); date = Dates.date(b.date) ?? Date() }
        }
    }

    private func save() {
        var body: [String: Any] = ["action": "expense", "title": title, "category": category, "total": value, "payer": payer, "date": AppModel.dayString(date)]
        if let bill { body["expense"] = bill.id }
        send(body.merging(draft.body(value, people)) { a, _ in a }, bill == nil ? "Added to \(group.name)" : "Saved")
    }

    private func send(_ body: [String: Any], _ said: String) {
        saving = true
        Task {
            defer { saving = false }
            do {
                let _: OK = try await model.api.send("PATCH", "api/groups/\(group.id)", body: body)
                model.message = said
                await model.refresh()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// Someone paid someone back.
struct SettleSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: GroupInfo
    let debt: GroupOwes
    @State private var paid = ""
    @State private var cash = false
    @State private var error: String?

    private var value: Double { Double(paid.replacingOccurrences(of: ",", with: ".")) ?? 0 }
    private var mine: Bool { debt.to == group.me || debt.from == group.me }
    /// Opens PayPal with the friend and the amount filled in. You send it there yourself.
    private var paypal: URL? {
        guard debt.from == group.me, value > 0, !cash, let n = GroupMember.paypalName(group.members.first(where: { $0.id == debt.to })?.paypal) else { return nil }
        return URL(string: "https://paypal.me/\(n)/\(String(format: "%.2f", value))EUR")
    }

    var body: some View {
        NavigationStack {
            AppForm {
                Section {
                    LabeledContent(debt.to == group.me ? "\(group.name(debt.from)) owes you" : debt.from == group.me ? "You owe \(group.name(debt.to))" : "\(group.name(debt.from)) owes \(group.name(debt.to))", value: Money.format(debt.amount))
                    AmountRow(title: "Paid", text: $paid)
                    if mine { Toggle("In cash", isOn: $cash) }
                    if let paypal { Link(destination: paypal) { Label("Pay with PayPal", systemImage: "arrow.up.right.square").fontWeight(.semibold) } }
                } footer: {
                    if let error { Text(error).foregroundStyle(Theme.bad) }
                    else if cash { Text(debt.to == group.me ? "Goes into your wallet." : "Comes out of your wallet.") }
                    else if paypal != nil { Text("PayPal opens with \(group.name(debt.to)) and the amount filled in. Come back and tap Settle once you've sent it.") }
                    else if mine { Text("For a bank transfer you can also wait: when it shows up in your bank with \(group.name(debt.to == group.me ? debt.from : debt.to))'s name, Aeonic asks if it settles this.") }
                }
            }
            .keyboardDone()
            .navigationTitle("Settle up").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Settle") {
                        Task {
                            do {
                                let _: OK = try await model.api.send("PATCH", "api/groups/\(group.id)", body: ["action": "settle", "from": debt.from, "to": debt.to, "amount": value, "cash": cash])
                                model.message = "Settled \(Money.format(value))"
                                await model.refresh()
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(value <= 0)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { if paid.isEmpty { paid = String(format: "%.2f", debt.amount) } }
    }
}

/// Make a group, or change its name and people.
struct GroupEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var group: GroupInfo?
    var onGone: () -> Void = {}
    var onDone: (String) -> Void
    @State private var name = ""
    @State private var mine = ""
    @State private var paypal = ""
    @State private var people: [Row] = []
    @State private var error: String?
    @State private var saving = false
    @State private var asking = false
    @FocusState private var focus: String?

    struct Row: Identifiable, Equatable { var id = UUID().uuidString; var name = ""; var known = false }
    private struct Made: Codable { let id: String }
    private var typed: [Row] { people.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty } }

    var body: some View {
        NavigationStack {
            AppForm {
                Section { TextField("Name, like Flat or Berlin trip", text: $name).focused($focus, equals: "name").submitLabel(.next).onSubmit { focus = people.first?.id }.dictates($name) }
                Section {
                    ForEach($people) { $p in
                        HStack(spacing: 12) {
                            TextField("Friend's name", text: $p.name).focused($focus, equals: p.id).textContentType(.name).submitLabel(.next).onSubmit { add() }.dictates($p.name)
                            if people.count > 1 {
                                Button { withAnimation(Motion.spring) { people.removeAll { $0.id == p.id } } } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                                    .buttonStyle(.plain).accessibilityLabel("Remove \(p.name)")
                            }
                        }
                    }
                    Button { add() } label: { Label("Add another", systemImage: "plus") }
                } header: { Text("Friends") } footer: {
                    if let error { Text(error).foregroundStyle(Theme.bad) }
                    else { Text((group == nil && GroupServer.current != nil ? "You're in it already. You can leave this empty and send friends a link afterwards. " : "You're in it already. ") + "Use the name on their bank account, so Aeonic can tell when they pay you back.") }
                }
                if group?.link != nil {
                    Section("Your name") { TextField("Your name", text: $mine).textContentType(.givenName).dictates($mine) }
                    Section { TextField("paypal.me/yourname", text: $paypal).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL) } header: { Text("Your PayPal") } footer: { Text("Optional. Friends in this group can then pay you back with one tap.") }
                }
                if group != nil { Section { Button("Delete group", role: .destructive) { asking = true } } }
            }
            .navigationTitle(group == nil ? "New group" : "Edit group").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(group == nil ? "Create" : "Save") { Task { await save() } }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || saving) }
            }
            .confirmationDialog("Delete \(group?.name ?? "")?", isPresented: $asking, titleVisibility: .visible) {
                Button("Delete group", role: .destructive) { Task { await delete() } }
            } message: { Text(group?.link == nil ? "Its bills and who owes whom are gone. Your own spending stays the same." : "It's gone from your iPhone. Your friends keep it, and your own spending stays the same.") }
        }
        .onAppear {
            guard people.isEmpty else { return }
            if let g = group { name = g.name; mine = g.myName; paypal = g.members.first { $0.id == g.me }?.paypal ?? ""; people = g.members.filter { $0.id != g.me && !$0.gone }.map { Row(id: $0.id, name: $0.name, known: true) } }
            else { people = [Row()]; focus = "name" }
        }
    }

    private func add() {
        if let empty = people.first(where: { $0.name.isEmpty }) { focus = empty.id; return }
        let r = Row(); withAnimation(Motion.spring) { people.append(r) }
        DispatchQueue.main.async { focus = r.id }
    }

    private func save() async {
        saving = true; defer { saving = false }
        do {
            var id = ""
            if let g = group {
                id = g.id
                func patch(_ b: [String: Any]) async throws { let _: OK = try await model.api.send("PATCH", "api/groups/\(g.id)", body: b) }
                for m in g.members where m.id != g.me && !m.gone {
                    if let r = typed.first(where: { $0.id == m.id }) { if r.name != m.name { try await patch(["member": m.id, "rename": r.name]) } }
                    else {
                        do { try await patch(["remove": m.id]) }
                        catch { withAnimation(Motion.spring) { people.append(Row(id: m.id, name: m.name, known: true)) }; throw error }     // still owes: they stay
                    }
                }
                for r in typed where !r.known { try await patch(["add": r.name]) }
                if name != g.name { try await patch(["name": name]) }
                if g.link != nil && mine != g.myName { try await patch(["member": g.me, "rename": mine]) }
                if g.link != nil && paypal != (g.members.first { $0.id == g.me }?.paypal ?? "") { try await patch(["paypal": paypal]) }
            } else {
                let made: Made = try await model.api.send("POST", "api/groups", body: ["name": name, "people": typed.map(\.name)])
                id = made.id
            }
            await model.refresh()
            dismiss()
            onDone(id)
        } catch { self.error = error.localizedDescription; await model.refresh() }
    }

    private func delete() async {
        guard let g = group else { return }
        await model.perform("\(g.name) deleted") { let _: OK = try await model.api.send("DELETE", "api/groups/\(g.id)") }
        dismiss(); onGone()
    }
}
#endif
