#if os(iOS)
import SwiftUI

/// The gear in Ask Aeonic: who answers, your key for an online AI, and exactly what it gets to see.
struct AskSettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(AIProvider.choiceKey) private var choice = AIProvider.apple.rawValue
    private var picked: AIProvider { AIProvider(rawValue: choice) ?? .apple }

    var body: some View {
        AppForm {
            Section {
                ForEach(AIProvider.allCases) { p in
                    Button { withAnimation(Motion.spring) { choice = p.rawValue } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.name).foregroundStyle(Color.primary)
                                Text(p.isOnline ? "\(p.company) · online, with your own key" : "Private, free, works offline").font(.caption).foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            if p == picked { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent) }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(p == picked ? .isSelected : [])
                }
            } header: { Text("Who answers") } footer: {
                Text(picked.isOnline ? "Each question is sent to \(picked.company) together with a summary of your money. Better at open questions and longer advice."
                                     : "Apple's model only works out what you ask. Aeonic does the sums and writes the answer, and nothing leaves your iPhone.")
            }
            if picked.isOnline { KeySection(p: picked).id(picked) }
            if picked.isOnline {
                Section {
                    NavigationLink { SentPreview(p: picked) } label: { Label("See what's sent", systemImage: "eye") }
                } footer: { Text("Totals, budgets and well-known stores. Never single payments, account numbers or people's names, unless you type them in your question.") }
            }
        }
        .navigationTitle("Ask Aeonic").navigationBarTitleDisplayMode(.inline)
        .keyboardDone()
        .screenBackground()
    }
}

private struct KeySection: View {
    let p: AIProvider
    @EnvironmentObject var app: AppModel
    @State private var typed = ""
    @State private var saved: Bool
    @State private var models: [String] = []
    @State private var model: String
    @State private var busy = false
    @State private var problem: String?

    init(p: AIProvider) { self.p = p; _saved = State(initialValue: p.key != nil); _model = State(initialValue: p.model) }

    var body: some View {
        Section {
            if saved {
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                Picker("Model", selection: $model) {
                    ForEach(models.contains(model) ? models : [model] + models, id: \.self) { Text($0).tag($0) }
                }
                .onChange(of: model) { _, m in p.model = m }
                Button("Remove key", role: .destructive) { p.setKey(nil); withAnimation { saved = false; models = [] } }
            } else {
                SecureField("Paste your \(p.company) API key", text: $typed).textContentType(.password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit { connect() }
                Button { connect() } label: { HStack { Text("Connect").fontWeight(.semibold); Spacer(); if busy { ProgressView() } } }
                    .disabled(busy || typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let u = p.keyPage { Link(destination: u) { Label("Get a key from \(p.company)", systemImage: "arrow.up.right.square") } }
            }
        } header: { Text(p.name) } footer: {
            if let problem { Text(problem).foregroundStyle(Theme.bad) }
            else if saved { Text("Your key is in this iPhone's Keychain and never in a backup. \(p.company) bills what you use to the account it belongs to.") }
            else { Text("Until you connect a key, Apple's model keeps answering. \(p.company) bills what you use to the account the key belongs to; the key is kept in this iPhone's Keychain.") }
        }
        .task { if let k = p.key { models = (try? await CloudAI.models(p, key: k)) ?? [] } }
    }

    /// Checks the key by asking for the list of models: free, and nothing about you is sent.
    private func connect() {
        let key = typed.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !key.isEmpty, !busy else { return }
        busy = true; problem = nil
        Task {
            defer { busy = false }
            do {
                let list = try await CloudAI.models(p, key: key)
                p.setKey(key); typed = ""
                if !list.contains(model), let first = list.first { model = list.contains(p.defaultModel) ? p.defaultModel : first; p.model = model }
                withAnimation { models = list; saved = true }
                app.message = "\(p.name) is connected"
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct SentPreview: View {
    let p: AIProvider
    @EnvironmentObject var model: AppModel
    @State private var text = ""
    var body: some View {
        ScrollView {
            Text(text).font(.footnote.monospaced()).textSelection(.enabled).padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Sent with a question").navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task { if let e = model.engine { text = CloudAI.instructions(await e.askSummary()) } }
    }
}
#endif
