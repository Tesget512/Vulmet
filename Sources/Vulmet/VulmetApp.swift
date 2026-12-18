import AppKit
import os.signpost
import VulmetKit
import QuartzCore
import SwiftUI

final class DeckContainerNSView: NSView {
    override var isFlipped: Bool { true }
}

/// AppKit-backed lazy route deck that mounts each visited route once inside an isolated
/// `NSHostingView` (`sizingOptions = []`) and switches via `NSView.isHidden`.
/// Eliminates SwiftUI tree teardown/rebuild, cross-tab Environment invalidation,
/// AutoLayout constraint churn, and hidden-tab AX/focus/hit-testing leakage.
struct AppKitRouteDeck<Route: Hashable, Content: View>: NSViewRepresentable {
    let activeRoute: Route
    var parentIsActive: Bool = true
    let l10n: L10n
    let makeContent: (Route) -> Content

    final class Coordinator {
        var hostingViews: [Route: NSHostingView<AnyView>] = [:]
        var activities: [Route: RouteActivityController] = [:]
        var desiredActive: [Route: Bool] = [:]
        var pendingActivityFlush: Bool = false
        var isDismantled: Bool = false
        var currentActiveRoute: Route?
        var currentParentIsActive: Bool = true
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> DeckContainerNSView {
        let container = DeckContainerNSView(frame: .zero)
        mountIfNeeded(route: activeRoute, in: container, coordinator: context.coordinator)
        updateVisibility(
            activeRoute: activeRoute,
            parentIsActive: parentIsActive,
            in: container,
            coordinator: context.coordinator
        )
        return container
    }

    func updateNSView(_ container: DeckContainerNSView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.currentActiveRoute != activeRoute
            || coordinator.currentParentIsActive != parentIsActive
            || coordinator.hostingViews[activeRoute] == nil else {
            return
        }
        mountIfNeeded(route: activeRoute, in: container, coordinator: coordinator)
        updateVisibility(
            activeRoute: activeRoute,
            parentIsActive: parentIsActive,
            in: container,
            coordinator: coordinator
        )
    }

    static func dismantleNSView(_ container: DeckContainerNSView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.desiredActive.removeAll()
        let activities = Array(coordinator.activities.values)
        for host in coordinator.hostingViews.values {
            host.removeFromSuperview()
        }
        coordinator.activities.removeAll()
        coordinator.hostingViews.removeAll()
        coordinator.currentActiveRoute = nil
        DispatchQueue.main.async {
            for activity in activities {
                activity.setActive(false)
            }
        }
    }

    private func mountIfNeeded(
        route: Route,
        in container: DeckContainerNSView,
        coordinator: Coordinator
    ) {
        guard coordinator.hostingViews[route] == nil else { return }
        let activity = RouteActivityController(isActive: parentIsActive && route == activeRoute)
        let rootView = AnyView(
            makeContent(route)
                .environmentObject(l10n)
                .environment(\.routeActivity, activity)
        )
        let host = NSHostingView(rootView: rootView)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        coordinator.activities[route] = activity
        coordinator.hostingViews[route] = host
    }

