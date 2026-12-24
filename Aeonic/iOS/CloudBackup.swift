#if os(iOS)
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// Keeps a copy of your data in a folder you choose, usually in iCloud Drive, and brings it back on any iPhone.
/// Real iCloud sync needs a paid Apple developer account; a free one can still write to a folder you picked.
/// The bank's access key stays in this iPhone's Keychain and is never in the backup.
/// The copy is encrypted with a backup password you choose, so the file is useless to anyone else, Apple included.
@MainActor
final class CloudBackup: ObservableObject {
    static let shared = CloudBackup()
    private let bookmarkKey = "backupFolderBookmark"
    static let fileName = "Aeonic backup.json"

    @Published private(set) var folderName: String?
    @Published private(set) var lastBackup: Date? = UserDefaults.standard.object(forKey: "lastCloudBackup") as? Date
    @Published private(set) var error: String?

    @Published private(set) var hasPassword = Keychain.get("backup.key") != nil && CloudBackup.salt != nil

    init() { folderName = resolve().map(Self.name) }

    // MARK: Backup password

    /// Sets (or changes) the password. Only the key made from it is kept, in this iPhone's Keychain.
    func setPassword(_ password: String) throws {
        guard password.count >= 8 else { throw APIError(message: "Use at least 8 characters.") }
        let salt = CloudCrypto.newSalt()
        guard let key = CloudCrypto.key(password: password, salt: salt) else { throw APIError(message: "Enter a password.") }
        UserDefaults.standard.set(salt, forKey: "backup.salt")
        Keychain.set(salt.base64EncodedString(), for: "backup.salt")       // stays with the key when Aeonic is deleted
        Keychain.set(key.withUnsafeBytes { Data($0) }.base64EncodedString(), for: "backup.key")
        hasPassword = true
    }

    private static var salt: Data? { UserDefaults.standard.data(forKey: "backup.salt") ?? Keychain.get("backup.salt").flatMap { Data(base64Encoded: $0) } }

