import AppKit
import Port86Kit
import SwiftUI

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

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            OpenURLRouter.shared.receive(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct Port86App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var service = BackendService()
    @StateObject private var libraryStore = LibraryStore()
    @StateObject private var l10n = L10n()
    @State private var selectedRoute: AppRoute? = .library

    var body: some Scene {
        WindowGroup("Port86") {
            MainWindowView(
                service: service,
                libraryStore: libraryStore,
                selectedRoute: $selectedRoute
            )
            .environmentObject(l10n)
            .modifier(UnifiedWindowMaterialModifier())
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
                Button(l10n.t("游戏库", "Library")) {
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
                        $0.runnerMode == .customWine && !$0.winePrefix.isEmpty ? $0.winePrefix : nil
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
    }
}

private struct MainWindowView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var libraryStore: LibraryStore
    @Binding var selectedRoute: AppRoute?
    @EnvironmentObject private var l10n: L10n

    private var activeRoute: AppRoute {
        selectedRoute ?? .library
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 184, ideal: 204, max: 240)
        } detail: {
            detailArea
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 980, minHeight: 660)
        .task {
            OpenURLRouter.shared.handler = { urls in
                selectedRoute = .library
                service.handleIncomingURLs(urls)
            }
            let extra = Array(Set(libraryStore.items.compactMap {
                $0.runnerMode == .customWine && !$0.winePrefix.isEmpty ? $0.winePrefix : nil
            }))
            await service.refreshAll(extraPrefixes: extra)
        }
        .onChange(of: service.requestedTab) { _, nextTab in
            guard let nextTab else { return }
            selectedRoute = switch nextTab {
            case .library: .library
            case .containers: .containers
            case .settings, .cache, .doctor: .settings
            }
            service.requestedTab = nil
        }
    }

    private var sidebar: some View {
        List(selection: $selectedRoute) {
            ForEach(AppRoute.allCases) { route in
                Label(routeTitle(route), systemImage: route.systemImage)
                    .badge(route == .library && service.runningSessionCount > 0 ? service.runningSessionCount : 0)
                    .tag(route)
            }
        }
        .listStyle(.sidebar)
    }

    private var detailArea: some View {
        Group {
            switch activeRoute {
            case .library:
                LibraryView(service: service, store: libraryStore)
            case .containers:
                ContainersView(service: service, store: libraryStore)
            case .settings:
                SettingsView(service: service, store: libraryStore)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let err = service.lastError, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(l10n.t("关闭", "Dismiss")) {
                            service.lastError = nil
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.bar)
                    .overlay(Color.orange.opacity(0.10))
                    Divider()
                }

                OperationCenterView(
                    center: service.operations,
                    onCancel: service.cancelOperation
                )
            }
        }
    }

    private func routeTitle(_ route: AppRoute) -> String {
        switch route {
        case .library:
            l10n.t("游戏库", "Library")
        case .containers:
            l10n.t("容器", "Containers")
        case .settings:
            l10n.t("设置", "Settings")
        }
    }
}

private struct UnifiedWindowMaterialModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.containerBackground(.thickMaterial, for: .window)
        } else {
            content.background(.thickMaterial)
        }
    }
}