    private func updateVisibility(
        activeRoute: Route,
        parentIsActive: Bool,
        in container: DeckContainerNSView,
        coordinator: Coordinator
    ) {
        coordinator.currentActiveRoute = activeRoute
        coordinator.currentParentIsActive = parentIsActive
        var needsAsyncFlush = false
        for (route, host) in coordinator.hostingViews {
            let isRouteActive = (route == activeRoute)
            let shouldHide = !isRouteActive
            if host.isHidden != shouldHide {
                host.isHidden = shouldHide
            }
            let targetActive = parentIsActive && isRouteActive
            coordinator.desiredActive[route] = targetActive
            if let activity = coordinator.activities[route], activity.isActive != targetActive {
                needsAsyncFlush = true
            }
        }
        // Never mutate child-observed route activity synchronously inside `updateNSView`;
        // coalesce onto the next main runloop turn to prevent `AttributeGraph` re-entrancy.
        if needsAsyncFlush && !coordinator.pendingActivityFlush {
            coordinator.pendingActivityFlush = true
            DispatchQueue.main.async {
                coordinator.pendingActivityFlush = false
                guard !coordinator.isDismantled else { return }
                for (route, targetActive) in coordinator.desiredActive {
                    coordinator.activities[route]?.setActive(targetActive)
                }
            }
        }
    }
}

@MainActor
private enum RouteSwitchPerfLogger {
    private static let log = OSLog(subsystem: "org.vulmet.app", category: "PageSwitch")
    private static let logTarget: String? = {
        let env = ProcessInfo.processInfo.environment
        // Legacy compatibility: honor `PORT86_PERF_LOG` when `VULMET_PERF_LOG` is unset.
        guard let raw = (env["VULMET_PERF_LOG"] ?? env["PORT86_PERF_LOG"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw != "0",
              raw.lowercased() != "false" else {
            return nil
        }
        return raw
    }()

    static func trackSwitch(from oldRoute: AppRoute, to newRoute: AppRoute, isColdMount: Bool) {
        let signpostID = OSSignpostID(log: log)
        os_signpost(
            .begin,
            log: log,
            name: "RouteSwitch",
            signpostID: signpostID,
            "from=%{public}s to=%{public}s cold=%{public}d",
            oldRoute.rawValue,
            newRoute.rawValue,
            isColdMount ? 1 : 0
        )
        let startedAt = CFAbsoluteTimeGetCurrent()

        // Measure right after the next main-runloop display cycle commits without waiting
        // on AppKit's implicit ~350 ms sidebar selection fade animation.
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                let elapsedMs = (CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0
                os_signpost(
                    .end,
                    log: log,
                    name: "RouteSwitch",
                    signpostID: signpostID,
                    "elapsed_ms=%.2f",
                    elapsedMs
                )
                guard let target = logTarget else { return }
                let line = String(
                    format: "[VulmetPerf] route_switch from=%@ to=%@ cold=%@ elapsed_ms=%.2f\n",
                    oldRoute.rawValue,
                    newRoute.rawValue,
                    isColdMount ? "true" : "false",
                    elapsedMs
                )
                if target == "1" || target.lowercased() == "true" || target.lowercased() == "stderr" {
                    fputs(line, stderr)
                    fflush(stderr)
                } else {
                    let url = URL(fileURLWithPath: target)
                    if let data = line.data(using: .utf8) {
                        if FileManager.default.fileExists(atPath: url.path),
                           let handle = try? FileHandle(forWritingTo: url) {
                            handle.seekToEndOfFile()
                            handle.write(data)
                            try? handle.close()
                        } else {
                            try? data.write(to: url, options: .atomic)
                        }
                    }
                }
            }
        }
    }
}

@MainActor
final class OpenURLRouter {
    static let shared = OpenURLRouter()
    var buffered: [URL] = []
    var handler: (([URL]) -> Void)? {
        didSet {
            if let handler, !buffered.isEmpty {
                let items = buffered
                buffered.removeAll()
                handler(items)
            }
        }
    }

    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let handler {
            handler(urls)
        } else {
            buffered.append(contentsOf: urls)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var backendService: BackendService?
    weak var libraryStore: LibraryStore?
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        libraryStore?.flushPendingSave()
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        OpenURLRouter.shared.receive(urls)
        _ = ensureMainWindowVisible(in: sender)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        return !ensureMainWindowVisible(in: sender)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        let menuBarEnabled = AppTerminationPolicy.isMenuBarEnabled()
        let hasActiveOperations: Bool
        let hasActiveDownloads: Bool
        let hasRunningSessions: Bool
        if let service = backendService {
            hasActiveOperations = !service.operations.active.isEmpty
                || service.hasActiveOperation
                || service.isInstallingApp
                || service.isSteamBusy
                || service.installerProcess != nil
            hasActiveDownloads = service.isDownloadingEngine
                || service.isInstallingLayer
                || service.activeDownloadTask != nil
                || service.activeDownloadOperationID != nil
            hasRunningSessions = service.sessionLogStore.hasRunningSessions
                || service.sessionLogStore.appSessions.values.contains(where: \.isRunning)
                || !service.sessionLogStore.liveDetectedRunningItemIDs.isEmpty
                || !service.sessionProcesses.isEmpty
        } else {
            hasActiveOperations = false
            hasActiveDownloads = false
            hasRunningSessions = false
        }
        return AppTerminationPolicy.shouldTerminateAfterLastWindowClosed(
            menuBarEnabled: menuBarEnabled,
            hasActiveOperations: hasActiveOperations,
            hasActiveDownloads: hasActiveDownloads,
            hasRunningSessions: hasRunningSessions
        )
    }

