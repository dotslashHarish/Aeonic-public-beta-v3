#if os(iOS)
import SwiftUI

// Ask Aeonic: type a question about your money. Normally Apple's model on this iPhone works out what you mean and
// Aeonic answers with your real numbers (Local/Ask.swift), so nothing is sent anywhere. If you connected an online AI in
// its settings (the gear in here), it answers instead (Local/CloudAI.swift). What you ask isn't kept.

extension View {
    /// The sparkle in the top bar that opens Ask Aeonic, on Overview and Budget.
    func askAeonic() -> some View { modifier(AskButton()) }
}

private struct AskButton: ViewModifier {
    @State private var asking = false
    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { asking = true } label: { Image(systemName: "sparkles").foregroundStyle(Theme.accent) }
                        .accessibilityLabel("Ask Aeonic")
                }
            }
            .sheet(isPresented: $asking) { AskView() }
    }
}

struct AskView: View {
    struct Turn: Identifiable { let id = UUID(); let question: String; var answer: AskAnswer?; var problem: String? }

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var turns: [Turn] = []
    @State private var text = ""
    @State private var last: (question: String, plan: AskPlan)?
    @State private var status = AskAI.status
    @State private var who = AIProvider.current
    @State private var applied: Set<UUID> = []
    @State private var settings = false
    @FocusState private var typing: Bool

    static let ideas = ["How much did I spend on food this month?", "Am I spending more than last month?", "Where do I shop the most?",
                        "Can I afford shoes for 80 euros?", "How can I save 200 euros a month?"]
    private var connected: [AIProvider] { AIProvider.allCases.filter { $0.isOnline ? $0.key != nil : AskAI.status != .unsupported } }
    private var busy: Bool { turns.last.map { $0.answer == nil && $0.problem == nil } ?? false }

