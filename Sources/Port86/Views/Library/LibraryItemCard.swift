import AppKit
import Port86Kit
import SwiftUI

struct LibraryItemIcon: View {
    let item: LibraryItem
    let size: CGFloat
    @State private var loadedImage: NSImage?

    init(item: LibraryItem, size: CGFloat) {
        self.item = item
        self.size = size
        _loadedImage = State(initialValue: AppIconCache.shared.cachedImage(forPath: item.iconPath))
    }

    private var iconTint: Color {
        item.isSteamProduct ? .blue : (item.category == .game ? .indigo : .teal)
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
        .task(id: item.iconPath) {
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
            loadedImage = nil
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
        onRequestUninstall: @escaping () -> Void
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                LibraryItemIcon(item: item, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(item.exePath)

                    Text("\(containerLabel) · \(item.graphicsBackend.title(l10n))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    statusRow
                }
                Spacer(minLength: 0)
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
        }
        .padding(14)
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
            } else if item.isSteamProduct {
                Text(l10n.t("Steam 客户端", "Steam Client"))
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
        Button(l10n.t("编辑配置…", "Edit Settings…"), action: onEdit)
        Button(l10n.t("查看运行日志", "View Logs"), action: onShowLog)
        Button(l10n.t("打开所属容器", "Open Container")) {
            service.requestedContainerID = item.resolvedContainerID
            service.requestedTab = .containers
        }
        Button(l10n.t("在访达中显示", "Reveal in Finder")) {
            service.revealItemDirectory(item)
        }
        Button(l10n.t("导出 .app 快捷方式…", "Export .app Shortcut…")) {
            promptAndExportAppShortcut(for: item, service: service, l10n: l10n)
        }
        if item.isSteamProduct {
            Divider()
            Button(l10n.t("同步 Steam 游戏", "Sync Steam Games")) {
                Task { _ = await service.syncSteamLibrary(into: store) }
            }
        }
        Divider()
        Button(l10n.t("从库中移除", "Remove from Library")) {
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
        switch item.runnerMode {
        case .crossoverBottle:
            return item.selectedBottle.isEmpty ? "CrossOver" : item.selectedBottle
        case .customWine:
            let name = URL(fileURLWithPath: item.winePrefix).lastPathComponent
            return name.isEmpty ? l10n.t("未选择容器", "No Container") : name
        }
    }

    private func relativeLastRun(_ date: Date) -> String {
        let formatter = l10n.language == .zhHans ? Self.zhRelativeFormatter : Self.enRelativeFormatter
        return l10n.t("最近运行 ", "Last run ") + formatter.localizedString(for: date, relativeTo: Date())
    }

    private static let zhRelativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f
    }()

    private static let enRelativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "en_US")
        f.unitsStyle = .short
        return f
    }()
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
        onRequestUninstall: @escaping () -> Void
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

    var body: some View {
        HStack(spacing: 12) {
            LibraryItemIcon(item: item, size: 36)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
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
                Text("\(containerLabel) · \(item.graphicsBackend.title(l10n))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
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
                    Button(l10n.t("编辑配置…", "Edit Settings…"), action: onEdit)
                    Button(l10n.t("查看运行日志", "View Logs"), action: onShowLog)
                    Button(l10n.t("在访达中显示", "Reveal in Finder")) {
                        service.revealItemDirectory(item)
                    }
                    Button(l10n.t("导出 .app 快捷方式…", "Export .app Shortcut…")) {
                        promptAndExportAppShortcut(for: item, service: service, l10n: l10n)
                    }
                    if item.isSteamProduct {
                        Divider()
                        Button(l10n.t("同步 Steam 游戏", "Sync Steam Games")) {
                            Task { _ = await service.syncSteamLibrary(into: store) }
                        }
                    }
                    Divider()
                    Button(l10n.t("从库中移除", "Remove from Library")) {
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
            Button(l10n.t("编辑配置…", "Edit Settings…"), action: onEdit)
            Button(l10n.t("查看运行日志", "View Logs"), action: onShowLog)
            Button(l10n.t("在访达中显示", "Reveal in Finder")) {
                service.revealItemDirectory(item)
            }
            Divider()
            Button(l10n.t("从库中移除", "Remove from Library")) {
                store.delete(id: item.id)
            }
            Button(l10n.t("卸载 / 删除软件…", "Uninstall / Delete Software…"), role: .destructive, action: onRequestUninstall)
        }
    }

    private var containerLabel: String {
        switch item.runnerMode {
        case .crossoverBottle:
            return item.selectedBottle.isEmpty ? "CrossOver" : item.selectedBottle
        case .customWine:
            let name = URL(fileURLWithPath: item.winePrefix).lastPathComponent
            return name.isEmpty ? l10n.t("未选择容器", "No Container") : name
        }
    }
}
