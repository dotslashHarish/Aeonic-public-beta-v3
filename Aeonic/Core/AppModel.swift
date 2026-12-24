import Foundation
import Network
import SwiftUI
#if os(iOS)
import UIKit
#endif

#if os(iOS)
/// Ends a UIKit background task exactly once.
@MainActor final class BackgroundTaskBox {
    var id: UIBackgroundTaskIdentifier = .invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif

@MainActor
final class AppModel: ObservableObject {
    // Connection
    @Published var serverAddress: String { didSet { UserDefaults.standard.set(serverAddress, forKey: "serverAddress") } }
    #if os(macOS)
    @Published private(set) var isPaired: Bool
    #else
    @Published private(set) var isPaired: Bool {
        // You've only just set the app up, so don't ask for Face ID straight away. It locks from the next time you leave.
        didSet { if isPaired && !oldValue { AppRouter.shared.locked = false } }
    }
    #endif

    // Data
    @Published var state: AppState?
    @Published var plan: Plan?
    @Published var currentReport: Report?
    @Published var month: String = AppModel.monthString(Date())
    @Published var lastUpdated: Date?
    @Published var isOffline = false
    @Published var isLoading = false
    @Published var isSyncing = false        // really talking to your bank right now
    @Published var online = true            // whether this device has an internet connection
    private let network = NWPathMonitor()
    @Published var message: String?

    let api: AeonicAPI
    /// iPhone: the engine and data live on the phone. Nil on the Mac, which talks to the Python engine.
    let engine: LocalEngine?

    init() {
        #if os(macOS)
        let address = "127.0.0.1:5173"
        api = AeonicAPI(baseURL: URL(string: "http://\(address)")!)
        serverAddress = address
        isPaired = true
        engine = nil
        loadCache()
        #else
        // Phone only: no Mac, no server. "Paired" here means Aeonic has been set up on this phone.
        // One shared engine, so Siri / Action Button cash logging writes to the same data the app shows.
        let eng = SharedEngine.engine
        let store = eng.store
        api = AeonicAPI(baseURL: URL(string: "http://localhost")!)
        api.local = eng
        engine = eng
        serverAddress = ""
        // Nothing is built in: until you link a bank, import a file or start empty, the Welcome screen shows.
        isPaired = store.exists
        // Cash logged from Siri or the Action Button while the app is open: redraw.
        NotificationCenter.default.addObserver(forName: .aeonicDataChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        // Know straight away when the internet goes, and catch up with the bank when it's back.
        network.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.online != up else { return }
                self.online = up
                if up && UIApplication.shared.applicationState == .active { await self.openedSync() }
            }
        }
        network.start(queue: DispatchQueue(label: "sprout.network"))
        #endif
    }

    static func monthString(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", c.year!, c.month!)
    }

    // MARK: Pairing (iPhone)

    func pair(address: String, code: String) async -> Bool {
        let clean = address.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "http://", with: "")
        let host = clean.contains(":") ? clean : "\(clean):5173"
        guard let url = URL(string: "http://\(host)") else { message = "That address doesn't look right."; return false }
        let probe = AeonicAPI(baseURL: url)
        do {
            #if os(iOS)
            let name = UIDevice.current.name
            #else
            let name = Host.current().localizedName ?? "Mac"
            #endif
            let res: TokenResponse = try await probe.send("POST", "api/pair", body: ["code": code, "name": name])
            Keychain.set(res.token, for: "deviceToken")
            serverAddress = host
            api.baseURL = url
            api.token = res.token
            isPaired = true
            await refresh()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func unpair() {
        Keychain.set(nil, for: "deviceToken")
        api.token = nil
        isPaired = false
        state = nil; plan = nil
    }

    // MARK: Setting up on iPhone

    #if os(iOS)
    func startFresh() async {
        guard let engine else { return }
        // Bank access already saved during setup: keep it rather than wiping it.
        if engine.store.exists { isPaired = true; await refresh(); return }
        do { try await engine.replaceAll(LocalData()); isPaired = true; await refresh() }
        catch { message = "Couldn't create Aeonic's data on this iPhone." }
    }

    func importCSV(from url: URL) async {
        guard let engine else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try Data(contentsOf: url)
            let r = try await engine.importCSV(file)
            message = "Imported \(r["added"] as? Int ?? 0) new transactions (\(r["skipped"] as? Int ?? 0) already there)"
            await refresh()
        } catch { message = error.localizedDescription }
    }