    private func ensureMainWindowVisible(in app: NSApplication) -> Bool {
        app.activate(ignoringOtherApps: true)
        if let existing = app.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            existing.makeKeyAndOrderFront(nil)
            return true
        }
        if let minimized = app.windows.first(where: { $0.canBecomeMain && $0.isMiniaturized }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
            return true
        }
        if let openMainWindow {
            openMainWindow()
            return true
        }
        return false
    }
}

@main
struct VulmetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var service = BackendService()
    @StateObject private var libraryStore = LibraryStore()
    @StateObject private var l10n = L10n()
    @State private var selectedRoute: AppRoute? = {
        let env = ProcessInfo.processInfo.environment
        // Legacy compatibility: honor `PORT86_INITIAL_ROUTE` for older launch/smoke scripts.
        if let raw = (env["VULMET_INITIAL_ROUTE"] ?? env["PORT86_INITIAL_ROUTE"])?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let route = AppRoute(rawValue: raw) {
            return route
        }
        return .library
    }()
    @AppStorage(VulmetDefaults.Keys.menuBarEnabled) private var menuBarEnabled = true

    init() {
        // Migrate historical `port86.*` / `port86MenuBarEnabled` UserDefaults keys once before scenes bind.
        VulmetDefaults.migrateAllLegacyKeys()
    }

    // Deduplicate write-backs from AppKit's `NSSceneStatusItem` KVO so unchanged values
    // never trigger redundant `UserDefaults` writes or scene-graph invalidation.
    private var menuBarInsertedBinding: Binding<Bool> {
        Binding(
            get: { menuBarEnabled },
            set: { newValue in
                if menuBarEnabled != newValue {
                    menuBarEnabled = newValue
                }
            }
        )
    }

