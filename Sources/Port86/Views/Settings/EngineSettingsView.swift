import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

struct EngineSettingsView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n

    @State private var pendingRemoveEngine: WineEngineInfo?
    @State private var gcenxReleasesExpanded = true
    @State private var gcenxChannelFilter: GcenxReleaseChannelFilter = .all

    private var hasInstalledGcenx: Bool {
        service.detectedWineEngines.contains { $0.engineFlavor == .gcenx }
    }

    private var filteredGcenxReleases: [GcenxRelease] {
        service.gcenxReleases.filter { release in
            WineEngineCapabilities.matchesGcenxFilter(
                gcenxChannelFilter,
                tagName: release.tagName,
                name: release.name,
                assetNames: release.assets.map(\.name),
                prerelease: release.prerelease
            )
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    Task {
                        await service.refreshBottles()
                        await service.refreshDoctor()
                    }
                } label: {
                    Label(l10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
                .help(l10n.t("重新扫描本地与托管 Wine 引擎", "Rescan local and managed Wine engines"))

                Button {
                    importLocalEngine()
                } label: {
                    Label(l10n.t("导入本地", "Import Local"), systemImage: "folder.badge.plus")
                }
                .disabled(service.isDownloadingEngine)
                .help(l10n.t("导入本地 Wine .app 或压缩包", "Import local Wine .app or archive"))

                Button {
                    gcenxReleasesExpanded = true
                    Task { await service.fetchGcenxReleases() }
                } label: {
                    Label(l10n.t("拉取 Gcenx 列表", "Fetch Gcenx Releases"), systemImage: "arrow.down.circle")
                }
                .disabled(service.isFetchingReleases)
                .help(l10n.t("从 GitHub 获取 Gcenx macOS_Wine_builds 发行版", "Fetch Gcenx macOS_Wine_builds releases from GitHub"))
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()

            Form {
            if service.isDownloadingEngine {
                Section(l10n.t("下载与安装进度", "Download & Install Progress")) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(service.downloadStatusText.isEmpty
                                 ? l10n.t("正在准备 Wine 引擎…", "Preparing Wine engine…")
                                 : service.downloadStatusText)
                                .font(.caption)
                                .lineLimit(2)
                            Spacer()
                            Text("\(Int((service.downloadProgress * 100).rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: service.downloadProgress, total: 1)
                            .progressViewStyle(.linear)
                    }
                    .padding(.vertical, 2)
                }
            }

            // Section 1: Installed & Available Engines
            Section(l10n.t(
                "已安装与可用引擎 (\(service.detectedWineEngines.count))",
                "Installed & Available Engines (\(service.detectedWineEngines.count))"
            )) {
                if service.detectedWineEngines.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "shippingbox")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("尚未检测到可用的 Wine 引擎", "No Wine Engines Detected"))
                                .font(.subheadline.weight(.medium))
                            Text(l10n.t(
                                "可在下方在线目录安装 WineCX 26.3 或 Gcenx 官方构建，或点击工具栏导入本地引擎包。",
                                "Install WineCX 26.3 or an official Gcenx build from the catalog below, or import a local package from the toolbar."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(service.detectedWineEngines) { engine in
                        installedEngineRow(engine)
                    }
                }
            }

            // Section 2: Online Engine Catalog (WineCX 26.3 & Gcenx as peer first-class entries)
            Section(l10n.t("在线引擎目录", "Online Engine Catalog")) {
                ForEach(service.curatedWineCXReleases) { release in
                    wineCXCatalogRow(release)
                }
                gcenxCatalogRow
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .confirmationDialog(
            l10n.t("移除 Wine 引擎？", "Remove Wine Engine?"),
            isPresented: Binding(
                get: { pendingRemoveEngine != nil },
                set: { if !$0 { pendingRemoveEngine = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let engine = pendingRemoveEngine {
                Button(l10n.t("移除引擎", "Remove Engine"), role: .destructive) {
                    pendingRemoveEngine = nil
                    Task { _ = await service.removeWineEngine(engine) }
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {
                pendingRemoveEngine = nil
            }
        } message: {
            if let engine = pendingRemoveEngine {
                Text(l10n.t(
                    "将删除 Port86 托管目录中的「\(engine.name)」，不会影响任何已创建的容器或游戏数据。",
                    "This will delete \"\(engine.name)\" from Port86's managed Engines folder. Existing containers and game files will not be affected."
                ))
            }
        }
    }

    // MARK: - Section 1 Row: Installed & Available Engine

    @ViewBuilder
    private func installedEngineRow(_ engine: WineEngineInfo) -> some View {
        let isPreferred = service.preferredWineEngine?.id == engine.id
        let flavor = engine.engineFlavor
        let caps = engine.resolvedCapabilities

        HStack(alignment: .top, spacing: 10) {
            Image(systemName: flavorSymbol(flavor))
                .font(.title3)
                .foregroundStyle(flavorTint(flavor))
                .frame(width: 24, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Text(engineDisplayTitle(engine))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    BadgeChip(text: engine.flavorBadge(l10n), tint: flavorTint(flavor))
                    if engine.isDefault || isPreferred {
                        BadgeChip(text: l10n.t("默认", "Default"), tint: .accentColor)
                    }
                }

                if engine.isReadOnlyCrossOver {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.shield")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text(l10n.t(
                            "只读复用 · 零修改本体 · AccelVK 启动时自动通过 CoW 隔离副本运行",
                            "Read-Only Reuse · Untouched App Bundle · Runs AccelVK via isolated CoW copy at launch"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Text(engineCapabilitiesSummary(engine))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !caps.badgeLabels.isEmpty {
                    capabilityBadgesRow(caps.badgeLabels)
                }

                Text(engine.wineRoot)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if !engine.isDefault {
                    Button(l10n.t("设为默认", "Set Default")) {
                        Task { _ = await service.setDefaultWineEngine(engine) }
                    }
                    .controlSize(.small)
                    .disabled(service.isDownloadingEngine)
                }

                Button {
                    service.revealInFinder(path: engine.appPath ?? engine.wineRoot)
                } label: {
                    Label(l10n.t("打开目录", "Open Folder"), systemImage: "folder")
                }
                .controlSize(.small)
                .help(l10n.t("在访达中显示引擎目录", "Reveal engine directory in Finder"))

                if engine.canDelete {
                    Button(role: .destructive) {
                        pendingRemoveEngine = engine
                    } label: {
                        Label(l10n.t("移除", "Remove"), systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(service.isDownloadingEngine)
                    .help(l10n.t("从 Port86 移除此托管引擎", "Remove this managed engine from Port86"))
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: "lock.fill")
                        Text(l10n.t("只读", "Read-Only"))
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .help(l10n.t(
                        "只读外部引擎受保护，无法从 Port86 删除",
                        "Read-only external engine is protected and cannot be removed from Port86"
                    ))
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Section 2 Peer Entry A: WineCX 26.3

    @ViewBuilder
    private func wineCXCatalogRow(_ release: CuratedWineEngineRelease) -> some View {
        let installed = service.isInstalledWineCX(release)
        let caps = WineEngineCapabilities.forOnlineRelease(
            tagName: release.tagName,
            name: release.name,
            prerelease: false,
            explicitFlavor: release.flavor.rawValue
        )
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.green)
                Text(release.name)
                    .font(.subheadline.weight(.semibold))
                BadgeChip(text: "WineCX", tint: .green)
                BadgeChip(text: release.license, tint: .secondary)
                if installed {
                    BadgeChip(text: l10n.t("已安装", "Installed"), tint: .accentColor)
                }
                Spacer()
                Button {
                    Task {
                        _ = await service.downloadAndInstallWineCX(release, setAsDefault: true)
                    }
                } label: {
                    Label(
                        installed
                            ? l10n.t("重新校验安装", "Reinstall & Verify")
                            : l10n.t("一键下载并安装", "Download & Install"),
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isDownloadingEngine)
            }

            Text(l10n.t(
                "基于开源 CrossOver 26.3 Wine 11.0 源码树构建（附带独立 Frameworks 运行库），原生支持 AccelVK RADV、D3DMetal-x86 与 WineD3D，兼容 Steam 跨进程渲染与 Denuvo 直接系统调用。",
                "Built from open-source CrossOver 26.3 Wine 11.0 sources with self-contained Frameworks. Native support for AccelVK RADV, D3DMetal-x86, and WineD3D, with Steam cross-process rendering and Denuvo direct syscalls."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Text("v\(release.version) · \(formatByteCount(release.totalDownloadSize)) · SHA-256: \(release.archiveSha256.prefix(16))…")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)

            if !caps.badgeLabels.isEmpty {
                capabilityBadgesRow(caps.badgeLabels)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Section 2 Peer Entry B: Gcenx macOS_Wine_builds

    private var gcenxCatalogRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "shippingbox.fill")
                    .foregroundStyle(.blue)
                Text(l10n.t("Gcenx 官方 macOS_Wine_builds", "Gcenx Official macOS_Wine_builds"))
                    .font(.subheadline.weight(.semibold))
                BadgeChip(text: "Gcenx", tint: .blue)
                BadgeChip(text: "LGPL-2.1+", tint: .secondary)
                if hasInstalledGcenx {
                    BadgeChip(text: l10n.t("已安装", "Installed"), tint: .accentColor)
                }
                Spacer()
                Button {
                    gcenxReleasesExpanded = true
                    Task { await service.fetchGcenxReleases() }
                } label: {
                    if service.isFetchingReleases {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.small)
                            Text(l10n.t("拉取中…", "Fetching…"))
                        }
                    } else {
                        Label(
                            service.gcenxReleases.isEmpty
                                ? l10n.t("拉取列表", "Fetch Releases")
                                : l10n.t("刷新列表", "Refresh Releases"),
                            systemImage: "arrow.clockwise.circle"
                        )
                    }
                }
                .controlSize(.small)
                .disabled(service.isFetchingReleases)
            }

            Text(l10n.t(
                "上游 \(WineEngineCatalog.gcenxRepository) 官方 Wine Staging / Devel / 12.0 RC 构建，支持 AccelVK RADV 与 WineD3D，支持按频道筛选并自动适配引擎能力（缺失 msync 时自动降级为 esync）。",
                "Official upstream \(WineEngineCatalog.gcenxRepository) Wine Staging, Devel, and 12.0 RC builds. Supports AccelVK RADV and WineD3D with channel filtering and automatic capability adaptation (msync downgrades cleanly to esync)."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text(l10n.t("频道筛选", "Channel"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("", selection: $gcenxChannelFilter) {
                    ForEach(GcenxReleaseChannelFilter.allCases) { filter in
                        Text(l10n.t(filter.labelZH, filter.labelEN))
                            .tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 360)
                Spacer(minLength: 0)
            }

            if service.gcenxReleases.isEmpty {
                Text(l10n.t(
                    "点击「拉取列表」从 GitHub 获取最新发行版（含 11.23 / 12.0 RC 预览版与可下载包）。",
                    "Click \"Fetch Releases\" to load the latest builds (including 11.23 and 12.0 RC previews) from GitHub."
                ))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            } else {
                DisclosureGroup(
                    l10n.t(
                        "可用发行版（\(filteredGcenxReleases.count)/\(service.gcenxReleases.count)）",
                        "Available Releases (\(filteredGcenxReleases.count)/\(service.gcenxReleases.count))"
                    ),
                    isExpanded: $gcenxReleasesExpanded
                ) {
                    if filteredGcenxReleases.isEmpty {
                        Text(l10n.t(
                            "当前频道筛选条件下暂无匹配版本，可切换为「全部」查看全部上游发行版。",
                            "No releases match this channel filter. Switch to \"All\" to view all upstream releases."
                        ))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(filteredGcenxReleases) { release in
                                    let relCaps = WineEngineCapabilities.forOnlineRelease(
                                        tagName: release.tagName,
                                        name: release.name,
                                        assetNames: release.assets.map(\.name),
                                        prerelease: release.prerelease,
                                        explicitFlavor: WineEngineFlavor.gcenx.rawValue
                                    )
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(release.name.isEmpty ? release.tagName : release.name)
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                            Text(release.tagName)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                            if release.prerelease {
                                                BadgeChip(text: l10n.t("预览", "Pre"), tint: .orange)
                                            }
                                            Spacer()
                                        }
                                        if !relCaps.badgeLabels.isEmpty {
                                            capabilityBadgesRow(relCaps.badgeLabels)
                                        }
                                        ForEach(release.assets) { asset in
                                            HStack(spacing: 8) {
                                                Text(asset.name)
                                                    .font(.caption2.monospaced())
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Text("· \(formatByteCount(asset.size))")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                Spacer()
                                                Button {
                                                    Task {
                                                        _ = await service.downloadAndInstallGcenxAsset(
                                                            asset,
                                                            tagName: release.tagName
                                                        )
                                                    }
                                                } label: {
                                                    Label(l10n.t("下载安装", "Install"), systemImage: "arrow.down.circle")
                                                }
                                                .controlSize(.mini)
                                                .disabled(service.isDownloadingEngine)
                                            }
                                            .padding(.leading, 8)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                    if release.id != filteredGcenxReleases.last?.id {
                                        Divider()
                                    }
                                }
                            }
                            .padding(.top, 4)
                        }
                        .frame(maxHeight: 260)
                    }
                }
                .font(.caption.weight(.medium))
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Presentation Helpers

    @ViewBuilder
    private func capabilityBadgesRow(_ badges: [String]) -> some View {
        HStack(spacing: 5) {
            ForEach(badges, id: \.self) { label in
                BadgeChip(text: label, tint: capabilityBadgeTint(label))
            }
        }
    }

    private func capabilityBadgeTint(_ label: String) -> Color {
        switch label {
        case "msync": return .teal
        case "D3DMetal": return .indigo
        case "Vulkan Portability": return .blue
        case "GStreamer": return .secondary
        case "RC": return .orange
        default: return .secondary
        }
    }

    private func flavorSymbol(_ flavor: WineEngineFlavor) -> String {
        switch flavor {
        case .winecx: return "checkmark.seal.fill"
        case .gcenx: return "shippingbox.fill"
        case .crossoverReadOnly: return "lock.shield.fill"
        case .custom: return "wrench.and.screwdriver.fill"
        }
    }

    private func flavorTint(_ flavor: WineEngineFlavor) -> Color {
        switch flavor {
        case .winecx: return .green
        case .gcenx: return .blue
        case .crossoverReadOnly: return .orange
        case .custom: return .secondary
        }
    }

    private func engineDisplayTitle(_ engine: WineEngineInfo) -> String {
        let ver = engine.version.trimmingCharacters(in: .whitespacesAndNewlines)
        if ver.isEmpty || engine.name.localizedCaseInsensitiveContains(ver) {
            return engine.name
        }
        return "\(engine.name) · v\(ver)"
    }

    private func engineCapabilitiesSummary(_ engine: WineEngineInfo) -> String {
        var parts: [String] = ["x86_64"]
        if !engine.version.isEmpty {
            parts.append("v\(engine.version)")
        }
        if engine.hasWineserver {
            parts.append("wineserver")
        }
        if engine.hasUnixLibs {
            parts.append("x86_64-unix")
        }
        if engine.frameworksDir != nil {
            parts.append("Frameworks")
        }
        if let lic = engine.license, !lic.isEmpty {
            parts.append(lic)
        }
        return parts.joined(separator: " · ")
    }

    private func importLocalEngine() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            .applicationBundle,
            UTType(filenameExtension: "xz") ?? .data,
            UTType(filenameExtension: "gz") ?? .data,
            UTType(filenameExtension: "zst") ?? .data,
            UTType(filenameExtension: "tzst") ?? .data,
            UTType(filenameExtension: "tgz") ?? .data,
            UTType(filenameExtension: "tar") ?? .data,
            .folder,
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { _ = await service.importLocalWineEngine(url: url) }
    }
}