    /// A copy of everything, written to a temporary file for the share sheet. Nothing is uploaded.
    func backupFile() async -> URL? {
        guard let engine, let d = try? await engine.exportBackup() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Aeonic backup \(Self.dayString(Date())).json")
        do { try d.write(to: url, options: [.atomic, .completeFileProtection]); return url } catch { return nil }
    }

    /// Puts a backup in place of what's on this iPhone. The bank's access key stays as it is.
    func restore(_ d: LocalData) async {
        guard let engine else { return }
        do {
            try await engine.replaceAll(d)
            await engine.upgradeData()      // a backup from an earlier version
            isPaired = true
            message = "Restored \(d.transactions.count) transactions"
            await refresh()
        } catch { message = "Couldn't restore that backup: \(error.localizedDescription)" }
    }

    func setBankAccess(appId: String, keyFile: URL) async -> Bool {
        guard let engine else { return false }
        let scoped = keyFile.startAccessingSecurityScopedResource()
        defer { if scoped { keyFile.stopAccessingSecurityScopedResource() } }
        do {
            let pem = String(decoding: try Data(contentsOf: keyFile), as: UTF8.self)
            _ = try await engine.setBankAccess(appId: appId, pem: pem)
            message = "Bank access is set up on this iPhone"
            await refresh()
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    /// The first bank is linked from the Welcome screen: the app is set up now.
    func finishSetup() async { isPaired = true; await refresh() }

    func eraseEverything() async {
        guard let engine else { return }
        engine.store.erase()
        Keychain.set(nil, for: EB.keyItem)
        AIProvider.forgetAll()
        CloudBackup.shared.forget()
        await GoogleDrive.shared.signOut()
        try? await engine.replaceAll(LocalData())
        engine.store.erase()
        state = nil; plan = nil; currentReport = nil
        isPaired = false
        WidgetBridge.clear()
    }

    /// First thing on launch: upgrade saved data if needed, show your numbers, then sync.
    func launch() async {
        guard let engine else { await refresh(); return }
        await engine.reloadIfNeeded()
        if !engine.store.needsReload { await engine.upgradeData() }
        if let note = engine.store.takeNote() { message = note }
        await refresh()
        loaded = true
        startWork()
    }

    private var loaded = false, shown = false, working = false
    /// The launch screen is gone. Only now talk to your bank, so nothing competes with the opening.
    func launchShown() { shown = true; startWork() }
    private func startWork() {
        guard loaded, shown, !working else { return }
        working = true
        Task {
            try? await Task.sleep(for: .seconds(0.6))
            AppIcon.match()             // in case it didn't take last time
            await openedSync()
            checkRecap()
        }
    }

    /// After a sync: notify about new purchases and budgets passing 80% / 100% (as set in Settings).
    func postAlerts() async {
        guard let engine else { return }
        let d = UserDefaults.standard
        let alerts = await engine.takeAlerts(newPurchases: d.object(forKey: Prefs.purchaseAlerts) as? Bool ?? true,
                                             budgetWarnings: d.object(forKey: Prefs.budgetAlerts) as? Bool ?? true)
        for a in alerts { Notifications.post(id: a.id, title: a.title, body: a.body) }
    }

    /// On the 1st (or the first time you open Aeonic in a new month), show last month's recap once.
    func checkRecap() {
        let last = Self.monthString(Calendar.current.date(byAdding: .month, value: -1, to: Date())!)
        guard UserDefaults.standard.string(forKey: Prefs.recapShown) != last, state?.hasData == true else { return }
        UserDefaults.standard.set(last, forKey: Prefs.recapShown)
        AppRouter.shared.recapMonth = last
    }

    /// You opened the app: pull new transactions if the last sync was 30+ minutes ago. You're using the
    /// app, so the bank is told you're here and its daily limit for automatic updates doesn't apply.
    /// Bumped when you come back after a while: every tab starts over on today's numbers.
    @Published var freshStart = 0
    private var awaySince: Date?
    func wentAway() { awaySince = Date(); CalmAnimations.leftApp() }
    func cameBack() {
        defer { awaySince = nil }
        let current = AppModel.monthString(Date())
        guard let t = awaySince, Date().timeIntervalSince(t) > 15 || month != current else { return }
        month = current
        CalmAnimations.reopened()
        freshStart += 1
    }

    func openedSync() async {
        await engine?.reloadIfNeeded()
        Task { await syncGroups() }
        guard let engine, isPaired, online, working, await engine.syncIsDue(minAge: 30 * 60) else { return }
        isSyncing = true
        let synced = (try? await shielded { await engine.syncIfDue(minAge: 30 * 60, userPresent: true) }) ?? false
        isSyncing = false
        if synced { await postAlerts(); await refresh(); await engine.keepCopy(); await CloudBackup.shared.backUp(engine: engine); await GoogleDrive.shared.save(engine: engine); await GoogleSync.shared.save(engine: engine) }
    }

    /// Background time from iOS (no one is looking): at most every 6 hours, within the bank's limit.
    func syncIfDue() async {
        guard let engine, isPaired else { return }
        await syncGroups()
        let synced = (try? await shielded { await engine.syncIfDue() }) ?? false
        if synced { await postAlerts(); await refresh() }
    }

    /// What friends added to your groups comes in, what you did goes out.
    func syncGroups() async {
        guard let engine, isPaired, GroupServer.current != nil else { return }
        let shared = await engine.sharesGroups
        UserDefaults.standard.set(shared, forKey: "groupsShared")
        guard shared else { GroupSync.shared.done(nil); return }
        guard online else { GroupSync.shared.done("No connection. Your group is saved on this iPhone and updates when you're back online."); return }
        guard let r = try? await shielded({ await engine.syncGroups() }) else { return }
        GroupSync.shared.done(r.error)
        if r.changed { await refresh() }
        guard !r.news.isEmpty else { return }
        if UIApplication.shared.applicationState == .active { message = r.news.count == 1 ? r.news[0] : "\(r.news.count) changes in your groups" }
        else { for n in r.news.prefix(5) { Notifications.post(id: "group:" + UUID().uuidString, title: "Groups", body: n) } }
    }

    /// Runs bank work in its own task, so it isn't cut off when the screen that started it redraws
    /// (pull to refresh cancels its work when the view updates) and keeps going for a bit if you leave the app.
    func shielded<T>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let box = BackgroundTaskBox()
        box.id = UIApplication.shared.beginBackgroundTask(withName: "Bank sync") { box.end() }
        defer { box.end() }
        let task = Task { @MainActor in try await work() }
        return try await task.value
    }
    #endif

    /// When your bank last synced (newest across accounts).
    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"; return f
    }()
    var lastBankSync: Date? {
        let f = Self.stamp
        return (state?.ebAccounts ?? []).compactMap { $0.lastSync.flatMap { f.date(from: String($0.prefix(19))) } }.max()
    }

