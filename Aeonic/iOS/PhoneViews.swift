#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Aeonic on iPhone runs on its own: your data, bank sync and insights all live on this phone.

/// First launch: link your bank with a guide, bring your own file, or start empty.
struct WelcomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var path: [Step] = []
    @State private var pickingCSV = false
    @State private var pickingBackup = false
    @State private var sealed: (salt: Data, box: Data)?

    enum Step: Hashable { case guide, banks }

    var body: some View {
        NavigationStack(path: $path) {
            AppForm {
                Section {
                    VStack(spacing: 10) {
                        AeonicLogo(ground: Theme.card).frame(width: 64, height: 64)
                        Text("Welcome to Aeonic").font(.title2.weight(.bold))
                        Text("Your transactions, bank connection and insights stay on this iPhone.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                Section {
                    NavigationLink(value: Step.guide) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Link my bank").font(.body.weight(.semibold))
                                Text("Step by step with Enable Banking").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "building.columns.fill").foregroundStyle(Theme.accent) }
                    }
                } footer: { Text("Works with many banks across Europe.") }
                Section {
                    Button { pickingCSV = true } label: { Label("Import a bank or Wise CSV", systemImage: "doc.text") }
                        .fileImporter(isPresented: $pickingCSV, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { r in
                            guard case .success(let url) = r else { return }
                            Task { await model.startFresh(); await model.importCSV(from: url) }
                        }
                    Button { pickingBackup = true } label: { Label("Restore a backup", systemImage: "arrow.counterclockwise") }
                        .fileImporter(isPresented: $pickingBackup, allowedContentTypes: [.json]) { r in
                            guard case .success(let url) = r else { return }
                            do {
                                switch try CloudBackup.read(url).0 {
                                case .plain(let d): Task { await model.restore(d) }
                                case .sealed(let salt, let box):
                                    // Wait for the file picker to finish closing before the password sheet opens.
                                    Task { try? await Task.sleep(for: .milliseconds(700)); sealed = (salt, box) }
                                }
                            } catch { model.message = error.localizedDescription }
                        }
                    Button { Task { await model.startFresh() } } label: { Label("Start empty", systemImage: "sparkles") }
                } header: { Text("Other ways to start") } footer: { Text("You can link a bank later in Settings.") }
            }
            .navigationTitle("Get started").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Step.self) { step in
                switch step {
                case .guide: EnableBankingGuide(onDone: { path.append(.banks) })
                case .banks: PhoneBanksView(onConnected: { Task { await model.finishSetup() } })
                }
            }
            .sheet(isPresented: Binding(get: { sealed != nil }, set: { if !$0 { sealed = nil } })) {
                BackupPasswordSheet(existing: true) { pw in
                    guard let s = sealed else { return }
                    await model.restore(try CloudBackup.open(salt: s.salt, box: s.box, password: pw))
                }
            }
        }
    }
}