    var body: some View {
        NavigationStack {
            Group {
                if status == .ready || who.isOnline { chat } else { notReady }
            }
            .navigationTitle("Ask Aeonic").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if connected.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Picker("Who answers", selection: $who) { ForEach(connected) { Text($0.name).tag($0) } }
                        } label: { Text(who.isOnline ? who.name : "Apple").fontWeight(.medium) }
                        .onChange(of: who) { _, p in UserDefaults.standard.set(p.rawValue, forKey: AIProvider.choiceKey) }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Ask Aeonic settings")
                }
            }
            .navigationDestination(isPresented: $settings) { AskSettingsView() }
            .onChange(of: settings) { _, open in if !open { who = AIProvider.current; status = AskAI.status } }      // you may have chosen another
            .screenBackground(room: 0)      // the question field sits at the bottom
        }
        .onChange(of: scenePhase) { _, p in if p == .active { status = AskAI.status } }     // you may just have turned it on
    }

    private var chat: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if turns.isEmpty { welcome } else { ForEach(turns) { bubble($0).id($0.id) } }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: turns.count) { _, _ in scroll(proxy) }
            .onChange(of: busy) { _, _ in scroll(proxy) }
            .safeAreaInset(edge: .bottom) { input }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: turns.count)
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = turns.last?.id else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(120))      // once the new answer has its full height
            withAnimation(Motion.spring) { proxy.scrollTo(id, anchor: .top) }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("What do you want to know?").font(.title2.weight(.bold))
                Text(who.isOnline ? "\(who.name) answers. Your question and a summary of your money go to \(who.company)."
                                  : "Ask about what you spent, your budget, income or balance. Questions are understood on your iPhone, and nothing leaves it.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                ForEach(Self.ideas, id: \.self) { q in
                    Button { ask(q) } label: {
                        HStack {
                            Text(q).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(14).contentShape(Rectangle())
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.press)
                }
            }
        }
    }

    private func bubble(_ t: Turn) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t.question).font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
            if let a = t.answer {
                VStack(alignment: .leading, spacing: 14) {
                    Text(Self.styled(a.text, written: a.by != nil)).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if !a.rows.isEmpty {
                        Divider()
                        ForEach(a.rows) { r in
                            HStack(spacing: 12) {
                                if let s = r.store { StoreMark(store: s, raw: r.raw, category: r.category, size: 32) } else { CategoryIcon(category: r.category, size: 32) }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                    if !r.detail.isEmpty { Text(r.detail).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer(minLength: 8)
                                Text(Money.format(r.amount)).font(.subheadline).monospacedDigit()
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if !a.tips.isEmpty {
                        Divider()
                        ForEach(a.tips) { tip in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tip.title).font(.subheadline.weight(.semibold))
                                Text(tip.detail).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !a.apply.isEmpty {
                        let done = applied.contains(t.id)
                        Button {
                            Task { await model.saveBudgets(a.apply); withAnimation(Motion.spring) { _ = applied.insert(t.id) } }
                        } label: {
                            Label(done ? "Saved in Budget" : a.apply.count > 1 ? "Use these as my budgets" : "Set this as my savings goal", systemImage: done ? "checkmark" : "chart.pie.fill")
                                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
                                .foregroundStyle(Theme.accent).background(Theme.accent.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.press).disabled(done)
                    }
                    if let by = a.by { Text("Written by \(by). Check important amounts.").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if let p = t.problem {
                Text(p).font(.subheadline).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) { ProgressView(); Text(who.isOnline ? "Asking \(who.name)…" : "Looking it up…").font(.subheadline).foregroundStyle(.secondary) }
            }
        }
    }

    /// Online AIs like to write **bold** and lists; show that as it's meant.
    private static func styled(_ s: String, written: Bool) -> AttributedString {
        guard written else { return AttributedString(s) }
        let lines = s.replacingOccurrences(of: #"(?m)^\s*[-*] "#, with: "• ", options: .regularExpression).replacingOccurrences(of: #"(?m)^#+ "#, with: "", options: .regularExpression)
        return (try? AttributedString(markdown: lines, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    private var input: some View {
        HStack(spacing: 10) {
            TextField("Ask about your money", text: $text)
                .focused($typing).submitLabel(.send)
                .onSubmit { ask(text); typing = true }      // keeps the keyboard up for the next question
                .dictates($text)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassEffect(.regular.interactive(), in: Capsule())
            Button { ask(text) } label: { Image(systemName: "arrow.up").font(.body.weight(.bold)).foregroundStyle(busy || text.isEmpty ? Color.secondary : Theme.onAccent).frame(width: 28, height: 28) }
                .buttonStyle(.glassProminent).buttonBorderShape(.circle).tint(Theme.accent)
                .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("Ask")
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Theme.bg.ignoresSafeArea())         // answers scroll away underneath, not through it
    }

    private var notReady: some View {
        ContentUnavailableView {
            Label(status == .downloading ? "Almost ready" : status == .unsupported ? "Choose who answers" : "Turn on Apple Intelligence", systemImage: "sparkles")
        } description: {
            Text(status == .downloading
                 ? "Your iPhone is still downloading Apple's model. Keep it on Wi-Fi and charging, then try again."
                 : status == .unsupported ? "This iPhone can't run Apple's model. An online AI can answer instead, with your own key."
                 : "Ask Aeonic uses Apple's model on your iPhone. Open the Settings app, tap Apple Intelligence & Siri and turn on Apple Intelligence.")
        } actions: {
            Button("Use an online AI") { settings = true }.buttonStyle(.ink)
        }
    }

    private func ask(_ raw: String) {
        let q = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !q.isEmpty, !busy, let engine = model.engine else { return }
        text = ""
        let turn = Turn(question: q)
        withAnimation(Motion.spring) { turns.append(turn) }
        Task {
            var done = turn
            do {
                if who.isOnline, let key = who.key {
                    // The last few questions go along, so "and in October?" makes sense.
                    let before = turns.dropLast().suffix(4).filter { $0.answer != nil }.flatMap { [CloudTurn(mine: true, text: $0.question), CloudTurn(mine: false, text: $0.answer?.text ?? "")] }
                    let text = try await CloudAI.reply(who, key: key, model: who.model, system: CloudAI.instructions(await engine.askSummary()),
                                                       turns: before + [CloudTurn(mine: true, text: q)])
                    done.answer = AskAnswer(text: text, by: who.name)
                } else {
                    let plan = try await AskAI.plan(q, after: last, engine: engine)
                    done.answer = await engine.answer(plan)
                    if plan.kind != .other { last = (q, plan) }
                }
            } catch let e as APIError { done.problem = e.message
            } catch { done.problem = "I couldn't work that one out. Try asking it another way." }
            guard let i = turns.firstIndex(where: { $0.id == turn.id }) else { return }
            withAnimation(Motion.spring) { turns[i] = done }
        }
    }
}
#endif