    /// Pull down on the Overview: on iPhone, first pull new transactions from your bank, then redraw.
    func pullToRefresh() async {
        #if os(iOS)
        if let accounts = state?.ebAccounts, !accounts.isEmpty, state?.ebConfigured == true {
            guard online else { message = OfflineError.text; await refresh(); return }
            isSyncing = true   // the sync icon spins while Aeonic talks to your bank
            defer { isSyncing = false }
            do {
                let r: SyncResult = try await shielded { try await self.api.send("POST", "api/sync") }
                // Nothing new needs no message: the logo and the "synced" line already say it worked.
                if let e = r.errors.first { message = e }
                else if r.added > 0 { message = "\(r.added) new transaction\(r.added == 1 ? "" : "s") from your bank" }
            } catch { message = error.localizedDescription }
            await postAlerts()
        }
        #endif
        await refresh()
    }

    // MARK: Loading

    func refresh() async {
        guard isPaired else { return }
        if state == nil { isLoading = true }        // every change here redraws the screens, so only when it shows
        defer { if isLoading { isLoading = false } }
        do {
            #if os(iOS)
            // The phone keeps its own data: no weekly plan on screen and nothing to keep for offline.
            let fresh: AppState = try await api.get("api/state", query: ["month": month])
            state = fresh; lastUpdated = Date()
            if isOffline { isOffline = false }
            if let engine { Task { await WidgetBridge.update(engine); if await engine.groupsWaiting { await syncGroups() } } }    // friends get your change
            #else
            let stateData = try await api.raw("GET", "api/state", query: ["month": month])
            let planData = try await api.raw("GET", "api/plan")
            state = try AeonicAPI.decode(stateData)
            plan = try AeonicAPI.decode(planData)
            currentReport = try? await api.get("api/reports/current")
            lastUpdated = Date()
            isOffline = false
            if month == Self.monthString(Date()) { saveCache(state: stateData, plan: planData) }
            #endif
        } catch {
            isOffline = true
            if state == nil { loadCache() }
            message = error.localizedDescription
        }
    }