struct PhoneSettingsView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var google = GoogleSync.shared
    @State private var importingCSV = false
    @State private var backupURL: URL?
    @State private var confirmErase = false
    @StateObject private var backup = BackupFlow()
    @State private var drawn = Palette.current.palette.id
    @State private var redraw = 0       // a new scheme: draw this page again once you're back on it
    @AppStorage(Palette.key, store: Palette.store) private var palette = ""

    var body: some View {
        AppForm {
            AppearancePicker { if drawn != palette { drawn = palette; redraw += 1 } }
            Section {
                NavigationLink { CategoriesView() } label: { Label("Categories", systemImage: "square.grid.2x2.fill") }
                NavigationLink { TaxView() } label: {
                    HStack {
                        Label("Tax estimate", systemImage: "percent")
                        Text("BETA").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(Theme.accent).background(Theme.accent.opacity(0.16), in: Capsule())
                    }
                }
            } header: { Text("Categories and tax") } footer: { Text("Make your own categories, with your own name, icon and colour. The tax estimate is a rough guide while it's in beta, and it's never taken off your income in Aeonic.") }
            SecurityAlertsSettings()
            Section {
                ForEach(model.state?.ebAccounts ?? []) { a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(a.bank ?? "Bank") · \(a.name ?? "Account") ··\(a.ibanEnd ?? "")")
                        Group {
                            if a.expired == true { Text("Access expired. Connect again below.").foregroundStyle(Theme.bad) }
                            else if let e = a.lastError { Text(e).foregroundStyle(Theme.bad) }
                            else {
                                Text("\(model.online ? "" : "No internet · ")Last synced \(a.lastSync?.replacingOccurrences(of: "T", with: " ") ?? "never")\(a.validUntil.map { " · access until \(Dates.short(String($0.prefix(10))))" } ?? "")")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                    }
                    .swipeActions {
                        Button("Disconnect", role: .destructive) {
                            Task { await model.perform("Disconnected") { let _: OK = try await model.api.send("DELETE", "api/eb/accounts/\(a.uid)") } }
                        }
                    }
                }
                if !(model.state?.ebAccounts ?? []).isEmpty {
                    Button("Sync bank now") { Task { await model.syncBank() } }
                }
                if model.state?.ebConfigured == true {
                    NavigationLink("Connect a bank") { PhoneBanksView() }
                } else {
                    NavigationLink("Set up bank access") { EnableBankingGuide() }
                }
                NavigationLink("Instant store names") { InstantStoresGuide() }
                Button("Import a bank or Wise CSV") { importingCSV = true }
            } header: { Text("Bank") } footer: {
                Text("Aeonic syncs when you open it and when iOS gives it background time, at most every 6 hours. Banks allow only a few automatic updates a day. Instant store names show the store the moment you pay with Apple Pay.")
            }
            CloudBackupSection(flow: backup) { Task { backupURL = await model.backupFile() } }
            // Sync through your own Google project isn't offered any more. If you're signed in, your copy there stays within reach.
            if google.signedIn { GoogleAccountSection() }
            Section {
                NavigationLink("Storage and offload") { StorageView() }
                Button("Erase everything on this iPhone", role: .destructive) { confirmErase = true }
            } header: { Text("Your data") } footer: {
                Text("Your data lives on this iPhone. Make a backup above before you erase it.")
            }
        }
        .id(redraw)
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .keyboardDone()
        .screenBackground()
        .fileImporter(isPresented: $importingCSV, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { r in
            if case .success(let url) = r { Task { await model.importCSV(from: url) } }
        }
        .sheet(item: $backupURL) { url in ShareSheet(items: [url]) }
        .modifier(BackupSheets(flow: backup))
        .confirmationDialog("Erase all of Aeonic's data on this iPhone?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Erase everything", role: .destructive) { Task { await model.eraseEverything() } }
        } message: {
            Text("Transactions, rules, goals and the bank connection are deleted. This can't be undone.")
        }
    }
}

