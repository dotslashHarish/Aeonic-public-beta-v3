#if os(iOS)
import AuthenticationServices
import SwiftUI

/// Your encrypted backup in your own Google Drive, connected with Google OAuth 2.0. It uses the same backup password as iCloud Drive.
@MainActor
final class GoogleDrive: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleDrive()
    // All in the Keychain, so the connection survives deleting the app, like your data.
    @Published private(set) var clientId = Keychain.get("gdrive.client")
    @Published private(set) var email = Keychain.get("gdrive.email")
    @Published private(set) var on = Keychain.get("gdrive.on") != nil      // you've said which copy counts, so saving may start
    @Published private(set) var lastSaved = UserDefaults.standard.object(forKey: "gdrive.saved") as? Date
    @Published private(set) var busy = false
    @Published var error: String?
    private var access: (token: String, until: Date)?
    private var session: ASWebAuthenticationSession?
    var signedIn: Bool { email != nil }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.compactMap(\.keyWindow).first ?? ASPresentationAnchor(windowScene: scenes[0])
    }

    func setClientId(_ s: String) -> Bool {
        guard let id = GoogleOAuth.clientId(s) else {
            error = "That isn't a client ID. It ends in .apps.googleusercontent.com."; return false
        }
        Keychain.set(id, for: "gdrive.client"); clientId = id; error = nil
        return true
    }

    /// Google's own page, then the tokens. Returns the backup already in your Drive, if there is one.
    func signIn() async -> DriveFile.Found? {
        guard let clientId else { return nil }
        busy = true; defer { busy = false; session = nil }
        do {
            let a = GoogleOAuth.Attempt(clientId: clientId)
            let back: URL = try await withCheckedThrowingContinuation { c in
                let s = ASWebAuthenticationSession(url: a.url, callback: .customScheme(GoogleOAuth.scheme(clientId))) { u, e in
                    if let u { c.resume(returning: u) } else { c.resume(throwing: e ?? APIError(message: "Google didn't sign you in.")) }
                }
                s.presentationContextProvider = self
                session = s
                if !s.start() { s.cancel() }
            }
            let t = try await GoogleOAuth.tokens(a, code: a.code(back))
            let found = try await DriveFile(access: t.access).find()       // also proves the Drive API is turned on
            Keychain.set(t.refresh, for: "gdrive.refresh"); Keychain.set(t.email ?? "Google account", for: "gdrive.email")
            access = (t.access, t.until); email = t.email ?? "Google account"; error = nil
            return found
        } catch {
            if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { self.error = error.localizedDescription }
            return nil
        }
    }

    func start() { Keychain.set("1", for: "gdrive.on"); on = true }

    func signOut() async {
        if let r = Keychain.get("gdrive.refresh") { await GoogleOAuth.revoke(r) }
        forget()
    }
    func forget() {
        for k in ["gdrive.refresh", "gdrive.email", "gdrive.on"] { Keychain.set(nil, for: k) }
        UserDefaults.standard.removeObject(forKey: "gdrive.saved")
        email = nil; on = false; lastSaved = nil; access = nil; error = nil
    }

    private func file() async throws -> DriveFile {
        if let a = access, a.until > Date() { return DriveFile(access: a.token) }
        guard let clientId, let r = Keychain.get("gdrive.refresh") else { throw GoogleOAuth.SignInAgain() }
        let t = try await GoogleOAuth.refresh(r, clientId: clientId)
        if let new = t.refresh { Keychain.set(new, for: "gdrive.refresh") }
        access = (t.access, t.until)
        return DriveFile(access: t.access)
    }

    /// Called when you leave the app and after a bank sync, like the iCloud Drive backup.
    func save(engine: LocalEngine?) async {
        guard signedIn, on, !busy, let engine, await engine.worthBackingUp else { return }
        guard let data = await CloudBackup.shared.sealed(engine) else { error = "Backups are paused: choose a backup password first."; return }
        busy = true; defer { busy = false }
        do {
            try await file().save(data)
            lastSaved = Date(); error = nil
            UserDefaults.standard.set(lastSaved, forKey: "gdrive.saved")
        } catch { access = nil; self.error = error.localizedDescription }
    }

    func load() async throws -> (CloudBackup.Contents, Date?) {
        let f = try await file()
        guard let found = try await f.find() else { throw APIError(message: "There's no Aeonic backup in your Google Drive yet.") }
        return (try CloudBackup.contents(try await f.load(found.id)), found.modified)
    }
}

