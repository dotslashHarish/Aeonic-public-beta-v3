#if os(iOS)
import SwiftUI

/// What Aeonic keeps on this iPhone, and how to take the app off for a while without losing anything.
struct StorageView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(KeptCopy.key) private var keep = true
    @State private var data = 0
    @State private var copies = 0
    @State private var temporary = 0
    @State private var days = 0
    @State private var info: KeptCopy.Info?
    @State private var ready = false
    @State private var failed = false
    @State private var busy = false
    @State private var confirmOff = false
    /// Installed from Xcode rather than the App Store or TestFlight: iOS can't download it again by itself.
    private let fromXcode = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil

    var body: some View {
        AppForm {
            Section {
                LabeledContent("Your data", value: size(data))
                LabeledContent("Copies of the last \(LocalStore.days) days", value: days == 0 ? "None yet" : size(copies))
                LabeledContent("Temporary files", value: size(temporary))
            } header: { Text("On this iPhone") } footer: {
                Text("If your data file is ever damaged, Aeonic goes back to the newest copy by itself.")
            }
            Section {
                Toggle("Keep my data if Aeonic is deleted", isOn: Binding(get: { keep }, set: { if $0 { keep = true; Task { await save() } } else { confirmOff = true } }))
                if keep { LabeledContent("Last kept", value: info.map { $0.savedAt.formatted(.relative(presentation: .named)) } ?? "Not yet") }
            } footer: {
                Text("A copy stays in this iPhone's Keychain and comes back when you install Aeonic again. It never leaves this iPhone, so also use a backup in case you lose the iPhone. “Erase everything” removes it too.")
            }
            Section {
                if ready {
                    Label("Your data is safe. You can offload Aeonic now.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                    step(1, "Open the Settings app, then General → iPhone Storage → Aeonic.")
                    step(2, "Tap Offload App. Don't choose Delete App.")
                    step(3, fromXcode ? "To come back, install Aeonic from Xcode again, over the greyed-out icon." : "To come back, tap the Aeonic icon with the cloud next to it.")
                } else {
                    Button { Task { await prepare() } } label: {
                        HStack { Label("Get ready to offload", systemImage: "icloud.and.arrow.down"); Spacer(); if busy { ProgressView() } }
                    }.disabled(busy)
                }
            } header: { Text("Offload Aeonic") } footer: {
                if failed { Text("Aeonic couldn't check its copy, so don't offload yet. Export a backup first.").foregroundStyle(Theme.bad) }
                else {
                    Text("Offloading takes the app off your iPhone but keeps your data. Only iOS can do the last step, so Aeonic saves and checks everything first, clears temporary files and shows you where to tap."
                         + (fromXcode ? " This copy came from Xcode, so iOS can't download it again: you need your Mac to bring it back." : ""))
                }
            }
        }
        .navigationTitle("Storage and offload").navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task { look() }
        .confirmationDialog("Stop keeping a copy?", isPresented: $confirmOff, titleVisibility: .visible) {
            Button("Remove the kept copy", role: .destructive) { keep = false; model.engine?.store.kept?.forget(); look() }
        } message: { Text("If you delete Aeonic after this, your data on this iPhone is gone unless you have a backup.") }
    }

    private func step(_ n: Int, _ s: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.footnote.weight(.bold)).foregroundStyle(Theme.accent).frame(width: 24, height: 24).background(Theme.accent.opacity(0.16), in: Circle())
            Text(s).font(.subheadline)
        }
    }
    private func size(_ n: Int) -> String { n.formatted(.byteCount(style: .file)) }

    private func look() {
        guard let s = model.engine?.store else { return }
        data = s.dataSize; copies = s.copiesSize; days = s.copies.count; info = s.kept?.info
        temporary = LocalStore.size(FileManager.default.temporaryDirectory) + LocalStore.size(URL.cachesDirectory)
    }
    private func save() async { await model.engine?.keepCopy(); look() }

    private func prepare() async {
        guard let engine = model.engine else { return }
        busy = true; defer { busy = false }
        failed = !(await engine.safeToOffload())
        guard !failed else { return }
        await CloudBackup.shared.backUp(engine: engine)
        await GoogleDrive.shared.save(engine: engine)
        URLCache.shared.removeAllCachedResponses()
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) }
        look()
        withAnimation { ready = true }
    }
}
#endif