    var body: some Scene {
        WindowGroup("Vulmet", id: "main") {
            MainWindowView(
                appDelegate: appDelegate,
                service: service,
                libraryStore: libraryStore,
                selectedRoute: $selectedRoute
            )
            .environmentObject(l10n)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(l10n.t("设置…", "Settings…")) {
                    service.requestedSettingsSection = .general
                    selectedRoute = .settings
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu(l10n.t("导航", "Navigate")) {
                Button(l10n.t("主页", "Home")) {
                    selectedRoute = .library
                }
                .keyboardShortcut("1", modifiers: .command)

                Button(l10n.t("容器", "Containers")) {
                    selectedRoute = .containers
                }
                .keyboardShortcut("2", modifiers: .command)

                Button(l10n.t("设置", "Settings")) {
                    selectedRoute = .settings
                }
                .keyboardShortcut("3", modifiers: .command)

                Divider()

                Button(l10n.t("刷新全部", "Refresh All")) {
                    let extra = Array(Set(libraryStore.items.compactMap {
                        !$0.isLegacyCrossOverItem && !$0.winePrefix.isEmpty ? $0.winePrefix : nil
                    }))
                    Task { await service.refreshAll(extraPrefixes: extra) }
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button(l10n.t("切换性能监控浮层档位", "Cycle Performance HUD Mode")) {
                    service.hudManager.cycleMode()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button(l10n.t("切换性能监控浮层角落", "Cycle Performance HUD Corner")) {
                    service.hudManager.cycleCorner()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift, .option])
            }
        }

        MenuBarExtra("Vulmet", systemImage: "gamecontroller.fill", isInserted: menuBarInsertedBinding) {
            VulmetMenuBarView(
                service: service,
                store: libraryStore,
                hudManager: service.hudManager,
                sessionStatus: service.sessionLogStore.status
            )
            .environmentObject(l10n)
        }
        .menuBarExtraStyle(.menu)
    }
}

private struct MainWindowView: View {
    let appDelegate: AppDelegate
    @ObservedObject var service: BackendService
    @ObservedObject var libraryStore: LibraryStore
    @Binding var selectedRoute: AppRoute?
    @EnvironmentObject private var l10n: L10n
    @Environment(\.openWindow) private var openWindow

    @State private var routeMountState = RouteMountState<AppRoute>(initialRoute: .library)
    @StateObject private var libraryToolbar = LibraryToolbarCoordinator()
    @State private var autoLaunchTrackedItemID: UUID? = nil
    @State private var autoLaunchSawRunning: Bool = false
    @AppStorage("libraryViewMode") private var libraryViewModeRaw: String = LibraryViewMode.grid.rawValue
    @State private var settingsSection: SettingsSection = {
        let env = ProcessInfo.processInfo.environment
        // Legacy compatibility: honor `PORT86_INITIAL_SETTINGS_SECTION` when `VULMET_INITIAL_SETTINGS_SECTION` is unset.
        if let raw = (env["VULMET_INITIAL_SETTINGS_SECTION"] ?? env["PORT86_INITIAL_SETTINGS_SECTION"])?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let section = SettingsSection(rawValue: raw) {
            return section
        }
        return .general
    }()

    private var activeRoute: AppRoute {
        selectedRoute ?? .library
    }

    private var isLibraryToolbarVisible: Bool {
        activeRoute == .library
            && service.onboardingState(libraryItemCount: libraryStore.items.count) == .ready
    }

    private var libraryViewModeBinding: Binding<LibraryViewMode> {
        Binding(
            get: { LibraryViewMode(rawValue: libraryViewModeRaw) ?? .grid },
            set: { libraryViewModeRaw = $0.rawValue }
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 184, ideal: 204, max: 240)
        } detail: {
            detailArea
                .navigationTitle(routeTitle(activeRoute))
                .navigationSubtitle(routeSubtitle(activeRoute))
                .toolbar {
                    if isLibraryToolbarVisible {
                        ToolbarItemGroup(placement: .primaryAction) {
                            HStack(spacing: 5) {
                                Image(systemName: "magnifyingglass")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField(
                                    l10n.t("搜索名称、路径或容器…", "Search title, path, or container…"),
                                    text: $libraryToolbar.searchText
                                )
                                .textFieldStyle(.plain)
                                .font(.callout)
                                .frame(width: 170)
                                if !libraryToolbar.searchText.isEmpty {
                                    Button {
                                        libraryToolbar.searchText = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.75)
                            )

                            Picker(
                                l10n.t("视图模式", "View Mode"),
                                selection: libraryViewModeBinding
                            ) {
                                Image(systemName: "square.grid.2x2")
                                    .help(l10n.t("网格视图", "Grid View"))
                                    .tag(LibraryViewMode.grid)
                                Image(systemName: "list.bullet")
                                    .help(l10n.t("列表视图", "List View"))
                                    .tag(LibraryViewMode.list)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .help(l10n.t("切换视图模式", "Switch View Mode"))

                            RunningSessionsToggleButton(
                                sessionStatus: service.sessionLogStore.status,
                                showLiveLog: $libraryToolbar.showLiveLog
                            )

                            Button {
                                let extra = Array(Set(libraryStore.items.compactMap {
                                    !$0.isLegacyCrossOverItem && !$0.winePrefix.isEmpty ? $0.winePrefix : nil
                                }))
                                Task { await service.refreshAll(extraPrefixes: extra) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .disabled(service.isBusy || service.isRefreshing)
                            .help(l10n.t("刷新主页", "Refresh Home"))

                            Menu {
                                Button {
                                    service.presentRunCommand(preselectedPrefixPath: nil)
                                } label: {
                                    Label(l10n.t("运行命令…", "Run Command…"), systemImage: "play.rectangle")
                                }
                                Divider()
                                Button(l10n.t("安装 .exe / .msi", "Install .exe / .msi")) {
                                    libraryToolbar.pendingAddAction = .installExecutable
                                }
                                Button(l10n.t("导入绿色文件夹", "Link Portable Folder")) {
                                    libraryToolbar.pendingAddAction = .importFolder
                                }
                                Button(l10n.t("批量扫描导入", "Batch Scan")) {
                                    libraryToolbar.pendingAddAction = .batchScan
                                }
                                Divider()
                                if !service.prefixes.isEmpty
                                    || libraryStore.items.contains(where: \.isSteamClient)
                                    || service.steamStatus?.installed == true {
                                    Button(l10n.t("扫描 Steam 游戏…", "Scan Steam Games…")) {
                                        libraryToolbar.pendingAddAction = .scanSteamGames
                                    }
                                }
                                Button(l10n.t("安装 Steam…", "Install Steam…")) {
                                    libraryToolbar.pendingAddAction = .installSteam
                                }
                            } label: {
                                Label(l10n.t("添加", "Add"), systemImage: "plus")
                            }
                            .disabled(service.isBusy || service.isSteamBusy)
                            .help(l10n.t("添加应用或游戏", "Add App or Game"))

                            Button {
                                libraryToolbar.showInspector.toggle()
                            } label: {
                                Label(
                                    libraryToolbar.showInspector
                                        ? l10n.t("隐藏右侧详情", "Hide Inspector")
                                        : l10n.t("显示右侧详情", "Show Inspector"),
                                    systemImage: "sidebar.trailing"
                                )
                            }
                            .help(
                                libraryToolbar.showInspector
                                    ? l10n.t("隐藏右侧详情", "Hide Inspector")
                                    : l10n.t("显示右侧详情", "Show Inspector")
                            )
                        }
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 900, minHeight: 620)
        .onAppear {
            appDelegate.backendService = service
            appDelegate.libraryStore = libraryStore
            appDelegate.openMainWindow = { openWindow(id: "main") }
        }
        .task {
            appDelegate.backendService = service
            appDelegate.libraryStore = libraryStore
            appDelegate.openMainWindow = { openWindow(id: "main") }
            OpenURLRouter.shared.handler = { urls in
                service.handleIncomingURLs(urls)
            }
            service.presentNextIncomingURLIfIdle()
            let extra = Array(Set(libraryStore.items.compactMap {
                !$0.isLegacyCrossOverItem && !$0.winePrefix.isEmpty ? $0.winePrefix : nil
            }))
            await service.refreshAll(extraPrefixes: extra)
            LiveProcessSyncService.shared.startMonitoring(service: service, store: libraryStore)
            service.scheduleAutomaticUpdateCheckIfNeeded()
            service.scheduleAutomaticComponentUpdateCheckIfNeeded()
            let launchEnv = ProcessInfo.processInfo.environment
            if let rawTarget = launchEnv["VULMET_AUTOLAUNCH_TARGET"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !rawTarget.isEmpty {
                let lowerTarget = rawTarget.lowercased()
                let resolvedItem: LibraryItem?
                if lowerTarget == "steam" {
                    resolvedItem = libraryStore.items.first(where: {
                        !$0.isLegacyCrossOverItem
                            && ($0.isManagedSteamClient || ($0.isSteamClient && $0.resolvedSteamAppID.isEmpty)
                                || (!$0.isSteamGame && SteamCompat.isSteamExecutable($0.exePath)))
                    })
                } else {
                    resolvedItem = libraryStore.items.first(where: {
                        !$0.isLegacyCrossOverItem && $0.id.uuidString.caseInsensitiveCompare(rawTarget) == .orderedSame
                    }) ?? libraryStore.items.first(where: {
                        !$0.isLegacyCrossOverItem && !$0.resolvedSteamAppID.isEmpty
                            && $0.resolvedSteamAppID.caseInsensitiveCompare(rawTarget) == .orderedSame
                    }) ?? libraryStore.items.first(where: {
                        !$0.isLegacyCrossOverItem && !$0.resolvedProductID.isEmpty
                            && $0.resolvedProductID.caseInsensitiveCompare(rawTarget) == .orderedSame
                    }) ?? libraryStore.items.first(where: {
                        !$0.isLegacyCrossOverItem && $0.title.caseInsensitiveCompare(rawTarget) == .orderedSame
                    }) ?? {
                        let subs = libraryStore.items.filter {
                            !$0.isLegacyCrossOverItem && $0.title.localizedCaseInsensitiveContains(rawTarget)
                        }
                        return subs.count == 1 ? subs[0] : nil
                    }()
                }
                if let resolvedItem {
                    autoLaunchTrackedItemID = resolvedItem.id
                    service.launchLibraryItem(resolvedItem, store: libraryStore)
                } else if lowerTarget == "steam" {
                    _ = await service.launchManagedSteam()
                }
            } else if launchEnv["VULMET_AUTOLAUNCH_STEAM"] == "1" {
                if let steamItem = libraryStore.items.first(where: {
                    !$0.isLegacyCrossOverItem
                        && ($0.isManagedSteamClient || ($0.isSteamClient && $0.resolvedSteamAppID.isEmpty)
                            || (!$0.isSteamGame && SteamCompat.isSteamExecutable($0.exePath)))
                }) {
                    autoLaunchTrackedItemID = steamItem.id
                    service.launchLibraryItem(steamItem, store: libraryStore)
                } else {
                    _ = await service.launchManagedSteam()
                }
            }
        }
        .onChange(of: service.sessionLogStore.status.runningItemIDs) { _, runningIDs in
            guard ProcessInfo.processInfo.environment["VULMET_AUTO_QUIT_ON_EXIT"] == "1",
                  let trackedID = autoLaunchTrackedItemID else {
                return
            }
            if runningIDs.contains(trackedID) {
                autoLaunchSawRunning = true
            } else if autoLaunchSawRunning {
                autoLaunchTrackedItemID = nil
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .onChange(of: activeRoute) { oldRoute, newRoute in
            guard oldRoute != newRoute else { return }
            let isColdMount = routeMountState.select(newRoute)
            RouteSwitchPerfLogger.trackSwitch(from: oldRoute, to: newRoute, isColdMount: isColdMount)
        }
        .onChange(of: service.requestedSettingsSection) { _, requested in
            guard let requested else { return }
            settingsSection = requested
            service.requestedSettingsSection = nil
        }
        .onChange(of: service.requestedTab) { _, nextTab in
            guard let nextTab else { return }
            if let requested = service.requestedSettingsSection {
                settingsSection = requested
                service.requestedSettingsSection = nil
            }
            selectedRoute = switch nextTab {
            case .library: .library
            case .containers: .containers
            case .settings, .cache, .doctor: .settings
            }
            service.requestedTab = nil
        }
        .sheet(item: $service.pendingRunCommandRequest) { req in
            RunCommandSheet(service: service, store: libraryStore, request: req)
                .environmentObject(l10n)
        }
        .sheet(item: $service.pendingIncomingFileRequest, onDismiss: {
            service.presentNextIncomingURLIfIdle()
        }) { req in
            IncomingFileActionSheet(service: service, store: libraryStore, request: req)
                .environmentObject(l10n)
        }
        .sheet(item: $service.pendingInstallRequest, onDismiss: {
            service.presentNextIncomingURLIfIdle()
        }) { req in
            InstallExecutableSheet(
                service: service,
                store: libraryStore,
                initialURL: req.initialURL,
                preferredPrefixPath: req.preselectedPrefixPath
            )
            .environmentObject(l10n)
        }
        .sheet(
            isPresented: Binding(
                get: { service.pendingIncomingFolderURL != nil },
                set: { presented in
                    if !presented {
                        service.pendingIncomingFolderURL = nil
                    }
                }
            ),
            onDismiss: {
                service.presentNextIncomingURLIfIdle()
            }
        ) {
            ImportFolderSheet(
                service: service,
                store: libraryStore,
                initialFolder: service.pendingIncomingFolderURL
            )
            .environmentObject(l10n)
        }
    }

    private var sidebar: some View {
        List(selection: $selectedRoute) {
            ForEach(AppRoute.allCases) { route in
                SidebarRouteRow(
                    route: route,
                    title: routeTitle(route),
                    updateBadgeCount: route == .settings ? service.totalAvailableUpdateCount : 0,
                    sessionStatus: service.sessionLogStore.status
                )
                .tag(route)
            }
        }
        .listStyle(.sidebar)
    }

    private var detailArea: some View {
        VStack(spacing: 0) {
            if let err = service.lastError, !err.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        service.lastError = nil
                    } label: {
                        Text(l10n.t("关闭", "Dismiss"))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10), ignoresSafeAreaEdges: [])
                .background(.bar, ignoresSafeAreaEdges: [])
                .zIndex(1)
                Divider()
            }

            if !service.isComponentUpdateBannerDismissed {
                ComponentUpdateBannerView(service: service)
                    .zIndex(1)
                Divider()
            }

            OperationCenterView(
                center: service.operations,
                onCancel: service.cancelOperation
            )

            DetailRouteDeckView(
                service: service,
                libraryStore: libraryStore,
                activeRoute: activeRoute,
                l10n: l10n,
                libraryToolbar: libraryToolbar,
                settingsSection: $settingsSection
            )
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func routeTitle(_ route: AppRoute) -> String {
        switch route {
        case .library:
            l10n.t("主页", "Home")
        case .containers:
            l10n.t("容器", "Containers")
        case .settings:
            l10n.t("设置", "Settings")
        }
    }

    private func routeSubtitle(_ route: AppRoute) -> String {
        switch route {
        case .library:
            let steamPrefix = ContainerProcessMonitor.normalizePrefixPath(service.managedSteamPrefixURL.path)
            let hasSteamCard = libraryStore.items.contains { item in
                item.isManagedSteamClient
                    || (!item.isSteamGame
                        && !item.isLegacyCrossOverItem
                        && SteamCompat.isSteamExecutable(item.exePath)
                        && ContainerProcessMonitor.normalizePrefixPath(item.winePrefix) == steamPrefix)
            }
            let extraSteam = (service.steamStatus?.installed == true && !hasSteamCard) ? 1 : 0
            let count = libraryStore.items.count + extraSteam
            return l10n.t("共 \(count) 项", "\(count) items")
        case .containers:
            return l10n.t(
                "\(service.prefixes.count) 个 Wine 容器",
                "\(service.prefixes.count) Wine container(s)"
            )
        case .settings:
            return settingsSectionTitle(settingsSection)
        }
    }

    private func settingsSectionTitle(_ section: SettingsSection) -> String {
        switch section {
        case .general: l10n.t("通用", "General")
        case .engines: l10n.t("Wine 引擎", "Wine Engines")
        case .layers: l10n.t("图形转译层", "Graphics Layers")
        case .cache: l10n.t("着色器缓存", "Shader Cache")
        case .diagnostics: l10n.t("硬件诊断", "Diagnostics")
        }
    }
}

/// Lazily mounts visited top-level routes once and keeps them alive across sidebar switches
/// so switching back never tears down or rebuilds AppKit-backed view hierarchies.
private struct DetailRouteDeckView: View {
    let service: BackendService
    let libraryStore: LibraryStore
    let activeRoute: AppRoute
    let l10n: L10n
    let libraryToolbar: LibraryToolbarCoordinator
    @Binding var settingsSection: SettingsSection

    var body: some View {
        AppKitRouteDeck(activeRoute: activeRoute, l10n: l10n) { route in
            switch route {
            case .library:
                AnyView(LibraryView(service: service, store: libraryStore, toolbar: libraryToolbar))
            case .containers:
                AnyView(ContainersView(service: service, store: libraryStore))
            case .settings:
                AnyView(SettingsView(
                    service: service,
                    store: libraryStore,
                    section: $settingsSection
                ))
            }
        }
    }
}

private struct SidebarRouteRow: View {
    let route: AppRoute
    let title: String
    let updateBadgeCount: Int
    @ObservedObject var sessionStatus: SessionStatusStore

    private var badgeValue: Int {
        switch route {
        case .library:
            return sessionStatus.runningSessionCount
        case .settings:
            return updateBadgeCount
        case .containers:
            return 0
        }
    }

    var body: some View {
        Label(title, systemImage: route.systemImage)
            .badge(badgeValue)
    }
}

/// Non-intrusive top strip notifying the user when installed components have upstream updates.
/// Never grabs focus or blocks interaction; supports one-click update, skip-version, and session dismiss.
private struct ComponentUpdateBannerView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        let updates = service.availableComponentUpdates
        if let single = updates.first, updates.count == 1 {
            singleUpdateBanner(single)
        } else if updates.count > 1 {
            multiUpdateBanner(updates)
        }
    }

    private func singleUpdateBanner(_ update: ComponentUpdateItem) -> some View {
        let name = l10n.t(update.componentID.displayNameZH, update.componentID.displayNameEN)
        let isUpdatingThis = service.activeUpdatingComponentID == update.componentID
        return HStack(spacing: 8) {
            Image(systemName: "arrow.up.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text(l10n.t(
                "组件可更新：\(name) \(update.currentVersion) → \(update.latestVersion)",
                "Component update: \(name) \(update.currentVersion) → \(update.latestVersion)"
            ))
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(0)
            Spacer(minLength: 8)
            if isUpdatingThis {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    Task { _ = await service.updateComponent(update) }
                } label: {
                    Label(
                        update.canOneClickInstall
                            ? l10n.t("一键更新", "Update")
                            : l10n.t("前往发布页", "Open Release"),
                        systemImage: update.canOneClickInstall ? "arrow.down.circle" : "safari"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(service.activeUpdatingComponentID != nil || service.isInstallingLayer || service.isDownloadingEngine)
            }
            Button {
                service.navigateToComponentUpdate(update)
            } label: {
                Text(l10n.t("查看", "View"))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .fixedSize(horizontal: true, vertical: false)
            Button {
                service.skipComponentUpdate(update)
            } label: {
                Text(l10n.t("跳过此版本", "Skip Version"))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            Button {
                service.dismissComponentUpdateBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .fixedSize(horizontal: true, vertical: false)
            .help(l10n.t("关闭本次提示", "Dismiss for now"))
            .accessibilityLabel(l10n.t("关闭本次提示", "Dismiss for now"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08), ignoresSafeAreaEdges: [])
        .background(.bar, ignoresSafeAreaEdges: [])
    }

    private func multiUpdateBanner(_ updates: [ComponentUpdateItem]) -> some View {
        let names = updates.prefix(3).map { l10n.t($0.componentID.displayNameZH, $0.componentID.displayNameEN) }
        let summaryList = names.joined(separator: l10n.t("、", ", "))
        let suffix = updates.count > 3 ? l10n.t(" 等", ", …") : ""
        return HStack(spacing: 8) {
            Image(systemName: "arrow.up.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text(l10n.t(
                "发现 \(updates.count) 个已安装组件可更新（\(summaryList)\(suffix)）",
                "\(updates.count) installed component updates available (\(summaryList)\(suffix))"
            ))
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.tail)
            .layoutPriority(0)
            Spacer(minLength: 8)
            Button {
                service.navigateToPendingComponentUpdates()
            } label: {
                Text(l10n.t("查看更新", "View Updates"))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            .fixedSize(horizontal: true, vertical: false)
            Button {
                service.dismissComponentUpdateBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .fixedSize(horizontal: true, vertical: false)
            .help(l10n.t("关闭本次提示", "Dismiss for now"))
            .accessibilityLabel(l10n.t("关闭本次提示", "Dismiss for now"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08), ignoresSafeAreaEdges: [])
        .background(.bar, ignoresSafeAreaEdges: [])
    }
}