struct GoogleDriveView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var drive = GoogleDrive.shared
    @ObservedObject private var backup = CloudBackup.shared
    @State private var id = ""
    @State private var changing = false
    @State private var newPassword = false
    @State private var choose = false
    @State private var confirmOut = false
    @State private var confirmRestore = false
    @State private var sealed: (salt: Data, box: Data)?
    @State private var restore: LocalData?
    @State private var date: Date?

    var body: some View {
        AppForm {
            if drive.signedIn { connected } else {
                if drive.clientId != nil && !changing {
                    Section {
                        Button { Task { await signIn() } } label: {
                            HStack { Label("Sign in with Google", systemImage: "person.crop.circle"); Spacer(); if drive.busy { ProgressView() } }
                        }.disabled(drive.busy)
                        Button("Use another client ID") { id = ""; changing = true }
                    } footer: { note("Google's own page opens. Aeonic never sees your Google password, and can only reach the backup file it makes itself.") }
                } else { setUp }
            }
        }
        .navigationTitle("Google Drive").navigationBarTitleDisplayMode(.inline)
        .keyboardDone().screenBackground()
        .confirmationDialog("Your Google Drive already has an Aeonic backup", isPresented: $choose, titleVisibility: .visible) {
            Button("Bring that backup to this iPhone") { Task { await fetch() } }
            Button("Replace it with this iPhone's data", role: .destructive) { begin() }
            Button("Decide later", role: .cancel) {}
        } message: { Text("Aeonic doesn't save to Google Drive until you choose.\(date.map { " The backup is from \($0.formatted(date: .abbreviated, time: .shortened))." } ?? "")") }
        .sheet(isPresented: $newPassword) {
            BackupPasswordSheet(existing: false) { pw in try backup.setPassword(pw); drive.start(); Task { await saveNow() } }
        }
        .sheet(isPresented: Binding(get: { sealed != nil }, set: { if !$0 { sealed = nil } }), onDismiss: { if restore != nil { confirmRestore = true } }) {
            BackupPasswordSheet(existing: true) { pw in if let s = sealed { restore = try CloudBackup.open(salt: s.salt, box: s.box, password: pw) } }
        }
        .confirmationDialog("Replace everything on this iPhone with this backup?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Replace with backup", role: .destructive) {
                guard let r = restore else { return }
                restore = nil
                Task { await model.restore(r); if !drive.on { begin() } }
            }
            Button("Cancel", role: .cancel) { restore = nil }
        } message: { Text("The backup has \(restore?.transactions.count ?? 0) transactions. What's on this iPhone now is replaced.") }
        .confirmationDialog("Disconnect Google Drive?", isPresented: $confirmOut, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await drive.signOut() } }
        } message: { Text("Your data stays on this iPhone, and the backup stays in your Google Drive. Aeonic stops saving there.") }
    }

    @ViewBuilder private var connected: some View {
        Section {
            LabeledContent("Signed in as", value: drive.email ?? "")
            if drive.on {
                LabeledContent("Last backup", value: drive.lastSaved.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet")
                if !backup.hasPassword { Button("Choose a backup password") { newPassword = true } }
                else { Button("Back up now") { Task { await saveNow() } }.disabled(drive.busy) }
            } else { Button("Start backing up") { Task { await check() } }.disabled(drive.busy) }
            Button("Restore from Google Drive") { Task { await fetch() } }.disabled(drive.busy)
        } footer: { note("Aeonic saves an encrypted copy every time you leave the app, as “\(DriveFile.name)”. Google can't read it without your backup password. Your bank access key isn't in it.") }
        Section {
            if drive.error != nil { Button("Sign in again") { Task { await signIn() } } }
            Button("Disconnect", role: .destructive) { confirmOut = true }
        }
    }

    private static let steps: [(String, String)] = [
        ("Make a project", "Sign in with your Google account and create a project called Aeonic."),
        ("Turn on Google Drive", "APIs & Services → Library → Google Drive API → Enable."),
        ("Describe the app", "Google Auth Platform → Get started. App name Aeonic, your email twice, audience External. Then Audience → Publish app: in testing, Google signs you out every 7 days."),
        ("Make the client ID", "Clients → Create client → type iOS. Enter the bundle ID below. A team ID or App Store ID isn't needed."),
        ("Paste it here", "Copy the client ID and paste it below. It isn't a password: an iPhone app has no client secret."),
    ]

    @ViewBuilder private var setUp: some View {
        Section {
            ForEach(Array(Self.steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 14) {
                    Text("\(i + 1)").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent).frame(width: 28, height: 28).background(Theme.accent.opacity(0.16), in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.0).font(.subheadline.weight(.semibold))
                        Text(s.1).font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
            Link(destination: URL(string: "https://console.cloud.google.com/projectcreate")!) { Label("Open Google Cloud Console", systemImage: "arrow.up.right.square") }
            Button { UIPasteboard.general.string = Bundle.main.bundleIdentifier; model.message = "Bundle ID copied" } label: {
                LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "")
            }
        } header: { Text("About 5 minutes, once").textCase(nil) }
        Section {
            TextField("Client ID", text: $id, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote.monospaced())
            Button("Save client ID") { if drive.setClientId(id) { changing = false } }.disabled(id.trimmingCharacters(in: .whitespaces).isEmpty)
        } footer: { note("It looks like 1234-abc.apps.googleusercontent.com.") }
    }

    private func note(_ s: String) -> some View { Text(drive.error ?? s).foregroundStyle(drive.error == nil ? Color.secondary : Theme.bad) }

    private func signIn() async {
        let had = drive.on, found = await drive.signIn()
        guard drive.signedIn, drive.error == nil, !had else { return }
        ask(found?.modified, exists: found != nil)
    }
    /// Never writes over a backup from another iPhone without asking.
    private func check() async {
        do { let (_, d) = try await drive.load(); ask(d, exists: true) }
        catch let e as APIError where e.message.hasPrefix("There's no") { ask(nil, exists: false) }
        catch { drive.error = error.localizedDescription }
    }
    private func ask(_ d: Date?, exists: Bool) { date = d; if exists { choose = true } else { begin() } }
    private func begin() { if backup.hasPassword { drive.start(); Task { await saveNow() } } else { newPassword = true } }
    private func saveNow() async { await drive.save(engine: model.engine); model.message = drive.error ?? "Backed up to Google Drive" }
    private func fetch() async {
        do {
            switch try await drive.load().0 {
            case .plain(let d): restore = d; confirmRestore = true
            case .sealed(let salt, let box): restore = nil; sealed = (salt, box)
            }
        } catch { model.message = error.localizedDescription }
    }
}
#endif
