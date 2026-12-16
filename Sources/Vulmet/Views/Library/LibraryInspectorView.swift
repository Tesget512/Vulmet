import AppKit
import VulmetKit
import SwiftUI

struct LibraryInspectorView: View {
    private struct InspectorCoverKey: Equatable {
        let path: String
        let revision: Int
    }

    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @ObservedObject private var sessionStatus: SessionStatusStore
    let item: LibraryItem?
    let onEdit: (LibraryItem) -> Void
    let onShowLog: (LibraryItem) -> Void
    let onLaunch: (LibraryItem) -> Void
    let onRequestUninstall: (LibraryItem) -> Void
    let onScanSteamGames: (LibraryItem) -> Void

    @EnvironmentObject private var l10n: L10n
    @State private var showSaveBackupsSheet = false
    @State private var autoBackupWhenOpeningSheet = false
    @State private var showPEDependencySheet = false
    @State private var saveDirs: [ContainerSaveDirectory] = []
    @State private var loadedCoverKey: InspectorCoverKey?
    @State private var loadedCoverImage: NSImage?
    @State private var displayMetrics: HostDisplayMetrics = HostDisplayMetrics.currentMainScreen()

    init(
        service: BackendService,
        store: LibraryStore,
        item: LibraryItem?,
        onEdit: @escaping (LibraryItem) -> Void,
        onShowLog: @escaping (LibraryItem) -> Void,
        onLaunch: @escaping (LibraryItem) -> Void,
        onRequestUninstall: @escaping (LibraryItem) -> Void,
        onScanSteamGames: @escaping (LibraryItem) -> Void
    ) {
        self.service = service
        self.store = store
        self._sessionStatus = ObservedObject(wrappedValue: service.sessionLogStore.status)
        self.item = item
        self.onEdit = onEdit
        self.onShowLog = onShowLog
        self.onLaunch = onLaunch
        self.onRequestUninstall = onRequestUninstall
        self.onScanSteamGames = onScanSteamGames
    }

