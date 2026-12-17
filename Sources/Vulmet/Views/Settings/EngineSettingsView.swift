import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

struct EngineSettingsView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n

    @ObservedObject private var rebasedStore: WineCXRebasedCatalogStore
    @State private var pendingRemoveEngine: WineEngineInfo?
    @State private var pendingDefaultEngine: WineEngineInfo?
    @State private var pendingDefaultPlan: EngineMigrationPlanner.MigrationPlan?
    @State private var showUnifyConfirmation = false
    @State private var unifyPlan: EngineMigrationPlanner.MigrationPlan?
    @State private var unifyFeedbackText: String?
    @State private var rebasedReleasesExpanded = true
    @State private var gcenxReleasesExpanded = true
    @State private var gcenxChannelFilter: GcenxReleaseChannelFilter = .all

    init(service: BackendService, store: LibraryStore) {
        self.service = service
        self.store = store
        self._rebasedStore = ObservedObject(wrappedValue: service.wineCXRebasedStore)
    }

    private var hasInstalledGcenx: Bool {
        service.detectedWineEngines.contains { $0.engineFlavor == .gcenx }
    }

    private var hasInstalledRebased: Bool {
        rebasedStore.hasInstalledRebasedEngine(in: service.detectedWineEngines)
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
                        await service.checkForComponentUpdates(force: true, silent: false)
                    }
                } label: {
                    if service.isCheckingComponentUpdates {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.small)
                            Text(l10n.t("检查更新中…", "Checking…"))
                        }
                    } else {
                        Label(l10n.t("检查更新", "Check Updates"), systemImage: "arrow.up.circle")
                    }
                }
                .disabled(service.isCheckingComponentUpdates)
                .help(l10n.t("检查已安装 Wine 引擎的上游更新", "Check upstream updates for installed Wine engines"))

                Button {
                    Task {
                        await service.refreshEngines()
                        await service.refreshDoctor()
                        if !rebasedStore.releases.isEmpty {
                            await rebasedStore.fetchReleases(using: service)
                        }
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
                    rebasedReleasesExpanded = true
                    Task { await rebasedStore.fetchReleases(using: service) }
                } label: {
                    Label(l10n.t("拉取 Rebase 列表", "Fetch Rebased"), systemImage: "arrow.triangle.branch")
                }
                .disabled(rebasedStore.isFetching)
                .accessibilityIdentifier("toolbar-fetch-winecx-rebased")
                .help(l10n.t(
                    "从 GitHub 获取 dappermint/winecx-gptk 上游 Rebase 发行版",
                    "Fetch dappermint/winecx-gptk upstream rebased releases from GitHub"
                ))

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
            if let unifyFeedbackText {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(unifyFeedbackText)
                            .font(.caption)
                        Spacer(minLength: 0)
                        Button {
                            self.unifyFeedbackText = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            if service.isDownloadingEngine {
                EngineDownloadProgressSection(downloadProgress: service.downloadProgressStore)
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

            // Section 2: Online Engine Catalog (WineCX 26.3, WineCX Rebased & Gcenx as peer entries)
            Section(l10n.t("在线引擎目录", "Online Engine Catalog")) {
                ForEach(service.curatedWineCXReleases) { release in
                    wineCXCatalogRow(release)
                }
                wineCXRebasedCatalogRow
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
                    "将删除 Vulmet 托管目录中的「\(engine.name)」，不会影响任何已创建的容器或游戏数据。",
                    "This will delete \"\(engine.name)\" from Vulmet's managed Engines folder. Existing containers and game files will not be affected."
                ))
            }
        }
        .confirmationDialog(
            l10n.t("切换默认 Wine 引擎", "Switch Default Wine Engine"),
            isPresented: Binding(
                get: { pendingDefaultEngine != nil },
                set: { if !$0 { pendingDefaultEngine = nil; pendingDefaultPlan = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDefaultEngine {
                let plan = pendingDefaultPlan ?? service.buildEngineMigrationPlan(store: store)
                Button(l10n.t(
                    "仅设为默认（影响跟随默认的容器与新容器）",
                    "Set Default Only (Follow-Global & New Containers)"
                )) {
                    pendingDefaultEngine = nil
                    pendingDefaultPlan = nil
                    Task { _ = await service.setDefaultWineEngine(target) }
                }
                Button(l10n.t(
                    "设为默认并将全部托管容器与已安装程序切为「跟随默认引擎」",
                    "Set Default & Switch All Managed Containers and Apps to Follow Default"
                )) {
                    pendingDefaultEngine = nil
                    pendingDefaultPlan = nil
                    Task {
                        if await service.setDefaultWineEngine(target) {
                            let res = await service.applyEngineMigrationPlan(plan, store: store)
                            unifyFeedbackText = l10n.t(
                                "已设为默认引擎，并将 \(res.containersUpdated) 个托管容器、\(res.itemsUpdated) 个程序切为「跟随默认引擎」（首次启动时自动平滑更新前缀，保留全部数据）。",
                                "Set as default and unified \(res.containersUpdated) container(s) and \(res.itemsUpdated) app(s) to follow the default engine."
                            )
                        }
                    }
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {
                pendingDefaultEngine = nil
                pendingDefaultPlan = nil
            }
        } message: {
            if let target = pendingDefaultEngine {
                let plan = pendingDefaultPlan ?? service.buildEngineMigrationPlan(store: store)
                Text(l10n.t(
                    "检测到 \(plan.containersToFollowGlobal.count) 个托管容器与 \(plan.itemsToInheritContainer.count) 个已安装程序仍绑定历史引擎路径。切为「跟随默认引擎」后，后续切换默认引擎时将自动无缝跟随并保留全部容器数据。",
                    "Detected \(plan.containersToFollowGlobal.count) managed container(s) and \(plan.itemsToInheritContainer.count) app(s) with explicit engine paths. Switching them to Follow Default keeps all prefix data intact."
                ))
                .accessibilityLabel(target.name)
            }
        }
        .confirmationDialog(
            l10n.t("统一应用默认引擎到托管容器？", "Apply Default Engine to Managed Containers?"),
            isPresented: $showUnifyConfirmation,
            titleVisibility: .visible
        ) {
            let plan = unifyPlan ?? service.buildEngineMigrationPlan(store: store)
            Button(l10n.t(
                "全部切为「跟随默认引擎」",
                "Switch All to Follow Default Engine"
            )) {
                Task {
                    let res = await service.applyEngineMigrationPlan(plan, store: store)
                    unifyFeedbackText = l10n.t(
                        "已完成归一化：\(res.containersUpdated) 个托管容器、\(res.itemsUpdated) 个程序已设为跟随默认引擎（保留全部 C 盘与存档数据）。",
                        "Unified \(res.containersUpdated) container(s) and \(res.itemsUpdated) app(s) to follow the default engine."
                    )
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            let plan = unifyPlan ?? service.buildEngineMigrationPlan(store: store)
            if plan.hasPendingChanges {
                Text(l10n.t(
                    "将把 \(plan.containersToFollowGlobal.count) 个托管容器设为「跟随全局默认」、并将 \(plan.itemsToInheritContainer.count) 个已安装程序设为「跟随所属容器」。不会修改任何 C 盘文件或存档。",
                    "Will set \(plan.containersToFollowGlobal.count) managed container(s) to Follow Global Default and \(plan.itemsToInheritContainer.count) app(s) to Follow Container. C: drive files and saves remain untouched."
                ))
            } else {
                Text(l10n.t(
                    "当前全部托管容器与程序均已设为跟随默认引擎，无需额外更改；确认后将同步检查并清理 Steam 客户端覆写。",
                    "All managed containers and apps already follow the default engine. Confirming will also normalize any explicit Steam client override."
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
        let engineUpdate = matchingComponentUpdate(for: engine)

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
                    if let engineUpdate {
                        BadgeChip(
                            text: "\(engineUpdate.currentVersion) → \(engineUpdate.latestVersion)",
                            tint: .green
                        )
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
                if let engineUpdate {
                    Button {
                        Task { _ = await service.updateComponent(engineUpdate) }
                    } label: {
                        if service.activeUpdatingComponentID == engineUpdate.componentID {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label(l10n.t("一键更新", "Update"), systemImage: "arrow.down.circle.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.isDownloadingEngine || service.activeUpdatingComponentID != nil)

                    Button(l10n.t("跳过", "Skip")) {
                        service.skipComponentUpdate(engineUpdate)
                    }
                    .controlSize(.small)
                    .help(l10n.t("跳过此版本提醒", "Skip reminder for this version"))
                }

                if !engine.isDefault {
                    Button(l10n.t("设为默认", "Set Default")) {
                        let plan = service.buildEngineMigrationPlan(store: store)
                        if plan.hasPendingChanges {
                            pendingDefaultPlan = plan
                            pendingDefaultEngine = engine
                        } else {
                            Task { _ = await service.setDefaultWineEngine(engine) }
                        }
                    }
                    .controlSize(.small)
                    .disabled(service.isDownloadingEngine)
                    .accessibilityIdentifier("set-default-engine-\(engine.engineId ?? engine.name)")
                } else {
                    Button(l10n.t("统一应用到托管容器…", "Apply to Managed Containers…")) {
                        unifyPlan = service.buildEngineMigrationPlan(store: store)
                        showUnifyConfirmation = true
                    }
                    .controlSize(.small)
                    .disabled(service.isDownloadingEngine || service.isBusy)
                    .accessibilityIdentifier("apply-default-engine-to-containers")
                    .help(l10n.t(
                        "一键将全部托管容器与已安装程序收敛为「跟随默认引擎」",
                        "Unify all managed containers and installed apps to follow the default engine"
                    ))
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
                    .help(l10n.t("从 Vulmet 移除此托管引擎", "Remove this managed engine from Vulmet"))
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
                        "只读外部引擎受保护，无法从 Vulmet 删除",
                        "Read-only external engine is protected and cannot be removed from Vulmet"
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

    // MARK: - Section 2 Peer Entry B: WineCX Upstream Rebased (dappermint/winecx-gptk)

    @ViewBuilder
    private var wineCXRebasedCatalogRow: some View {
        let rebasedUpdate = service.componentUpdate(for: .wineCXRebased)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.teal)
                    .padding(.top, 2)
                ContainerFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                    Text(l10n.t(
                        "WineCX 上游 Rebase (\(WineCXRebasedCatalog.repository))",
                        "WineCX Upstream Rebase (\(WineCXRebasedCatalog.repository))"
                    ))
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
                    BadgeChip(text: "WineCX Rebased", tint: .teal)
                        .fixedSize(horizontal: true, vertical: false)
                    BadgeChip(text: "LGPL-2.1+", tint: .secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    BadgeChip(text: l10n.t("可选", "Optional"), tint: .secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    if hasInstalledRebased {
                        BadgeChip(text: l10n.t("已安装", "Installed"), tint: .accentColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if let rebasedUpdate {
                        BadgeChip(
                            text: "\(rebasedUpdate.currentVersion) → \(rebasedUpdate.latestVersion)",
                            tint: .green
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                Spacer(minLength: 8)
                if let rebasedUpdate {
                    Button {
                        Task { _ = await service.updateComponent(rebasedUpdate) }
                    } label: {
                        Label(l10n.t("一键更新", "Update"), systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.isDownloadingEngine || service.activeUpdatingComponentID != nil)
                }
                Button {
                    rebasedReleasesExpanded = true
                    Task { await rebasedStore.fetchReleases(using: service) }
                } label: {
                    if rebasedStore.isFetching {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.small)
                            Text(l10n.t("拉取中…", "Fetching…"))
                        }
                    } else {
                        Label(
                            rebasedStore.releases.isEmpty
                                ? l10n.t("拉取列表", "Fetch Releases")
                                : l10n.t("刷新列表", "Refresh Releases"),
                            systemImage: "arrow.clockwise.circle"
                        )
                    }
                }
                .controlSize(.small)
                .disabled(rebasedStore.isFetching)
                .accessibilityIdentifier("fetch-winecx-rebased-button")
            }

            Text(l10n.t(
                "将 CrossOver 26.3 补丁集（msync + D3DMetal ABI）Rebase 至上游较新 Wine 11.x，原生 x86_64 可重定位构建，适用于 macOS 26+，可与 WineCX 26.3 并存并按需选用。",
                "Rebases the CrossOver 26.3 patchset (msync + D3DMetal ABI) onto newer upstream Wine 11.x. Native x86_64 relocatable build for macOS 26+, coexists alongside WineCX 26.3 for on-demand selection."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if let err = rebasedStore.lastError, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if rebasedStore.releases.isEmpty {
                Text(l10n.t(
                    "点击「拉取列表」从 GitHub 获取 \(WineCXRebasedCatalog.repository) 发行版（含 Libraries.tar.gz，安装后仅加入已安装列表，不覆盖当前默认引擎）。",
                    "Click \"Fetch Releases\" to load \(WineCXRebasedCatalog.repository) releases from GitHub (includes Libraries.tar.gz; installing preserves your current default engine)."
                ))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            } else {
                DisclosureGroup(
                    l10n.t(
                        "可用发行版（\(rebasedStore.releases.count)）",
                        "Available Releases (\(rebasedStore.releases.count))"
                    ),
                    isExpanded: $rebasedReleasesExpanded
                ) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(rebasedStore.releases) { release in
                                let installed = rebasedStore.isInstalled(release, in: service.detectedWineEngines)
                                let relCaps = release.capabilities
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(release.tagName)
                                            .font(.caption.weight(.semibold).monospaced())
                                            .lineLimit(1)
                                        if let hint = release.upstreamWineVersionHint, !hint.isEmpty {
                                            BadgeChip(text: "Wine \(hint)", tint: .green)
                                        }
                                        if let published = release.publishedAt, published.count >= 10 {
                                            Text(String(published.prefix(10)))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        if release.prerelease {
                                            BadgeChip(text: l10n.t("预览", "Pre"), tint: .orange)
                                        }
                                        if installed {
                                            BadgeChip(text: l10n.t("已安装", "Installed"), tint: .accentColor)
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
                                                    _ = await rebasedStore.downloadAndInstall(
                                                        release,
                                                        asset: asset,
                                                        backend: service,
                                                        setAsDefault: false
                                                    )
                                                }
                                            } label: {
                                                if installed {
                                                    Label(l10n.t("已安装", "Installed"), systemImage: "checkmark.circle.fill")
                                                } else if rebasedStore.installingTag == release.tagName {
                                                    Label(l10n.t("安装中…", "Installing…"), systemImage: "arrow.down.circle")
                                                } else {
                                                    Label(l10n.t("下载安装", "Install"), systemImage: "arrow.down.circle")
                                                }
                                            }
                                            .controlSize(.mini)
                                            .disabled(service.isDownloadingEngine || installed)
                                            .accessibilityIdentifier("install-winecx-rebased-\(release.tagName)")
                                        }
                                        .padding(.leading, 8)
                                    }
                                }
                                .padding(.vertical, 4)
                                if release.id != rebasedStore.releases.last?.id {
                                    Divider()
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxHeight: 240)
                }
                .font(.caption.weight(.medium))
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Section 2 Peer Entry C: Gcenx macOS_Wine_builds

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
                if let gcenxUpdate = service.componentUpdate(for: .wineGcenx) {
                    BadgeChip(
                        text: "\(gcenxUpdate.currentVersion) → \(gcenxUpdate.latestVersion)",
                        tint: .green
                    )
                }
                Spacer()
                if let gcenxUpdate = service.componentUpdate(for: .wineGcenx) {
                    Button {
                        Task { _ = await service.updateComponent(gcenxUpdate) }
                    } label: {
                        Label(l10n.t("一键更新", "Update"), systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.isDownloadingEngine || service.activeUpdatingComponentID != nil)
                }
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
        ContainerFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
            ForEach(badges, id: \.self) { label in
                BadgeChip(text: label, tint: capabilityBadgeTint(label))
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func capabilityBadgeTint(_ label: String) -> Color {
        switch label {
        case "WineCX Rebased": return .mint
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
        case .custom: return "wrench.and.screwdriver.fill"
        }
    }

    private func flavorTint(_ flavor: WineEngineFlavor) -> Color {
        switch flavor {
        case .winecx: return .green
        case .gcenx: return .blue
        case .custom: return .secondary
        }
    }

    private func engineDisplayTitle(_ engine: WineEngineInfo) -> String {
        let ver = engine.version.trimmingCharacters(in: .whitespacesAndNewlines)
        if ver.isEmpty || engine.name.localizedCaseInsensitiveContains(ver) {
            return engine.name
        }
        return "\(engine.name) · \(formattedVersionTag(ver))"
    }

    private func engineCapabilitiesSummary(_ engine: WineEngineInfo) -> String {
        var parts: [String] = ["x86_64"]
        if !engine.version.isEmpty {
            parts.append(formattedVersionTag(engine.version))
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

    private func formattedVersionTag(_ raw: String) -> String {
        DoctorPresentation.formatEngineVersion(raw)
    }

    private func matchingComponentUpdate(for engine: WineEngineInfo) -> ComponentUpdateItem? {
        let isRebased = engine.resolvedCapabilities.channel == .winecxPatched
            || (engine.engineId?.lowercased().hasPrefix("winecx-rebased-") == true)
            || engine.wineRoot.lowercased().contains("/winecx-rebased-")
        if isRebased, let update = service.componentUpdate(for: .wineCXRebased) {
            let tag = ComponentVersionComparator.extractWineCXRebasedTag(
                engineId: engine.engineId,
                wineRoot: engine.wineRoot,
                fallbackVersion: engine.version
            )
            if tag.caseInsensitiveCompare(update.currentVersion) == .orderedSame {
                return update
            }
        }
        if engine.engineFlavor == .gcenx, let update = service.componentUpdate(for: .wineGcenx) {
            let ver = engine.version.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = engine.engineId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if ver.caseInsensitiveCompare(update.currentVersion) == .orderedSame
                || id.caseInsensitiveCompare(update.currentVersion) == .orderedSame
                || engine.name.caseInsensitiveCompare(update.currentVersion) == .orderedSame {
                return update
            }
        }
        return nil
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

private struct EngineDownloadProgressSection: View {
    @ObservedObject var downloadProgress: DownloadProgressStore
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        Section(l10n.t("下载与安装进度", "Download & Install Progress")) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(downloadProgress.downloadStatusText.isEmpty
                         ? l10n.t("正在准备 Wine 引擎…", "Preparing Wine engine…")
                         : downloadProgress.downloadStatusText)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Text("\(Int((downloadProgress.downloadProgress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: downloadProgress.downloadProgress, total: 1)
                    .progressViewStyle(.linear)
            }
            .padding(.vertical, 2)
        }
    }
}
