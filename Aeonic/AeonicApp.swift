import SwiftUI
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

@main
struct AeonicApp: App {
    @StateObject private var model = AppModel()
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    #endif
    #if os(macOS)
    @StateObject private var backend = Backend()
    #endif

    #if os(iOS)
    init() { UIRefreshControl.appearance().tintColor = .clear }      // the logo takes its place (see LogoRefresh)
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("Aeonic", id: "main") {
            // Same interface as the website, running inside the app.
            MacWebRoot()
                .environmentObject(model)
                .environmentObject(backend)
                .overlay(alignment: .bottom) { Toast().environmentObject(model) }
                .frame(minWidth: 900, minHeight: 620)
                .task {
                    await backend.start()
                    await model.refresh()
                    WeeklyReminder.schedule()
                }
        }
        .defaultSize(width: 1200, height: 860)
        .windowToolbarStyle(.unifiedCompact)
        Settings {
            TabView {
                MacSettingsView().tabItem { Label("General", systemImage: "gearshape") }
                PairingView().tabItem { Label("iPhone", systemImage: "iphone") }
            }
            .environmentObject(model)
            .environmentObject(backend)
            .frame(width: 560, height: 480)
        }
        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: "triangle")
        }
        .menuBarExtraStyle(.window)
        #else
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await model.launch(); WeeklyReminder.schedule(); Notifications.scheduleRecapReminder() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: AppRouter.shared.iconMessage = false; AppRouter.shared.justUnlocked = false; model.cameBack(); Task { await model.openedSync(); model.checkRecap() }
            case .background:
                AppRouter.shared.iconMessage = false
                AppRouter.shared.justUnlocked = false
                model.wentAway()
                Task { try? await model.shielded { await model.engine?.keepCopy(); await CloudBackup.shared.backUp(engine: model.engine); await GoogleDrive.shared.save(engine: model.engine); await GoogleSync.shared.save(engine: model.engine) } }   // a fresh copy whenever you leave
                BackgroundSync.schedule()
                if Prefs.on(Prefs.faceID) { AppRouter.shared.locked = true; FaceGate.shared.reset() }  // locks again whenever you leave the app
            default: break
            }
        }
        .backgroundTask(.appRefresh(BackgroundSync.id)) {
            BackgroundSync.schedule()
            await model.syncIfDue()
        }
        #endif
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case overview, transactions, stores, reports, banks, phone, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: "Overview"
        case .transactions: "Transactions"
        case .stores: "Stores"
        case .reports: "Weekly reports"
        case .banks: "Banks"
        case .phone: "iPhone"
        case .settings: "Settings"
        }
    }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .transactions: "list.bullet"
        case .stores: "storefront"
        case .reports: "calendar"
        case .banks: "building.columns"
        case .phone: "iphone"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: Pane? = .overview
    @State private var splash = true
    @State private var built = false        // the tabs are built once the launch drawing is under way
    @AppStorage(Appearance.key) private var appearance = Appearance.dark.rawValue  // mostly dark by default
    @AppStorage(Palette.key, store: Palette.store) private var palette = ""      // another scheme redraws every tab
    #if os(iOS)
    @ObservedObject private var router = AppRouter.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false
    #endif

    var body: some View {
        content
            .tint(Theme.accent)
            .scrollIndicators(.never)       // no scroll bars on any screen
            .toggleStyle(SwitchToggleStyle(tint: Theme.accent))
            .transaction { if CalmAnimations.never { $0.animation = nil; $0.disablesAnimations = true } }
            .preferredColorScheme((Appearance(rawValue: appearance) ?? .dark).scheme)
            .overlay(alignment: .bottom) { Toast().animation(Motion.spring, value: model.message) }
    }

    #if os(iOS)
    private var shield: Shield.Cover {
        if splash || !model.isPaired { return .none }
        if router.locked && Prefs.on(Prefs.faceID) { return .lock }
        return scenePhase == .active || (scenePhase == .inactive && (router.iconMessage || router.justUnlocked)) ? .none : .privacy
    }
    #endif

    #if os(iOS)
    /// Nothing covers the app any more. Numbers start counting a moment later, so they don't finish behind the lock.
    private var uncovered: Bool {
        !splash && !(router.locked && Prefs.on(Prefs.faceID)) && (scenePhase == .active || router.justUnlocked)
    }
    private func lookAgain() async {
        if uncovered {
            guard !visible else { return }
            try? await Task.sleep(for: .seconds(0.15))
            if !Task.isCancelled { visible = true }
        } else if splash || (router.locked && Prefs.on(Prefs.faceID)) { visible = false }     // a pulled-down Notification Centre changes nothing
    }
    #endif

    private func endSplash() {
        guard splash else { return }
        built = true
        // Behind the lock there's nothing to fade: it shows the same logo in the same place.
        #if os(iOS)
        if router.locked && Prefs.on(Prefs.faceID) && model.isPaired {
            // Face ID already knew you while the logo was being drawn: straight in, no lock screen.
            if FaceGate.shared.state == .passed, AppPasscode.isSet || UserDefaults.standard.bool(forKey: AppPasscode.skipped) {
                FaceGate.shared.reset()
                AppPasscode.fails = 0
                router.opening = false
                router.justUnlocked = UIApplication.shared.applicationState != .active
                router.locked = false
            } else { splash = false; model.launchShown(); return }
        }
        #endif
        withAnimation(.easeOut(duration: 0.3)) { splash = false }
        #if os(iOS)
        model.launchShown()
        #endif
    }

    @ViewBuilder var content: some View {
        #if os(macOS)
        NavigationSplitView {
            List(selection: $selection) {
                HStack(spacing: 8) {
                    AeonicLogo().frame(width: 22, height: 22)
                    AeonicWordmark(height: 13)
                }
                .padding(.bottom, 6)
                .selectionDisabled()
                ForEach(Pane.allCases) { s in Label(s.title, systemImage: s.icon).tag(s) }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            NavigationStack { detail(for: selection ?? .overview) }
                .toolbar {
                    ToolbarItemGroup {
                        Button { Task { await model.shiftMonth(-1) } } label: { Image(systemName: "chevron.left") }
                        Text(Dates.month(model.month)).font(.headline).frame(minWidth: 130)
                        Button { Task { await model.shiftMonth(1) } } label: { Image(systemName: "chevron.right") }
                        Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    }
                }
        }
        #else
        if !model.isPaired {
            ZStack {
                Theme.bg.ignoresSafeArea()
                if !splash { WelcomeView() }
                if splash { SplashView { endSplash() }.transition(.asymmetric(insertion: .identity, removal: .opacity)).zIndex(1).onAppear { SystemTint.apply() } }
            }
            .task { try? await Task.sleep(for: .seconds(4)); endSplash() }
            // An invite opened before you're set up waits until you are.
            .onOpenURL { if $0.scheme == "aeonic", $0.host() == "join" { router.invite = .init(link: $0.absoluteString) } }
        } else {
            ZStack {
            Theme.bg.ignoresSafeArea()
            if built { TabView(selection: $router.tab) {
                Tab("Overview", systemImage: "square.grid.2x2", value: AppRouter.Tab.overview) { NavigationStack { OverviewView() }.background(TabTopSpace()).calmScreen("overview").id("\(model.freshStart) \(palette)") }
                Tab("Transactions", systemImage: "list.bullet.rectangle", value: AppRouter.Tab.transactions) { NavigationStack { TransactionsTab() }.calmScreen("transactions").id("\(model.freshStart) \(palette)") }
                Tab("Budget", systemImage: "chart.pie", value: AppRouter.Tab.budget) { NavigationStack { BudgetTab() }.calmScreen("budget").id("\(model.freshStart) \(palette)") }
                Tab("Groups", systemImage: "person.2", value: AppRouter.Tab.groups) { NavigationStack { GroupsPage() }.calmScreen("groups").id("\(model.freshStart) \(palette)") }
                Tab("Cash", systemImage: "banknote", value: AppRouter.Tab.cash) { NavigationStack { CashView() }.calmScreen("cash").id("\(model.freshStart) \(palette)") }
            }
            .environment(\.revealed, visible)
            .tabBarMinimizeBehavior(.never)          // the bar stays put while you scroll
            }
            if splash {
                SplashView { endSplash() }
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .zIndex(1)
                    .onChange(of: scenePhase, initial: true) { _, p in
                        // Face ID looks while the logo draws, so the two take no longer than one.
                        if p == .active, splash, router.locked, Prefs.on(Prefs.faceID), FaceGate.shared.state == .idle { FaceGate.shared.ask() }
                    }
                    .onAppear { SystemTint.apply() }
                    .task { Dictation.shared.names = { ((try? await model.api.get("api/store_names")) as [StoreName]? ?? []).map(\.name) } }
                    .task { try? await Task.sleep(for: .seconds(0.08)); built = true }
            }
            }
            // The lock sits in its own window, so it also covers open sheets and the recap.
            .task(id: "\(uncovered) \(splash) \(router.locked)") { await lookAgain() }
            .task(id: scenePhase == .active) { if scenePhase == .active { await GroupSync.shared.run(model) } }      // what friends add shows up while you're here
            .onChange(of: shield, initial: true) { _, s in Shield.shared.show(s) }
            .animation(Motion.spring, value: router.locked)
            // Nothing opens over the launch screen: by the time it ends, the lock is up.
            .sheet(isPresented: Binding(get: { router.quickCash && !splash }, set: { router.quickCash = $0 })) { QuickCashSheet() }
            .fullScreenCover(item: Binding(get: { splash ? nil : router.recapMonth.map(RecapMonth.init) },
                                           set: { router.recapMonth = $0?.id })) { m in RecapView(month: m.id) }
            .sheet(item: Binding(get: { splash || (router.locked && Prefs.on(Prefs.faceID)) ? nil : router.invite }, set: { router.invite = $0 })) { i in
                JoinSheet(link: i.link) { router.open(group: $0) }
            }
            // Not part of a tab, so it stays as it is while you leave to copy a password or choose other colours.
            .sheet(isPresented: Binding(get: { router.settings && !splash }, set: { router.settings = $0 })) {
                NavigationStack { PhoneSettingsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { router.settings = false } } } }
                    .calmScreen("settings").tint(Theme.accent).modifier(SheetAppearance())
                    .overlay(alignment: .bottom) { Toast().animation(Motion.spring, value: model.message) }
            }
            .onChange(of: "\(router.quickCash) \(router.recapMonth ?? "") \(router.invite?.id ?? "")") { _, _ in if router.quickCash || router.recapMonth != nil || router.invite != nil { router.settings = false } }
            .onDisappear { router.settings = false }
            .onOpenURL { if $0.scheme == "aeonic", $0.host() == "join" { router.invite = .init(link: $0.absoluteString) } }
            .task {
                try? await Task.sleep(for: .seconds(4))   // the launch animation ends it; this is only a safety net
                endSplash()
            }
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder func detail(for s: Pane) -> some View {
        switch s {
        case .overview: OverviewView()
        case .transactions: TransactionsView()
        case .stores: StoresView()
        case .reports: ReportsView()
        case .banks: BanksView()
        case .phone: PairingView()
        case .settings: MacSettingsView()
        }
    }
    #endif
}