    func shiftMonth(_ delta: Int) async {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"
        guard let d = f.date(from: month), let n = Calendar.current.date(byAdding: .month, value: delta, to: d) else { return }
        month = f.string(from: n)
        await refresh()
    }

    // MARK: Actions

    func perform(_ success: String? = nil, _ work: () async throws -> Void) async {
        do {
            try await work()
            if let success { message = success }
            await refresh()
        } catch {
            message = error.localizedDescription
        }
    }

    func logCash(amount: Double, description: String) async {
        await perform("Logged \(Money.format(amount)) cash") {
            let _: OK = try await api.send("POST", "api/transactions", body: [
                "description": description.isEmpty ? "Cash" : description, "amount": amount,
                "type": "out", "paid": "cash", "date": Self.dayString(Date())])
        }
    }

    func addTransaction(description: String, amount: Double, date: Date, moneyIn: Bool, cash: Bool, category: String?) async {
        await perform("Added \(description)") {
            var body: [String: Any] = ["description": description, "amount": amount, "date": Self.dayString(date),
                                       "type": moneyIn ? "in" : "out", "paid": cash ? "cash" : "card"]
            if let category { body["category"] = category }
            let _: OK = try await api.send("POST", "api/transactions", body: body)
        }
    }

    func setCategory(_ tx: Transaction, to category: String) async {
        await perform { let _: OK = try await api.send("PATCH", "api/transactions/\(tx.id)", body: ["category": category]) }
    }

    func setStore(_ tx: Transaction, to store: String) async {
        await perform("Store changed to \(store)") { let _: OK = try await api.send("PATCH", "api/transactions/\(tx.id)", body: ["store": store]) }
    }

    func setStoreCategory(_ merchant: String, to category: String) async {
        await perform("Every purchase at \(merchant) now counts as \(state?.label(for: category) ?? category)") {
            let _: OK = try await api.send("POST", "api/stores/rule", body: ["merchant": merchant, "category": category])
        }
    }

    /// Your own monthly budget per category. "Left this month" is the total of needs + wants minus spending.
    func saveBudgets(_ budgets: [String: Double]) async {
        await perform("Budget saved") {
            let _: OK = try await api.send("PUT", "api/budgets", body: budgets.mapValues { $0 as Any })
        }
    }

    func setCashOnHand(_ amount: Double) async {
        await perform("Wallet set to \(Money.format(amount))") {
            let _: OK = try await api.send("POST", "api/cash/on_hand", body: ["amount": amount])
        }
    }

    func syncBank() async {
        #if os(iOS)
        guard online else { message = OfflineError.text; return }
        #endif
        isSyncing = true
        defer { isSyncing = false }
        await perform {
            let r: SyncResult = try await api.send("POST", "api/sync")
            message = r.errors.first ?? "Synced: \(r.added) new transactions"
        }
    }

    static func dayString(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }

    // MARK: Offline cache (so the iPhone shows your last numbers away from home)

    private var cacheDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Sprout", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func saveCache(state: Data, plan: Data) {
        try? state.write(to: cacheDir.appendingPathComponent("state.json"), options: [.atomic, .completeFileProtection])
        try? plan.write(to: cacheDir.appendingPathComponent("plan.json"), options: [.atomic, .completeFileProtection])
        UserDefaults.standard.set(Date(), forKey: "cacheDate")
    }

    private func loadCache() {
        if let d = try? Data(contentsOf: cacheDir.appendingPathComponent("state.json")) { state = try? AeonicAPI.decode(d) }
        if let d = try? Data(contentsOf: cacheDir.appendingPathComponent("plan.json")) { plan = try? AeonicAPI.decode(d) }
        lastUpdated = UserDefaults.standard.object(forKey: "cacheDate") as? Date
    }
}