struct AppearancePicker: View {
    var changed: () -> Void = {}
    @AppStorage(Palette.key, store: Palette.store) private var palette = ""
    @AppStorage(Appearance.key) private var appearance = Appearance.dark.rawValue
    @AppStorage(CalmAnimations.key) private var animations = CalmAnimations.standard.rawValue
    var body: some View {
        Section {
            Picker("Appearance", selection: $appearance.animation(Motion.spring)) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            NavigationLink { ColoursView().onDisappear(perform: changed) } label: {
                HStack {
                    Label("Colours", systemImage: "paintpalette.fill")
                    Spacer()
                    Text(Palette.from(palette).name).foregroundStyle(.secondary)
                }
            }
            Picker(selection: $animations) {
                ForEach(CalmAnimations.Mode.allCases) { Text($0.title).tag($0.rawValue) }
            } label: { Label("Animations", systemImage: "wand.and.stars") }
            .pickerStyle(.menu)
        } header: { Text("Appearance") } footer: {
            switch CalmAnimations.Mode(rawValue: animations) ?? .once {
            case .always: Text("Numbers count up and charts grow every time you open a screen.")
            case .once: Text("Numbers count up and charts grow the first time you see a screen each time you open Aeonic. After that they're simply there.")
            case .never: Text("Everything is there straight away, without any movement.")
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

/// Connect a bank from the phone. The bank's login runs inside Aeonic; when the bank sends the page
/// back to Aeonic's address it's caught here, so there's nothing to copy and paste.
struct PhoneBanksView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var banks: [BankOption] = []
    @State private var filter = ""
    @State private var loginURL: URL?
    @State private var status = ""
    @State private var busy = false
    @AppStorage("ebCountry") private var country = PhoneBanksView.home
    var onConnected: (() -> Void)?

    /// Where Enable Banking has banks.
    static let countries = ["AT", "BE", "BG", "CY", "CZ", "DE", "DK", "EE", "ES", "FI", "FR", "GB", "GR", "HR", "HU", "IE",
                            "IS", "IT", "LI", "LT", "LU", "LV", "MT", "NL", "NO", "PL", "PT", "RO", "SE", "SI", "SK"]
    static var home: String { Locale.current.region.map(\.identifier).flatMap { countries.contains($0) ? $0 : nil } ?? "DE" }

    var body: some View {
        AppList {
            Picker("Country", selection: $country) {
                ForEach(Self.countries, id: \.self) { Text(Locale.current.localizedString(forRegionCode: $0) ?? $0).tag($0) }
            }
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            ForEach(banks.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { b in
                Button { Task { await start(b) } } label: { Text(b.name).foregroundStyle(.primary) }.disabled(busy)
            }
        }
        .spokenSearch(text: $filter, prompt: "Sparkasse, ING, N26…")
        .navigationTitle("Connect a bank")
        .task(id: country) { await load() }
        .sheet(item: $loginURL) { url in
            NavigationStack {
                PhoneBankWebView(url: url) { callback in
                    loginURL = nil
                    Task { await finish(callback) }
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Log in at your bank").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { loginURL = nil; status = "Login cancelled." } } }
            }
        }
    }

    func load() async {
        // From the Welcome screen the key was just saved, before any state is loaded.
        guard onConnected != nil || model.state?.ebConfigured == true else {
            status = "Set up bank access first: Settings → Set up bank access."
            return
        }
        status = "Loading banks…"; banks = []
        do { banks = try await model.api.get("api/eb/banks", query: ["country": country]); status = "" }
        catch { status = error.localizedDescription }
    }

    func start(_ bank: BankOption) async {
        busy = true; defer { busy = false }
        do {
            let r: URLResponseBody = try await model.api.send("POST", "api/eb/start", body: ["bank": bank.name, "country": country])
            loginURL = URL(string: r.url)
        } catch { status = error.localizedDescription }
    }

    func finish(_ callback: URL) async {
        status = "Connecting and importing…"
        do {
            let r: FinishResult = try await model.api.send("POST", "api/eb/finish", body: ["url": callback.absoluteString])
            model.message = "Connected \(r.bank): \(r.accounts) account(s), \(r.sync.added) transactions imported"
            if let onConnected { onConnected() } else { await model.refresh(); dismiss() }
        } catch { status = error.localizedDescription }
    }
}

struct PhoneBankWebView: UIViewRepresentable {
    let url: URL
    let onCallback: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCallback: onCallback) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()  // no bank cookies kept on the phone
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onCallback: (URL) -> Void
        private var fired = false
        init(onCallback: @escaping (URL) -> Void) { self.onCallback = onCallback }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let u = action.request.url, EB.isCallback(u) {
                decisionHandler(.cancel)
                if !fired { fired = true; onCallback(u) }
                return
            }
            // Some banks hand off to their own app for approval (e.g. pushTAN): let iOS open it.
            if let u = action.request.url, let s = u.scheme, !["http", "https", "about", "data", "blob"].contains(s) {
                decisionHandler(.cancel)
                UIApplication.shared.open(u)
                return
            }
            decisionHandler(.allow)
        }

        // Some banks open their login in a new window; keep it in this one.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let u = action.request.url { webView.load(URLRequest(url: u)) }
            return nil
        }
    }
}
#endif
