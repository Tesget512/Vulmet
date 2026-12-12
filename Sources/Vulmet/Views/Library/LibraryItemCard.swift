import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
func promptAndSetCustomCover(for item: LibraryItem, store: LibraryStore, l10n: L10n) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [.image, .png, .jpeg, .webP]
    panel.message = l10n.t(
        "选择本地封面图（PNG / JPG / WebP）",
        "Choose a local cover image (PNG / JPG / WebP)"
    )
    guard panel.runModal() == .OK, let url = panel.url else { return }
    _ = store.setCustomCover(id: item.id, sourceImageURL: url)
}

private struct ArtworkLoadKey: Equatable {
    let path: String
    let revision: Int
}

struct LibraryCoverBanner: View {
    let coverPath: String
    let height: CGFloat
    let revision: Int
    @State private var loadedImage: NSImage?

    init(coverPath: String, height: CGFloat = 96, revision: Int = 0) {
        self.coverPath = coverPath
        self.height = height
        self.revision = revision
        _loadedImage = State(initialValue: AppIconCache.shared.cachedImage(forPath: coverPath))
    }

    var body: some View {
        Color.primary.opacity(0.05)
            .overlay {
                if let image = loadedImage {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
        .task(id: ArtworkLoadKey(path: coverPath, revision: revision)) {
            guard !coverPath.isEmpty else {
                loadedImage = nil
                return
            }
            if let cached = AppIconCache.shared.cachedImage(forPath: coverPath) {
                loadedImage = cached
                return
            }
            let decoded = await AppIconCache.shared.loadImage(forPath: coverPath)
            if !Task.isCancelled {
                loadedImage = decoded
            }
        }
    }
}

private struct LibraryCardMediaHeader: View {
    private static let mediaHeight: CGFloat = 120
    private static let placeholderIconSize: CGFloat = 46

    let item: LibraryItem
    let coverPath: String?
    let coverRevision: Int
    @State private var loadedImage: NSImage?

    init(item: LibraryItem, coverPath: String?, coverRevision: Int = 0) {
        self.item = item
        self.coverPath = coverPath
        self.coverRevision = coverRevision
        let path = coverPath ?? ""
        _loadedImage = State(initialValue: path.isEmpty ? nil : AppIconCache.shared.cachedImage(forPath: path))
    }

    var body: some View {
        Color.primary.opacity(0.04)
            .overlay {
                if let image = loadedImage {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color.primary.opacity(0.025),
                                Color.primary.opacity(0.065),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        LibraryItemIcon(item: item, size: Self.placeholderIconSize, revision: coverRevision)
                            .shadow(color: Color.black.opacity(0.08), radius: 5, y: 2)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.mediaHeight)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .task(id: ArtworkLoadKey(path: coverPath ?? "", revision: coverRevision)) {
                let path = coverPath ?? ""
                guard !path.isEmpty else {
                    loadedImage = nil
                    return
                }
                if let cached = AppIconCache.shared.cachedImage(forPath: path) {
                    loadedImage = cached
                    return
                }
                let decoded = await AppIconCache.shared.loadImage(forPath: path)
                if !Task.isCancelled {
                    loadedImage = decoded
                }
            }
    }
}

struct LibraryItemIcon: View {
    let item: LibraryItem
    let size: CGFloat
    let revision: Int
    @State private var loadedImage: NSImage?

    init(item: LibraryItem, size: CGFloat, revision: Int = 0) {
        self.item = item
        self.size = size
        self.revision = revision
        _loadedImage = State(initialValue: AppIconCache.shared.cachedImage(forPath: item.iconPath))
    }

    private var iconTint: Color {
        item.isSteamClient ? .blue : (item.category == .game ? .indigo : .teal)
    }

    var body: some View {
        Group {
            if let image = loadedImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(iconTint.opacity(0.14))
                    Image(systemName: item.category == .game ? "gamecontroller.fill" : "macwindow")
                        .font(.system(size: size * 0.42, weight: .medium))
                        .foregroundStyle(iconTint)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .task(id: ArtworkLoadKey(path: item.iconPath, revision: revision)) {
            let path = item.iconPath
            guard !path.isEmpty else {
                if loadedImage != nil {
                    loadedImage = nil
                }
                return
            }
            if let cached = AppIconCache.shared.cachedImage(forPath: path) {
                loadedImage = cached
                return
            }
            let decoded = await AppIconCache.shared.loadImage(forPath: path)
            if !Task.isCancelled {
                loadedImage = decoded
            }
        }
    }
}

struct LibraryItemCard: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @ObservedObject private var sessionStatus: SessionStatusStore
    let item: LibraryItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onShowLog: () -> Void
    let onLaunch: () -> Void
    let onRequestUninstall: () -> Void
    let onScanSteamGames: () -> Void

    @EnvironmentObject private var l10n: L10n
    @State private var isHovering = false

    init(
        service: BackendService,
        store: LibraryStore,
        item: LibraryItem,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onShowLog: @escaping () -> Void,
        onLaunch: @escaping () -> Void,
        onRequestUninstall: @escaping () -> Void,
        onScanSteamGames: @escaping () -> Void
    ) {
        self.service = service
        self.store = store
        self._sessionStatus = ObservedObject(wrappedValue: service.sessionLogStore.status)
        self.item = item
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onEdit = onEdit
        self.onShowLog = onShowLog
        self.onLaunch = onLaunch
        self.onRequestUninstall = onRequestUninstall
        self.onScanSteamGames = onScanSteamGames
    }

    private var isRunning: Bool {
        sessionStatus.isItemRunning(item.id)
    }

    private var issue: LibraryItemIssue? {
        service.itemHealthIssue(item)
    }

    private var backendResolution: BackendResolution {
        service.backendResolution(for: item)
    }

    private var coverPath: String? {
        store.candidateCoverPath(for: item)
    }

    private var isPersistedInStore: Bool {
        store.items.contains(where: { $0.id == item.id })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LibraryCardMediaHeader(item: item, coverPath: coverPath, coverRevision: store.coverRevision)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(item.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(item.exePath)
                    Spacer(minLength: 2)
                    if isPersistedInStore {
                        Button {
                            store.toggleFavorite(id: item.id)
                        } label: {
                            Image(systemName: item.isFavorite ? "star.fill" : "star")
                                .font(.caption)
                                .foregroundStyle(item.isFavorite ? Color.yellow : Color.secondary.opacity(isHovering ? 0.8 : 0.4))
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(item.isFavorite ? l10n.t("取消收藏置顶", "Remove Favorite") : l10n.t("收藏置顶 ★", "Favorite ★"))
                    }
                }
                .frame(height: 20)

                Text("\(containerLabel) · \(item.graphicsBackend.title(l10n))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: 16, alignment: .leading)

                statusRow
                    .lineLimit(1)
                    .frame(height: 18, alignment: .leading)
            }

            HStack(spacing: 8) {
                primaryAction
                Spacer(minLength: 4)
                Menu {
                    itemMenuContent
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(l10n.t("更多操作", "More Actions"))
            }
            .frame(height: 26)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.06) : (isHovering ? Color.primary.opacity(0.025) : Color.clear))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(borderColor, lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(count: 2) {
            onSelect()
            if !isRunning && issue == nil && backendResolution.warning == nil {
                onLaunch()
            }
        }
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            itemMenuContent
        }
    }

    private var borderColor: Color {
        if isSelected { return Color.accentColor.opacity(0.85) }
        if isRunning { return Color.green.opacity(0.65) }
        return Color.primary.opacity(isHovering ? 0.16 : 0.08)
    }

    @ViewBuilder
    private var statusRow: some View {
        HStack(spacing: 6) {
            if isRunning {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text(l10n.t("运行中", "Running"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                }
            } else if let issue {
                BadgeChip(text: issue.badgeText(l10n), tint: .red)
            } else if backendResolution.warning != nil {
                BadgeChip(text: l10n.t("后端需调整", "Backend Check"), tint: .orange)
            } else if item.isSteamClient {
                Text(l10n.t("Steam 客户端", "Steam Client"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else if item.isSteamGame {
                Text(l10n.t("Steam 游戏", "Steam Game"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else if let last = item.lastLaunchedAt {
                Text(relativeLastRun(last))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                Text(item.category.title(l10n))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if item.totalPlayTimeSeconds >= 1 {
                Text("· \(PlayTimeFormatter.format(seconds: item.totalPlayTimeSeconds, isChinese: l10n.language == .zhHans))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var itemMenuContent: some View {
        if isRunning {
            Button(l10n.t("停止", "Stop"), role: .destructive) {
                Task { await service.forceStopLibraryItem(item) }
            }
        } else if issue == nil && backendResolution.warning == nil {
            Button(l10n.t("启动", "Launch"), action: onLaunch)
        }
        Divider()
        if isPersistedInStore {
            Button {
                store.toggleFavorite(id: item.id)
            } label: {
                Label(
                    item.isFavorite ? l10n.t("取消收藏", "Unfavorite") : l10n.t("收藏置顶 ★", "Favorite ★"),
                    systemImage: item.isFavorite ? "star.slash" : "star.fill"
                )
            }
        }
        Button(l10n.t("编辑配置…", "Edit Settings…"), action: onEdit)
        Button(l10n.t("查看运行日志", "View Logs"), action: onShowLog)
        Button(l10n.t("打开所属容器", "Open Container")) {
            service.requestedContainerID = item.resolvedContainerID
            service.requestedTab = .containers
        }
        Button(l10n.t("在访达中显示", "Reveal in Finder")) {
            service.revealItemDirectory(item)
        }
        if !item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Menu(l10n.t("打开存档 / 配置目录", "Open Save / Config Folder")) {
                ForEach(ContainerSaveDirectoryKind.allCases) { kind in
                    Button(l10n.t(kind.labelZH, kind.labelEN)) {
                        service.openSaveDirectoryAsync(kind, for: item)
                    }
                }
            }
        }
        if isPersistedInStore {
            Menu(l10n.t("封面图", "Cover Art")) {
                Button(l10n.t("选择自定义封面…", "Choose Custom Cover…")) {
                    promptAndSetCustomCover(for: item, store: store, l10n: l10n)
                }
                if !item.customCoverPath.isEmpty {
                    Button(l10n.t("恢复默认 / Steam 封面", "Clear Custom Cover")) {
                        store.clearCustomCover(id: item.id)
                    }
                }
            }
        }
        Button(l10n.t("导出 .app 快捷方式…", "Export .app Shortcut…")) {
            promptAndExportAppShortcut(for: item, service: service, l10n: l10n)
        }
        if item.isSteamClient {
            Divider()
            Button(l10n.t("扫描 Steam 游戏…", "Scan Steam Games…"), action: onScanSteamGames)
        }
        Divider()
        Button(l10n.t("从主页移除", "Remove from Home")) {
            store.delete(id: item.id)
        }
        Button(l10n.t("卸载 / 删除软件…", "Uninstall / Delete Software…"), role: .destructive, action: onRequestUninstall)
    }

    @ViewBuilder
    private var primaryAction: some View {
        if isRunning {
            Button(role: .destructive) {
                Task { await service.forceStopLibraryItem(item) }
            } label: {
                Label(l10n.t("停止", "Stop"), systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else if issue != nil {
            Button(action: onEdit) {
                Label(l10n.t("重新定位…", "Relocate…"), systemImage: "folder.badge.questionmark")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else if backendResolution.warning != nil {
            Button(action: onEdit) {
                Label(l10n.t("调整后端", "Fix Backend"), systemImage: "exclamationmark.triangle")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else {
            Button(action: onLaunch) {
                Label(l10n.t("启动", "Launch"), systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }

    private var containerLabel: String {
        if let legacyBottle = item.legacyCrossOverBottleName {
            return l10n.t("需重绑（\(legacyBottle)）", "Rebind (\(legacyBottle))")
        }
        let name = URL(fileURLWithPath: item.winePrefix).lastPathComponent
        return name.isEmpty ? l10n.t("未选择容器", "No Container") : name
    }

    private func relativeLastRun(_ date: Date) -> String {
        l10n.t("最近运行 ", "Last run ") + LastRunFormatter.format(date, isChinese: l10n.language == .zhHans)
    }
}

struct LibraryItemListRow: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @ObservedObject private var sessionStatus: SessionStatusStore
    let item: LibraryItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onShowLog: () -> Void
    let onLaunch: () -> Void
    let onRequestUninstall: () -> Void
    let onScanSteamGames: () -> Void

    @EnvironmentObject private var l10n: L10n
    @State private var isHovering = false

    init(
        service: BackendService,
        store: LibraryStore,
        item: LibraryItem,
        isSelected: Bool,
        onSelect: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onShowLog: @escaping () -> Void,
        onLaunch: @escaping () -> Void,
        onRequestUninstall: @escaping () -> Void,
        onScanSteamGames: @escaping () -> Void
    ) {
        self.service = service
        self.store = store
        self._sessionStatus = ObservedObject(wrappedValue: service.sessionLogStore.status)
        self.item = item
        self.isSelected = isSelected
        self.onSelect = onSelect
        self.onEdit = onEdit
        self.onShowLog = onShowLog
        self.onLaunch = onLaunch
        self.onRequestUninstall = onRequestUninstall
        self.onScanSteamGames = onScanSteamGames
    }

    private var isRunning: Bool {
        sessionStatus.isItemRunning(item.id)
    }

    private var issue: LibraryItemIssue? {
        service.itemHealthIssue(item)
    }

    private var backendResolution: BackendResolution {
        service.backendResolution(for: item)
    }

    private var isPersistedInStore: Bool {
        store.items.contains(where: { $0.id == item.id })
    }

    var body: some View {
        HStack(spacing: 12) {
            LibraryItemIcon(item: item, size: 36, revision: store.coverRevision)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if item.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if isRunning {
                        StatusPill(label: l10n.t("运行中", "Running"), ok: true)
                    } else if let issue {
                        BadgeChip(text: issue.badgeText(l10n), tint: .red)
                    }
                }
                HStack(spacing: 4) {
                    Text("\(containerLabel) · \(item.graphicsBackend.title(l10n))")
                    if item.totalPlayTimeSeconds >= 1 {
                        Text("· \(PlayTimeFormatter.format(seconds: item.totalPlayTimeSeconds, isChinese: l10n.language == .zhHans))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if isPersistedInStore {
                    Button {
                        store.toggleFavorite(id: item.id)
                    } label: {
                        Image(systemName: item.isFavorite ? "star.fill" : "star")
                            .font(.caption)
                            .foregroundStyle(item.isFavorite ? Color.yellow : Color.secondary.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .help(item.isFavorite ? l10n.t("取消收藏置顶", "Remove Favorite") : l10n.t("收藏置顶 ★", "Favorite ★"))
                }
                if isRunning {
                    Button(role: .destructive) {
                        Task { await service.forceStopLibraryItem(item) }
                    } label: {
                        Label(l10n.t("停止", "Stop"), systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if issue != nil {
                    Button(l10n.t("重新定位…", "Relocate…"), action: onEdit)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                } else if backendResolution.warning != nil {
                    Button(l10n.t("调整后端", "Fix Backend"), action: onEdit)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                } else {
                    Button(action: onLaunch) {
                        Label(l10n.t("启动", "Launch"), systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Menu {
                    if isPersistedInStore {
                        Button(item.isFavorite ? l10n.t("取消收藏", "Unfavorite") : l10n.t("收藏置顶 ★", "Favorite ★")) {
                            store.toggleFavorite(id: item.id)
                        }
                    }
                    Button(l10n.t("编辑配置…", "Edit Settings…"), action: onEdit)
                    Button(l10n.t("查看运行日志", "View Logs"), action: onShowLog)
                    Button(l10n.t("在访达中显示", "Reveal in Finder")) {
                        service.revealItemDirectory(item)
                    }
                    if !item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Menu(l10n.t("打开存档 / 配置目录", "Open Save / Config Folder")) {
                            ForEach(ContainerSaveDirectoryKind.allCases) { kind in
                                Button(l10n.t(kind.labelZH, kind.labelEN)) {
                                    service.openSaveDirectoryAsync(kind, for: item)
                                }
                            }
                        }
                    }
                    Button(l10n.t("导出 .app 快捷方式…", "Export .app Shortcut…")) {
                        promptAndExportAppShortcut(for: item, service: service, l10n: l10n)
                    }
                    if item.isSteamClient {
                        Divider()
                        Button(l10n.t("扫描 Steam 游戏…", "Scan Steam Games…"), action: onScanSteamGames)
                    }
                    Divider()
                    Button(l10n.t("从主页移除", "Remove from Home")) {
                        store.delete(id: item.id)
                    }
                    Button(l10n.t("卸载 / 删除软件…", "Uninstall / Delete Software…"), role: .destructive, action: onRequestUninstall)
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.11) : (isHovering ? Color.primary.opacity(0.04) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? Color.accentColor.opacity(0.45) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(count: 2) {
            onSelect()
            if !isRunning && issue == nil && backendResolution.warning == nil {
                onLaunch()
            }
        }
        .onTapGesture {
            onSelect()
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            if isPersistedInStore {
                Button(item.isFavorite ? l10n.t("取消收藏", "Unfavorite") : l10n.t("收藏置顶 ★", "Favorite ★")) {
                    store.toggleFavorite(id: item.id)
                }
            }
            Button(l10n.t("编辑配置…", "Edit Settings…"), action: onEdit)
            Button(l10n.t("查看运行日志", "View Logs"), action: onShowLog)
            Button(l10n.t("在访达中显示", "Reveal in Finder")) {
                service.revealItemDirectory(item)
            }
            if !item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Menu(l10n.t("打开存档 / 配置目录", "Open Save / Config Folder")) {
                    ForEach(ContainerSaveDirectoryKind.allCases) { kind in
                        Button(l10n.t(kind.labelZH, kind.labelEN)) {
                            service.openSaveDirectoryAsync(kind, for: item)
                        }
                    }
                }
            }
            if item.isSteamClient {
                Divider()
                Button(l10n.t("扫描 Steam 游戏…", "Scan Steam Games…"), action: onScanSteamGames)
            }
            Divider()
            Button(l10n.t("从主页移除", "Remove from Home")) {
                store.delete(id: item.id)
            }
            Button(l10n.t("卸载 / 删除软件…", "Uninstall / Delete Software…"), role: .destructive, action: onRequestUninstall)
        }
    }

    private var containerLabel: String {
        if let legacyBottle = item.legacyCrossOverBottleName {
            return l10n.t("需重绑（\(legacyBottle)）", "Rebind (\(legacyBottle))")
        }
        let name = URL(fileURLWithPath: item.winePrefix).lastPathComponent
        return name.isEmpty ? l10n.t("未选择容器", "No Container") : name
    }
}