    var body: some View {
        if let item {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerSection(item)
                    Divider()
                    metadataSection(item)
                    Divider()
                    quickActionsSection(item)
                }
                .padding(16)
            }
            .scrollContentBackground(.hidden)
            .task(id: item.winePrefix) {
                saveDirs = []
                let loaded = await service.listSaveDirectoriesAsync(for: item)
                if !Task.isCancelled {
                    saveDirs = loaded
                }
            }
            .task(id: InspectorCoverKey(path: store.candidateCoverPath(for: item) ?? "", revision: store.coverRevision)) {
                let key = InspectorCoverKey(
                    path: store.candidateCoverPath(for: item) ?? "",
                    revision: store.coverRevision
                )
                guard !key.path.isEmpty else {
                    loadedCoverKey = key
                    loadedCoverImage = nil
                    return
                }
                if let cached = AppIconCache.shared.cachedImage(forPath: key.path) {
                    loadedCoverKey = key
                    loadedCoverImage = cached
                    return
                }
                let decoded = await AppIconCache.shared.loadImage(forPath: key.path)
                if !Task.isCancelled {
                    loadedCoverKey = key
                    loadedCoverImage = decoded
                }
            }
            .sheet(isPresented: $showSaveBackupsSheet) {
                SaveBackupsSheet(
                    service: service,
                    item: item,
                    autoBackupOnAppear: autoBackupWhenOpeningSheet
                )
                .environmentObject(l10n)
            }
            .sheet(isPresented: $showPEDependencySheet) {
                PEDependencySheet(service: service, item: item)
                    .environmentObject(l10n)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                displayMetrics = HostDisplayMetrics.currentMainScreen()
            }
            .onAppear {
                displayMetrics = HostDisplayMetrics.currentMainScreen()
            }
        } else {
            ContentUnavailableView(
                l10n.t("未选择项目", "No Selection"),
                systemImage: "sidebar.trailing",
                description: Text(l10n.t(
                    "在左侧选择一个游戏或应用，查看详情并快速配置。",
                    "Select an app or game to view details and quick actions."
                ))
            )
        }
    }

    private func headerSection(_ item: LibraryItem) -> some View {
        let isRunning = sessionStatus.isItemRunning(item.id)
        let issue = service.itemHealthIssue(item)
        let resolution = service.backendResolution(for: item)
        let coverKey = InspectorCoverKey(
            path: store.candidateCoverPath(for: item) ?? "",
            revision: store.coverRevision
        )
        let coverImage: NSImage? = {
            if loadedCoverKey == coverKey {
                return loadedCoverImage
            }
            return coverKey.path.isEmpty ? nil : AppIconCache.shared.cachedImage(forPath: coverKey.path)
        }()
        let isPersisted = store.items.contains(where: { $0.id == item.id })

        return VStack(alignment: .leading, spacing: 14) {
            if let coverImage {
                Color.primary.opacity(0.05)
                    .overlay {
                        Image(nsImage: coverImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 118)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
            }
            HStack(alignment: .center, spacing: 12) {
                LibraryItemIcon(item: item, size: 56, revision: store.coverRevision)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(
                            item.isSteamClient
                                ? l10n.t("Steam 客户端", "Steam Client")
                                : (item.isSteamGame ? l10n.t("Steam 游戏", "Steam Game") : item.category.title(l10n))
                        )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if isRunning {
                            StatusPill(label: l10n.t("运行中", "Running"), ok: true)
                        } else if let issue {
                            BadgeChip(text: issue.badgeText(l10n), tint: .red)
                        }
                    }
                }
                Spacer(minLength: 0)
                if isPersisted {
                    Button {
                        store.toggleFavorite(id: item.id)
                    } label: {
                        Image(systemName: item.isFavorite ? "star.fill" : "star")
                            .font(.body)
                            .foregroundStyle(item.isFavorite ? Color.yellow : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(item.isFavorite ? l10n.t("取消收藏置顶", "Remove Favorite") : l10n.t("收藏置顶 ★", "Favorite ★"))
                }
            }

            HStack(spacing: 8) {
                if isRunning {
                    Button(role: .destructive) {
                        Task { await service.forceStopLibraryItem(item) }
                    } label: {
                        Label(l10n.t("停止", "Stop"), systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else if case .legacyCrossOverUnsupported = issue {
                    Button {
                        onEdit(item)
                    } label: {
                        Label(l10n.t("迁移至 Wine 容器…", "Migrate to Wine Container…"), systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else if issue != nil {
                    Button {
                        onEdit(item)
                    } label: {
                        Label(l10n.t("重新定位…", "Relocate…"), systemImage: "folder.badge.questionmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else if resolution.warning != nil {
                    Button {
                        onEdit(item)
                    } label: {
                        Label(l10n.t("调整后端", "Fix Backend"), systemImage: "exclamationmark.triangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        onLaunch(item)
                    } label: {
                        Label(l10n.t("启动", "Launch"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    onEdit(item)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .help(l10n.t("编辑配置…", "Edit Settings…"))
            }
            .controlSize(.regular)
        }
    }

    private func metadataSection(_ item: LibraryItem) -> some View {
        let resolution = service.backendResolution(for: item)
        return VStack(alignment: .leading, spacing: 10) {
            Text(l10n.t("概览", "Details"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            inspectorRow(
                label: l10n.t("最近运行", "Last Run"),
                value: formattedLastRun(item.lastLaunchedAt)
            )

            inspectorRow(
                label: l10n.t("累计游玩", "Playtime"),
                value: PlayTimeFormatter.format(
                    seconds: item.totalPlayTimeSeconds,
                    isChinese: l10n.language == .zhHans
                )
            )

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(l10n.t("所属容器", "Container"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 72, alignment: .leading)
                Button {
                    service.requestedContainerID = item.resolvedContainerID
                    service.requestedTab = .containers
                } label: {
                    Label(containerName(for: item), systemImage: "shippingbox")
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .buttonStyle(.link)
                Spacer(minLength: 0)
            }

            inspectorRow(
                label: l10n.t("图形后端", "Graphics"),
                value: item.graphicsBackend.title(l10n)
            )

            if item.chromiumCompatMode != .off {
                inspectorRow(
                    label: l10n.t("Chromium 兼容", "Chromium Compat"),
                    value: item.chromiumCompatMode.shortTitle(l10n)
                )
            }

            if item.isSteamGame, !item.resolvedSteamAppID.isEmpty {
                inspectorRow(
                    label: "Steam AppID",
                    value: item.resolvedSteamAppID,
                    monospaced: true
                )
            }

            let isSteamClientItem = item.isSteamClient
            if item.hudOverride != .inherit || item.isSteamGame || isSteamClientItem {
                inspectorRow(
                    label: l10n.t("性能浮层", "HUD"),
                    value: item.hudOverride.title(l10n)
                )
            }

            let containerRetinaForItem = service.prefixSummary(forPath: item.winePrefix)?.retinaMode
                ?? ContainerDisplayPolicy.defaultRetinaMode
            let effectiveRetinaForItem = item.hiDPIMode.effectiveRetinaMode(
                containerRetinaMode: containerRetinaForItem
            )
            let compactResolution = ContainerDisplayPolicy.compactOutputSummary(
                metrics: displayMetrics,
                retinaEnabled: effectiveRetinaForItem,
                isChinese: l10n.language == .zhHans
            )
            inspectorRow(
                label: l10n.t("高分显示", "HiDPI"),
                value: "\(item.hiDPIMode.shortTitle(l10n)) · \(compactResolution)"
            )

            if isSteamClientItem {
                inspectorRow(
                    label: l10n.t("Steam 缩放", "Steam Scale"),
                    value: item.steamUIScaleOverride?.title(l10n) ?? l10n.t(
                        "跟随全局 (\(service.globalSteamUIScale.localizedLabelZH))",
                        "Follow Global (\(service.globalSteamUIScale.localizedLabelEN))"
                    )
                )
                if service.steamHostsStatus.detected {
                    inspectorRow(
                        label: "hosts 302",
                        value: service.steamHostsStatus.markerHint
                            ?? l10n.t("已检测 \(service.steamHostsStatus.matchedCount) 条", "\(service.steamHostsStatus.matchedCount) entries")
                    )
                }
            }

            if let warning = resolution.warning {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text(warning)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if !item.isLegacyCrossOverItem,
               let resolvedEngine = service.resolveEffectiveEngine(for: item).engine {
                let adaptation = WineEngineCapabilities.adaptLaunchConfiguration(
                    capabilities: resolvedEngine.resolvedCapabilities,
                    requestedBackend: GraphicsBackendKind(rawValue: item.graphicsBackend.rawValue) ?? .wine,
                    requestedSyncMode: item.options.syncMode,
                    legacyMSync: item.options.msync,
                    legacyESync: item.options.esync,
                    isElectronOrChromium: false
                )
                if let advisory = l10n.language == .zhHans ? adaptation.d3dMetalAdvisoryZH : adaptation.d3dMetalAdvisoryEN {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Text(advisory)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }

            inspectorRow(
                label: l10n.t("运行引擎", "Engine"),
                value: engineLabel(for: item)
            )

            if let gamepadMode = item.gamepadMode {
                inspectorRow(
                    label: l10n.t("手柄模式", "Gamepad"),
                    value: l10n.t(gamepadMode.labelZH, gamepadMode.labelEN)
                )
            }

            inspectorRow(
                label: l10n.t("区域设置", "Locale"),
                value: item.locale.isEmpty ? "zh_CN.UTF-8" : item.locale,
                monospaced: true
            )

            inspectorRow(
                label: l10n.t("程序路径", "Executable"),
                value: item.exePath,
                monospaced: true
            )
            .help(item.exePath)
        }
    }

    private func quickActionsSection(_ item: LibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(l10n.t("快捷操作", "Quick Actions"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)

            inspectorActionRow(
                title: l10n.t("编辑程序配置…", "Edit Configuration…"),
                systemImage: "slider.horizontal.3"
            ) {
                onEdit(item)
            }

            inspectorActionRow(
                title: l10n.t("在访达中显示", "Reveal in Finder"),
                systemImage: "folder"
            ) {
                service.revealItemDirectory(item)
            }

            if !saveDirs.isEmpty {
                Menu {
                    ForEach(saveDirs) { dir in
                        Button {
                            service.openSaveDirectoryAsync(dir, for: item)
                        } label: {
                            Label(
                                l10n.t(dir.kind.labelZH, dir.kind.labelEN),
                                systemImage: dir.exists ? "folder.fill" : "folder"
                            )
                        }
                    }
                    Divider()
                    Button {
                        autoBackupWhenOpeningSheet = true
                        showSaveBackupsSheet = true
                    } label: {
                        Label(l10n.t("备份当前存档…", "Backup Current Saves…"), systemImage: "archivebox.fill")
                    }
                    Button {
                        autoBackupWhenOpeningSheet = false
                        showSaveBackupsSheet = true
                    } label: {
                        Label(l10n.t("管理 / 还原存档备份…", "Manage / Restore Save Backups…"), systemImage: "clock.arrow.circlepath")
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "externaldrive.badge.checkmark")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .frame(width: 16, alignment: .center)
                        Text(l10n.t("打开存档 / 配置目录", "Open Save / Config Folder"))
                            .font(.callout)
                            .foregroundStyle(Color.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)

                inspectorActionRow(
                    title: l10n.t("管理 / 还原存档备份…", "Manage / Restore Save Backups…"),
                    systemImage: "archivebox"
                ) {
                    autoBackupWhenOpeningSheet = false
                    showSaveBackupsSheet = true
                }
            }

            inspectorActionRow(
                title: l10n.t("诊断 DLL 依赖…", "Diagnose DLL Dependencies…"),
                systemImage: "stethoscope"
            ) {
                showPEDependencySheet = true
            }

            HStack(spacing: 6) {
                Button {
                    if let url = CommunityCompatLinks.protonDBURL(
                        title: item.title,
                        steamAppID: item.isSteamGame ? item.resolvedSteamAppID : nil
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("ProtonDB", systemImage: "globe")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l10n.t("在 ProtonDB 查询社区兼容性报告", "Search community compatibility reports on ProtonDB"))

                Button {
                    if let url = CommunityCompatLinks.pcGamingWikiURL(
                        title: item.title,
                        steamAppID: item.isSteamGame ? item.resolvedSteamAppID : nil
                    ) {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("PCGamingWiki", systemImage: "book.pages")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l10n.t("在 PCGamingWiki 查询存档位置与修复方案", "Look up save paths and fixes on PCGamingWiki"))
            }
            .padding(.vertical, 2)

            if store.items.contains(where: { $0.id == item.id }) {
                inspectorActionRow(
                    title: item.customCoverPath.isEmpty
                        ? l10n.t("设置自定义封面图…", "Set Custom Cover…")
                        : l10n.t("更换自定义封面图…", "Change Custom Cover…"),
                    systemImage: "photo"
                ) {
                    promptAndSetCustomCover(for: item, store: store, l10n: l10n)
                }
                if !item.customCoverPath.isEmpty {
                    inspectorActionRow(
                        title: l10n.t("清除自定义封面", "Clear Custom Cover"),
                        systemImage: "photo.badge.minus"
                    ) {
                        store.clearCustomCover(id: item.id)
                    }
                }
            }

            inspectorActionRow(
                title: l10n.t("打开所属容器", "Open Container"),
                systemImage: "shippingbox"
            ) {
                service.requestedContainerID = item.resolvedContainerID
                service.requestedTab = .containers
            }

            inspectorActionRow(
                title: l10n.t("查看运行日志", "View Logs"),
                systemImage: "terminal"
            ) {
                onShowLog(item)
            }

            inspectorActionRow(
                title: l10n.t("导出 .app 快捷方式…", "Export .app Shortcut…"),
                systemImage: "square.and.arrow.up"
            ) {
                promptAndExportAppShortcut(for: item, service: service, l10n: l10n)
            }

            let isSteamClientItem = item.isSteamClient
            if isSteamClientItem {
                inspectorActionRow(
                    title: l10n.t("扫描 Steam 游戏…", "Scan Steam Games…"),
                    systemImage: "magnifyingglass"
                ) {
                    onScanSteamGames(item)
                }
                .accessibilityIdentifier("inspector-scan-steam-games")

                inspectorActionRow(
                    title: l10n.t("重启 Steam（应用网络/hosts）", "Restart Steam (Apply Network/hosts)"),
                    systemImage: "arrow.triangle.2.circlepath"
                ) {
                    Task { await service.restartSteamForNetworkChange(prefixPath: item.winePrefix.isEmpty ? nil : item.winePrefix, store: store) }
                }
            }

            Divider()
                .padding(.vertical, 2)

            inspectorActionRow(
                title: l10n.t("从主页移除", "Remove from Home"),
                systemImage: "minus.circle"
            ) {
                store.delete(id: item.id)
            }

            inspectorActionRow(
                title: l10n.t("卸载 / 删除软件…", "Uninstall / Delete Software…"),
                systemImage: "trash",
                isDestructive: true
            ) {
                onRequestUninstall(item)
            }
        }
    }

    private func inspectorRow(label: String, value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(monospaced ? .caption2.monospaced() : .caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func inspectorActionRow(
        title: String,
        systemImage: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.caption)
                    .foregroundStyle(isDestructive ? Color.red : Color.secondary)
                    .frame(width: 16, alignment: .center)
                Text(title)
                    .font(.callout)
                    .foregroundStyle(isDestructive ? Color.red : Color.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(isDestructive ? Color.red.opacity(0.65) : Color.secondary.opacity(0.5))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isDestructive ? Color.red.opacity(0.08) : Color.primary.opacity(0.04))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func formattedLastRun(_ date: Date?) -> String {
        LastRunFormatter.format(date, isChinese: l10n.language == .zhHans)
    }

    private func containerName(for item: LibraryItem) -> String {
        if let legacyBottle = item.legacyCrossOverBottleName {
            return l10n.t("旧 CrossOver（\(legacyBottle) · 需重绑）", "Legacy CrossOver (\(legacyBottle) · Rebind)")
        }
        let name = URL(fileURLWithPath: item.winePrefix).lastPathComponent
        return name.isEmpty ? l10n.t("未选择容器", "No Container") : name
    }

    private func engineLabel(for item: LibraryItem) -> String {
        if item.isLegacyCrossOverItem {
            return l10n.t("待重绑 Wine 容器", "Needs Wine Container")
        }
        let resolved = service.resolveEffectiveEngine(for: item)
        let engineName: String
        if let match = resolved.engine {
            let ver = DoctorPresentation.formatEngineVersion(match.version)
            if ver.isEmpty || match.name.localizedCaseInsensitiveContains(ver) {
                engineName = match.name
            } else {
                engineName = "\(match.name) \(ver)"
            }
        } else {
            let fallback = service.engineDisplayName(forWineRoot: resolved.resolution.wineRoot)
            engineName = fallback.isEmpty ? l10n.t("默认引擎", "Default Engine") : fallback
        }
        let sourceTag = l10n.t(resolved.resolution.source.itemLabelZH, resolved.resolution.source.itemLabelEN)
        return l10n.language == .zhHans
            ? "\(engineName)（\(sourceTag)）"
            : "\(engineName) (\(sourceTag))"
    }
}
