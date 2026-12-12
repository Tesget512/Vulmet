import AppKit
import VulmetKit
import SwiftUI

struct VulmetMenuBarView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @ObservedObject var hudManager: PerformanceHUDManager
    @ObservedObject var sessionStatus: SessionStatusStore
    @EnvironmentObject private var l10n: L10n
    @Environment(\.openWindow) private var openWindow

    private var snapshot: MenuBarSnapshot {
        var inputs: [MenuBarItemInput] = store.items.map { item in
            MenuBarItemInput(
                id: item.id,
                title: item.title,
                isFavorite: item.isFavorite,
                lastLaunchedAt: item.lastLaunchedAt,
                isRunning: sessionStatus.isItemRunning(item.id)
            )
        }
        // Include running temporary commands or managed Steam client if active.
        let knownIDs = Set(inputs.map(\.id))
        for session in service.sessionLogStore.appSessions.values where session.isRunning && !knownIDs.contains(session.id) {
            inputs.append(MenuBarItemInput(
                id: session.id,
                title: session.title,
                isFavorite: false,
                lastLaunchedAt: session.startedAt,
                isRunning: true
            ))
        }
        return MenuBarStateBuilder.buildSnapshot(
            items: inputs,
            hudMode: hudManager.globalMode,
            recentLimit: 5
        )
    }

    var body: some View {
        let snap = snapshot

        if case let .updateAvailable(_, latest, _, _, _, _, _, _) = service.appUpdateStatus {
            Button {
                service.requestedSettingsSection = .general
                service.requestedTab = .settings
                bringMainWindowToFront()
            } label: {
                Label(
                    l10n.t("发现新版本 \(latest)…", "Update Available: \(latest)…"),
                    systemImage: "arrow.down.circle.fill"
                )
            }
            Divider()
        }

        if !snap.runningItems.isEmpty {
            Section(l10n.t("运行中 (\(snap.runningItems.count))", "Running (\(snap.runningItems.count))")) {
                ForEach(snap.runningItems) { entry in
                    Button {
                        stopRunningEntry(entry)
                    } label: {
                        Label(
                            MenuBarStateBuilder.truncateMenuTitle(
                                l10n.t("停止 \(entry.displayTitle)", "Stop \(entry.displayTitle)"),
                                maxLength: 30
                            ),
                            systemImage: "stop.circle.fill"
                        )
                    }
                }
            }
            Divider()
        }

        Section(l10n.t("最近游玩", "Recently Played")) {
            if snap.recentItems.isEmpty {
                Text(l10n.t("暂无主页条目", "No Home Items"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(snap.recentItems) { entry in
                    Button {
                        launchEntry(entry)
                    } label: {
                        Label(entry.displayTitle, systemImage: entry.isFavorite ? "star.fill" : "play.fill")
                    }
                }
            }
        }

        Divider()

        Menu(l10n.t("性能浮层：\(hudManager.globalMode.title(l10n))", "HUD: \(hudManager.globalMode.title(l10n))")) {
            ForEach(HUDDisplayMode.allCases) { mode in
                Button {
                    hudManager.globalMode = mode
                } label: {
                    if hudManager.globalMode == mode {
                        Label(mode.title(l10n), systemImage: "checkmark")
                    } else {
                        Text(mode.title(l10n))
                    }
                }
            }
        }

        Divider()

        Button {
            bringMainWindowToFront()
        } label: {
            Label(l10n.t("显示 Vulmet 主窗口", "Show Vulmet Window"), systemImage: "macwindow")
        }

        Button(role: .destructive) {
            NSApplication.shared.terminate(nil)
        } label: {
            Label(l10n.t("退出 Vulmet", "Quit Vulmet"), systemImage: "power")
        }
    }

    private func launchEntry(_ entry: MenuBarItemEntry) {
        guard let item = store.items.first(where: { $0.id == entry.id }) else { return }
        if item.isManagedSteamClient {
            Task {
                _ = await service.launchManagedSteam(language: l10n.language.steamLanguage)
            }
        } else {
            service.launchLibraryItem(item, store: store, steamLanguage: l10n.language.steamLanguage)
        }
    }

    private func stopRunningEntry(_ entry: MenuBarItemEntry) {
        if let item = store.items.first(where: { $0.id == entry.id }) {
            Task { await service.forceStopLibraryItem(item) }
        } else if let proc = service.sessionProcesses[entry.id] {
            proc.terminate()
        }
    }

    private func bringMainWindowToFront() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let existing = NSApplication.shared.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        if let minimized = NSApplication.shared.windows.first(where: { $0.canBecomeMain && $0.isMiniaturized }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
            return
        }
        openWindow(id: "main")
    }
}