/// Short confirmation or error at the bottom of the window.
struct Toast: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let m = model.message {
            Text(m)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 16).padding(.vertical, 11)
                #if os(iOS)
                .glassEffect(.regular, in: Capsule())
                #else
                .background(.regularMaterial, in: Capsule())
                #endif
                .padding(.horizontal, 16)
                .padding(.bottom, 90)
                .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.85)))
                .task(id: m) {
                    try? await Task.sleep(for: .seconds(max(4, Double(m.count) / 12)))       // long ones need more time to read
                    if model.message == m { withAnimation { model.message = nil } }
                }
        }
    }
}

/// A Monday-morning nudge to look at last week's report.
enum WeeklyReminder {
    static func schedule() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Your week in Aeonic"
            content.body = "See how last week went and where your money is going this week."
            var when = DateComponents()
            when.weekday = 2  // Monday
            when.hour = 9
            let trigger = UNCalendarNotificationTrigger(dateMatching: when, repeats: true)
            center.add(UNNotificationRequest(identifier: "sprout.weekly", content: content, trigger: trigger))
        }
    }
}

#if os(iOS)
/// Asks iOS for a little background time about every 6 hours to pull new bank transactions.
/// iOS decides when (it favours times you usually open the app and when the phone is charging).
enum BackgroundSync {
    static let id = (Bundle.main.bundleIdentifier ?? "local.sprout.public") + ".refresh"
    static func schedule() {
        let req = BGAppRefreshTaskRequest(identifier: id)
        // Every 6 hours for your bank; every hour when friends can add bills to your groups.
        req.earliestBeginDate = Date(timeIntervalSinceNow: UserDefaults.standard.bool(forKey: "groupsShared") ? 3600 : 6 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }
}
#endif

/// The Parallax mark: three rounded layers that start stacked and slide apart at different speeds,
/// the way near and far things move in a parallax scroll.
struct ParallaxMark: View {
    var spread: CGFloat = 1          // 0 = stacked, 1 = fully apart
    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            let side = s * 0.62, step = s * 0.19, r = s * 0.17
            ZStack {
                ForEach(0..<3) { i in
                    let depth = CGFloat(i - 1)                  // -1 far, 0 middle, 1 near
                    RoundedRectangle(cornerRadius: r, style: .continuous)
                        .fill(Color.primary.opacity([0.22, 0.5, 1][i]))
                        .frame(width: side, height: side)
                        .offset(x: depth * step * spread, y: -depth * step * spread)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The Parallax mark and wordmark, shown along the bottom of the launch screen.
struct ParallaxCredit: View {
    var moves = true            // false: simply there
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var spread: CGFloat = 0

    var body: some View {
        HStack(spacing: 9) {
            ParallaxMark(spread: moves ? spread : 1).frame(width: 24, height: 24)
            Text("Parallax")
                .font(.system(size: 19, weight: .semibold))
                .tracking(1.4)
        }
        .opacity(shown || !moves ? 1 : 0)
        .offset(y: shown || !moves ? 0 : 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Parallax")
        .onAppear {
            if reduceMotion || !moves { shown = true; spread = 1; return }
            withAnimation(.easeOut(duration: 0.5).delay(0.2)) { shown = true }
            withAnimation(.spring(response: 0.7, dampingFraction: 0.7).delay(0.35)) { spread = 1 }
        }
    }
}

#if os(iOS)
struct RecapMonth: Identifiable { let id: String }
#endif

#if os(iOS)
/// An open sheet doesn't follow when you switch between light and dark, so this one is told directly.
private struct SheetAppearance: ViewModifier {
    @AppStorage("appearance") private var appearance = Appearance.dark.rawValue
    private var phone: ColorScheme { (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.traitCollection.userInterfaceStyle == .light ? .light : .dark }
    func body(content: Content) -> some View { content.preferredColorScheme((Appearance(rawValue: appearance) ?? .dark).scheme ?? phone) }
}
#endif