    /// The encrypted backup file, for iCloud Drive or Google Drive. Nil without a password.
    func sealed(_ engine: LocalEngine) async -> Data? {
        guard let key, let salt = Self.salt, let plain = try? await engine.exportBackup(), let box = try? CloudCrypto.seal(plain, key: key) else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["sprout_backup": 2, "salt": salt.base64EncodedString(), "data": box.base64EncodedString()])
    }

    private var key: SymmetricKey? { Keychain.get("backup.key").flatMap { Data(base64Encoded: $0) }.map { SymmetricKey(data: $0) } }

    /// What's in a backup file: encrypted (needs the password) or an older plain copy.
    enum Contents { case sealed(salt: Data, box: Data), plain(LocalData) }

    static func open(salt: Data, box: Data, password: String) throws -> LocalData {
        guard let key = CloudCrypto.key(password: password, salt: salt) else { throw APIError(message: "Enter the backup password.") }
        let plain: Data
        do { plain = try CloudCrypto.open(box, key: key) } catch { throw APIError(message: "That isn't the password this backup was saved with.") }
        guard let d = try? JSONDecoder().decode(LocalData.self, from: plain) else { throw APIError(message: "That backup is damaged.") }
        return d
    }

    /// The name Files shows for a folder ("On My iPhone", "Aeonic"), not its name on disk.
    static func name(_ url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let n = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
        return n == "File Provider Storage" ? "On My iPhone" : n
    }

    private func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        if stale, let fresh = try? url.bookmarkData() { UserDefaults.standard.set(fresh, forKey: bookmarkKey) }
        return url
    }

    /// You picked a folder: remember it and back up straight away.
    func choose(_ url: URL, engine: LocalEngine?) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            UserDefaults.standard.set(try url.bookmarkData(), forKey: bookmarkKey)
            folderName = Self.name(url)
            guard Self.setAside(url.appendingPathComponent(Self.fileName)) else {
                stop(); error = "There's already a backup in that folder, and it couldn't be renamed. Choose another folder."; return
            }
            await backUp(engine: engine)
        } catch { self.error = "Aeonic can't use that folder. Choose one in iCloud Drive." }
    }

    /// The folder already has a backup, maybe from another iPhone: it gets a name of its own instead of being written over.
    private static func setAside(_ file: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return true }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let saved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        let older = file.deletingLastPathComponent().appendingPathComponent("Aeonic backup \(f.string(from: saved)).json")
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forMoving, error: nil) { try? FileManager.default.moveItem(at: $0, to: older) }
        return !FileManager.default.fileExists(atPath: file.path)
    }

    func stop() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        folderName = nil
    }

    /// "Erase everything": this iPhone forgets the folder and the password. The backup itself stays where it is.
    func forget() {
        stop()
        for k in ["backup.key", "backup.salt"] { Keychain.set(nil, for: k) }
        for k in ["backup.salt", "lastCloudBackup"] { UserDefaults.standard.removeObject(forKey: k) }
        hasPassword = false; lastBackup = nil; error = nil
    }

    /// Writes the latest copy. Called when you leave the app and after a bank sync.
    func backUp(engine: LocalEngine?) async {
        guard let engine, let folder = resolve() else { return }
        guard await engine.worthBackingUp else { return }
        guard hasPassword else { error = "Backups are paused: choose a backup password first."; return }
        guard let data = await sealed(engine) else { return }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        // Saved under one of the app's old names before: rename that file instead of leaving an old copy next to the new one.
        let new = folder.appendingPathComponent(Self.fileName)
        for name in ["Autarkic backup.json", "Sprout backup.json"] {
            let old = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: old.path) && !FileManager.default.fileExists(atPath: new.path) { try? FileManager.default.moveItem(at: old, to: new) }
        }
        var failure: NSError?, written = false
        // iCloud Drive files are shared with the system, so write through a file coordinator.
        NSFileCoordinator().coordinate(writingItemAt: folder.appendingPathComponent(Self.fileName), options: .forReplacing, error: &failure) { url in
            written = (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil
        }
        if written {
            lastBackup = Date(); error = nil
            UserDefaults.standard.set(lastBackup, forKey: "lastCloudBackup")
        } else {
            error = "Couldn't save the backup. Check that iCloud Drive is on, or choose the folder again."
        }
    }

    /// Reads a backup file and checks it's really Aeonic's, without changing anything yet.
    static func read(_ url: URL) throws -> (Contents, Date?) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var failure: NSError?, bytes: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { bytes = try? Data(contentsOf: $0) }
        guard let bytes, bytes.count < 50_000_000 else { throw APIError(message: "That isn't an Aeonic backup.") }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (try contents(bytes), date)
    }

    static func contents(_ bytes: Data) throws -> Contents {
        if let j = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any], j["sprout_backup"] != nil,
           let salt = (j["salt"] as? String).flatMap({ Data(base64Encoded: $0) }),
           let box = (j["data"] as? String).flatMap({ Data(base64Encoded: $0) }) {
            return .sealed(salt: salt, box: box)
        }
        guard let d = try? JSONDecoder().decode(LocalData.self, from: bytes), !d.transactions.isEmpty else {
            throw APIError(message: "That isn't an Aeonic backup.")
        }
        return .plain(d)
    }
}

/// What the backup rows in Settings have open. The sheets hang on the whole page (`backupSheets`), not on the rows: put on
/// a section, iOS gives every row its own, and they get in each other's way.
@MainActor final class BackupFlow: ObservableObject {
    @Published var choosingFolder = false
    @Published var choosingFile = false
    @Published var pending: (LocalData, Date?)?
    @Published var confirm = false
    @Published var askNewPassword = false       // then pick the folder, if that's what you were doing
    @Published var folderAfterPassword = false
    @Published var sealed: (salt: Data, box: Data, date: Date?)?
}

/// Settings section: where the backup goes, when it last happened, and restoring.
struct CloudBackupSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var flow: BackupFlow
    let export: () -> Void          // a copy you keep somewhere yourself
    @ObservedObject private var backup = CloudBackup.shared

    var body: some View {
        Section {
            if let folder = backup.folderName {
                if !backup.hasPassword {
                    Button { flow.folderAfterPassword = false; flow.askNewPassword = true } label: {
                        Label("Choose a backup password", systemImage: "exclamationmark.lock.fill").foregroundStyle(Theme.warn)
                    }
                }
                LabeledContent("Saving to", value: folder)
                LabeledContent("Last backup", value: backup.lastBackup.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet")
                Button("Back up now") { Task { await backup.backUp(engine: model.engine); model.message = backup.error ?? "Backed up" } }
                Button("Change folder") { flow.choosingFolder = true }
                if backup.hasPassword { Button("Change backup password") { flow.folderAfterPassword = false; flow.askNewPassword = true } }
                Button("Stop backing up", role: .destructive) { backup.stop() }
            } else {
                Button {
                    if backup.hasPassword { flow.choosingFolder = true } else { flow.folderAfterPassword = true; flow.askNewPassword = true }
                } label: { Label("Back up to iCloud Drive", systemImage: "icloud.and.arrow.up") }
            }
            NavigationLink { GoogleDriveView() } label: { Label("Back up to Google Drive", systemImage: "externaldrive.badge.icloud") }
            Button { flow.choosingFile = true } label: { Label("Restore from a backup", systemImage: "icloud.and.arrow.down") }
            Button(action: export) { Label("Export a backup", systemImage: "square.and.arrow.up") }
        } header: { Text("Backup") } footer: {
            Text(backup.error ?? "Choose a folder in iCloud Drive and Aeonic saves an encrypted copy there every time you leave the app. On a new iPhone, restore it here with your backup password. Your bank access key isn't in the backup: set up bank access again after restoring.")
        }
    }
}

struct BackupSheets: ViewModifier {
    @EnvironmentObject var model: AppModel
    @ObservedObject var flow: BackupFlow
    @ObservedObject private var backup = CloudBackup.shared

    func body(content: Content) -> some View {
        content
        // One view can open only one kind of file picker.
        .background {
            Color.clear
            .fileImporter(isPresented: $flow.choosingFolder, allowedContentTypes: [.folder]) { r in
                if case .success(let url) = r { Task { await backup.choose(url, engine: model.engine); model.message = backup.error ?? "Aeonic backs up to \(CloudBackup.name(url)) now" } }
            }
        }
        .background {
            Color.clear
            .fileImporter(isPresented: $flow.choosingFile, allowedContentTypes: [.json]) { r in
                guard case .success(let url) = r else { return }
                flow.pending = nil
                do {
                    switch try CloudBackup.read(url) {
                    case (.plain(let d), let date): flow.pending = (d, date); flow.confirm = true
                    case (.sealed(let salt, let box), let date):
                        // Wait for the file picker to finish closing before the password sheet opens.
                        Task { try? await Task.sleep(for: .milliseconds(700)); flow.sealed = (salt, box, date) }
                    }
                } catch { model.message = error.localizedDescription }
            }
        }
        // The next step opens only once the password sheet has fully closed (iOS shows one at a time).
        .sheet(isPresented: $flow.askNewPassword, onDismiss: {
            guard backup.hasPassword else { return }
            if flow.folderAfterPassword { flow.folderAfterPassword = false; flow.choosingFolder = true }
        }) {
            BackupPasswordSheet(existing: false) { pw in
                try backup.setPassword(pw)
                if !flow.folderAfterPassword { await backup.backUp(engine: model.engine) }
            }
        }
        .sheet(isPresented: Binding(get: { flow.sealed != nil }, set: { if !$0 { flow.sealed = nil } }), onDismiss: {
            if flow.pending != nil { flow.confirm = true }
        }) {
            BackupPasswordSheet(existing: true) { pw in
                guard let s = flow.sealed else { return }
                flow.pending = (try CloudBackup.open(salt: s.salt, box: s.box, password: pw), s.date)
            }
        }
        .confirmationDialog("Replace everything on this iPhone with this backup?", isPresented: $flow.confirm, titleVisibility: .visible) {
            Button("Replace with backup", role: .destructive) {
                guard let p = flow.pending else { return }
                Task { await model.restore(p.0) }
            }
        } message: {
            if let p = flow.pending {
                Text("The backup has \(p.0.transactions.count) transactions\(p.1.map { ", saved \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""). What's on this iPhone now is replaced and can't be brought back.")
            }
        }
    }
}

/// Choose the backup password, or type it to open a backup.
struct BackupPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existing: Bool                   // opening a backup rather than choosing a new password
    var onDone: (String) async throws -> Void
    @State private var password = ""
    @State private var again = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            AppForm {
                Section {
                    SecureField(existing ? "Backup password" : "New backup password", text: $password)
                        .textContentType(existing ? .password : .newPassword)
                    if !existing { SecureField("Type it again", text: $again).textContentType(.newPassword) }
                } footer: {
                    Text(error ?? (existing ? "The password you chose when you set up iCloud Drive backup."
                                            : "Your backup is encrypted with this, so nobody else can read it, Apple included. If you forget it, the backup can't be opened: keep it in your password manager."))
                        .foregroundStyle(error == nil ? Color.secondary : Theme.bad)
                }
            }
            .navigationTitle(existing ? "Open backup" : "Backup password").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(existing ? "Open" : "Save") { save() }.disabled(busy || password.isEmpty || (!existing && again.isEmpty))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard existing || password == again else { error = "Those don't match."; return }
        busy = true
        Task {
            defer { busy = false }
            do { try await onDone(password); dismiss() } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
