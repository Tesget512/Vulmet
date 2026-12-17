import AppKit
import VulmetKit
import SwiftUI

struct GeneralSettingsView: View {
    @ObservedObject var service: BackendService
    let store: LibraryStore
    let onSelectSection: (SettingsSection) -> Void
    @EnvironmentObject private var l10n: L10n
    @AppStorage(VulmetDefaults.Keys.menuBarEnabled) private var menuBarEnabled = true

    private var supportPath: String {
        VulmetPaths.supportDirectory().path
    }

    private var installedD3DMetalLayer: GraphicsLayerStatus? {
        service.graphicsLayers.first(where: {
            $0.kind == ManagedLayerKind.d3dmetal.rawValue && $0.installed
        })
    }

    private var installedAccelVKLayer: GraphicsLayerStatus? {
        service.graphicsLayers.first(where: {
            $0.kind == ManagedLayerKind.accelvk.rawValue && $0.installed
        })
    }

    private var graphicsStackSummary: GeneralGraphicsStackSummary {
        DoctorPresentation.graphicsStackSummary(
            accelVKInstalled: service.isAccelVKInstalled,
            accelVKStackComplete: service.isAccelVKStackComplete,
            accelVKVersion: installedAccelVKLayer?.version,
            d3dMetalInstalled: service.isD3DMetalAvailable,
            d3dMetalVersion: installedD3DMetalLayer?.version,
            airconvVersion: service.doctorResponse?.airconvVersion
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ContainerSectionCard(
                    title: l10n.t("界面与语言", "Interface & Language"),
                    systemImage: "globe"
                ) {
                    ContainerLabeledRow(
                        l10n.t("界面语言", "Interface Language"),
                        subtitle: l10n.t(
                            "切换界面语言会立即生效，并在启动 Steam 时自动同步客户端显示语言。",
                            "Applies immediately across Vulmet and synchronizes Steam client language on launch."
                        )
                    ) {
                        Picker("", selection: $l10n.language) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.displayName).tag(lang)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }

                    Divider()

                    ContainerLabeledRow(
                        l10n.t("菜单栏常驻快捷控制", "Menu Bar Quick Controls"),
                        subtitle: l10n.t(
                            "在 macOS 顶部菜单栏显示 Vulmet 图标，一键启动最近 5 个游戏、停止运行中程序或切换性能浮层。",
                            "Show a lightweight Vulmet icon in the macOS menu bar to launch recent games, stop running apps, or switch HUD mode."
                        )
                    ) {
                        Toggle("", isOn: $menuBarEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                ContainerSectionCard(
                    title: l10n.t("运行环境", "Runtime Environment"),
                    systemImage: "cpu"
                ) {
                    ContainerLabeledRow(l10n.t("目标平台", "Platform")) {
                        Text("macOS 26 x86_64 · Metal 3")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    ContainerLabeledRow(l10n.t("默认图形后端", "Default Graphics Backend")) {
                        HStack(spacing: 6) {
                            Text(service.recommendedDefaultBackend(isElectron: false).title(l10n))
                                .font(.caption.weight(.medium))
                            if service.rdnaDetection.isAMDRDNA {
                                BadgeChip(text: "AMD RDNA", tint: .green)
                            }
                            if service.nvidiaDetection.hasNVIDIAGPU {
                                BadgeChip(
                                    text: service.isNVIDIANVKReady ? "NVIDIA NVK (Beta)" : "NVIDIA GPU",
                                    tint: service.isNVIDIANVKReady ? .green : .orange
                                )
                            }
                        }
                    }

                    Divider()

                    let stackSummary = graphicsStackSummary
                    ContainerLabeledRow(
                        l10n.t("图形转译栈", "Graphics Stack"),
                        subtitle: l10n.t(stackSummary.zhD3DMetalStatus, stackSummary.enD3DMetalStatus)
                    ) {
                        HStack(spacing: 8) {
                            if service.isAccelVKInstalled || service.isAccelVKStackComplete {
                                StatusPill(
                                    label: l10n.t(stackSummary.zhAccelVKStatus, stackSummary.enAccelVKStatus),
                                    ok: stackSummary.accelVKReady
                                )
                                if let zhBadge = stackSummary.zhAccelVKVersionBadge,
                                   let enBadge = stackSummary.enAccelVKVersionBadge {
                                    BadgeChip(text: l10n.t(zhBadge, enBadge), tint: .blue)
                                }
                            } else if service.isNVIDIANVKReady {
                                StatusPill(
                                    label: l10n.t("NVIDIA NVK (Beta) 已就绪", "NVIDIA NVK (Beta) Ready"),
                                    ok: true
                                )
                            } else if stackSummary.d3dMetalInstalled {
                                StatusPill(
                                    label: l10n.t("D3DMetal-x86 已就绪", "D3DMetal-x86 Ready"),
                                    ok: true
                                )
                            } else {
                                Text(l10n.t("仅内置 WineD3D（可选）", "WineD3D Only (Optional)"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button(l10n.t("管理…", "Manage…")) {
                                onSelectSection(.layers)
                            }
                            .controlSize(.small)
                        }
                    }

                    Divider()

                    ContainerLabeledRow(l10n.t("默认 Wine 引擎", "Default Wine Engine")) {
                        HStack(spacing: 8) {
                            if let preferred = service.preferredWineEngine {
                                let formattedVersion = DoctorPresentation.formatEngineVersion(preferred.version)
                                Text(formattedVersion.isEmpty ? preferred.name : "\(preferred.name) · \(formattedVersion)")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            } else {
                                Text(l10n.t("未安装", "Not Installed"))
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            Button(l10n.t("管理…", "Manage…")) {
                                onSelectSection(.engines)
                            }
                            .controlSize(.small)
                        }
                    }

                    Divider()

                    ContainerLabeledRow(l10n.t("APFS 容器模板", "APFS Container Templates")) {
                        Text(l10n.t(
                            "\(service.containerTemplateCount) 个已就绪模板",
                            "\(service.containerTemplateCount) ready template(s)"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                ContainerSectionCard(
                    title: l10n.t("Vulkan 性能监控浮层", "Vulkan Performance HUD"),
                    systemImage: "gauge.with.dots.needle.67percent"
                ) {
                    HUDSettingsSectionContent(hudManager: service.hudManager)
                }

                ContainerSectionCard(
                    title: l10n.t("AMD FSR 4 能力驱动超分", "AMD FSR 4 Capability-Driven Upscaling"),
                    systemImage: "sparkles"
                ) {
                    FSR4SettingsSectionContent(service: service)
                }

                ContainerSectionCard(
                    title: l10n.t("Steam 兼容与网络", "Steam Compatibility & Network"),
                    systemImage: "network"
                ) {
                    let defaultSteamBackendKind = GraphicsBackendKind(
                        rawValue: service.recommendedDefaultBackend(isElectron: false).rawValue
                    ) ?? .wine
                    let effectiveSteamPolicy = SteamWebViewPolicy.resolve(
                        backend: defaultSteamBackendKind,
                        antiFlickerEnabled: service.globalSteamAntiFlicker
                    )
                    ContainerLabeledRow(
                        l10n.t("Steam 客户端防闪烁", "Steam Client Anti-Flicker"),
                        subtitle: effectiveSteamPolicy.summaryLabel(isChinese: l10n.language == .zhHans)
                    ) {
                        Toggle("", isOn: $service.globalSteamAntiFlicker)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    Divider()

                    let managedSteamPrefix = service.prefixes.first(where: {
                        ContainerProcessMonitor.normalizePrefixPath($0.path)
                            == ContainerProcessMonitor.normalizePrefixPath(service.managedSteamPrefixURL.path)
                    })
                    let activeProxyMode = managedSteamPrefix?.networkProxyMode ?? ContainerProxyPolicy.defaultMode
                    ContainerLabeledRow(
                        l10n.t("容器默认代理边界", "Container Proxy Boundary"),
                        subtitle: l10n.t(activeProxyMode.descriptionZH, activeProxyMode.descriptionEN)
                    ) {
                        BadgeChip(
                            text: l10n.t(activeProxyMode.labelZH, activeProxyMode.labelEN),
                            tint: activeProxyMode == .inheritSystem ? .orange : .green
                        )
                    }

                    Divider()

                    ContainerLabeledRow(l10n.t("Steam UI 缩放倍率", "Steam UI Scaling")) {
                        Picker("", selection: $service.globalSteamUIScale) {
                            ForEach(SteamUIScaleMode.allCases) { mode in
                                Text(l10n.t(mode.localizedLabelZH, mode.localizedLabelEN))
                                    .tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }

                    Divider()

                    ContainerLabeledRow(l10n.t("/etc/hosts Steam 反代", "/etc/hosts Steam Loopback")) {
                        HStack(spacing: 8) {
                            if service.steamHostsStatus.detected {
                                StatusPill(
                                    label: service.steamHostsStatus.markerHint
                                        ?? l10n.t("已检测到 \(service.steamHostsStatus.matchedCount) 条", "\(service.steamHostsStatus.matchedCount) entries"),
                                    ok: true
                                )
                            } else {
                                Text(l10n.t("未检测到回环反代", "Not Detected"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button(l10n.t("重启 Steam（应用网络/hosts）", "Restart Steam (Apply Network/hosts)")) {
                                Task { await service.restartSteamForNetworkChange(store: store) }
                            }
                            .controlSize(.small)
                        }
                    }
                }

                ContainerSectionCard(
                    title: l10n.t("数据目录", "Data Storage"),
                    systemImage: "folder"
                ) {
                    ContainerLabeledRow(l10n.t("Vulmet 数据根", "Vulmet Data Root")) {
                        HStack(spacing: 8) {
                            Text(supportPath)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                            Button(l10n.t("在访达中显示", "Reveal")) {
                                service.revealInFinder(path: supportPath)
                            }
                            .controlSize(.small)
                        }
                    }
                }

                ContainerSectionCard(
                    title: l10n.t("软件更新", "Software Updates"),
                    systemImage: "arrow.down.circle"
                ) {
                    AppUpdateSectionContent(service: service)
                }

                ContainerSectionCard(
                    title: l10n.t("组件自动更新", "Component Updates"),
                    systemImage: "shippingbox.and.arrow.backward"
                ) {
                    ComponentUpdateSectionContent(
                        service: service,
                        onSelectSection: onSelectSection
                    )
                }
            }
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ComponentUpdateSectionContent: View {
    @ObservedObject var service: BackendService
    let onSelectSection: (SettingsSection) -> Void
    @EnvironmentObject private var l10n: L10n
    @AppStorage(VulmetDefaults.Keys.autoCheckComponentUpdates) private var autoCheckComponentUpdates = true

    private var lastCheckedText: String {
        guard let date = service.lastComponentUpdateCheckAt else {
            return l10n.t("尚未检查", "Not checked yet")
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return l10n.t(
            "上次检查：\(formatter.string(from: date))",
            "Last checked: \(formatter.string(from: date))"
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ContainerLabeledRow(
                l10n.t("启动时自动检查组件更新", "Automatically Check Component Updates on Launch"),
                subtitle: l10n.t(
                    "仅检查已安装的 Wine 引擎、AccelVK、翻译层与适配的 NVIDIA NVK，默认每 12 小时静默检查一次并使用 ETag 条件请求节省配额。",
                    "Checks only installed Wine engines, AccelVK, translation layers, and applicable NVIDIA NVK in the background every 12 hours using ETag conditional requests."
                )
            ) {
                Toggle("", isOn: $autoCheckComponentUpdates)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("已安装组件状态", "Installed Components Status"),
                subtitle: lastCheckedText
            ) {
                HStack(spacing: 8) {
                    if !service.availableComponentUpdates.isEmpty {
                        BadgeChip(
                            text: l10n.t(
                                "\(service.availableComponentUpdates.count) 个可更新",
                                "\(service.availableComponentUpdates.count) available"
                            ),
                            tint: .green
                        )
                    }
                    Button {
                        Task { await service.checkForComponentUpdates(force: true, silent: false) }
                    } label: {
                        if service.isCheckingComponentUpdates {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label(
                                l10n.t("立即检查组件更新", "Check Component Updates Now"),
                                systemImage: "arrow.clockwise"
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(service.isCheckingComponentUpdates)
                }
            }

            if service.isCheckingComponentUpdates {
                Text(l10n.t("正在检查已安装组件的上游版本…", "Checking upstream releases for installed components…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let err = service.componentUpdateCheckError, !err.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(err, "Unable to reach GitHub or mirrors; keeping cached status."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if service.availableComponentUpdates.isEmpty && service.lastComponentUpdateCheckAt != nil {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(l10n.t("所有已安装组件均为最新版本。", "All installed components are up to date."))
                        .font(.caption)
                }
            }

            if !service.availableComponentUpdates.isEmpty {
                Divider()
                ForEach(service.availableComponentUpdates) { update in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(l10n.t(update.componentID.displayNameZH, update.componentID.displayNameEN))
                                    .font(.caption.weight(.semibold))
                                BadgeChip(
                                    text: "\(update.currentVersion) → \(update.latestVersion)",
                                    tint: .green
                                )
                            }
                            Text(update.componentID.githubRepo)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 8)
                        if service.activeUpdatingComponentID == update.componentID {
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
                                    systemImage: update.canOneClickInstall ? "arrow.down.circle.fill" : "safari"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(service.activeUpdatingComponentID != nil || service.isInstallingLayer || service.isDownloadingEngine)
                        }
                        Button(l10n.t("跳过此版本", "Skip")) {
                            service.skipComponentUpdate(update)
                        }
                        .controlSize(.small)
                        Button(l10n.t("定位", "Manage")) {
                            onSelectSection(update.settingsSection)
                        }
                        .controlSize(.small)
                    }
                }
            }

            if !service.skippedComponentVersions.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Text(l10n.t(
                        "已跳过 \(service.skippedComponentVersions.count) 个组件版本提醒。",
                        "\(service.skippedComponentVersions.count) component version reminder(s) skipped."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button(l10n.t("恢复已跳过版本", "Reset Skipped")) {
                        service.clearAllSkippedComponentVersions()
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

private struct AppUpdateSectionContent: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject private var l10n: L10n
    @AppStorage(VulmetDefaults.Keys.autoCheckUpdates) private var autoCheckUpdates = true

    private var currentVersion: String {
        AppUpdateChecker.currentAppVersion()
    }

    private var isChecking: Bool {
        if case .checking = service.appUpdateStatus { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ContainerLabeledRow(
                l10n.t("启动时自动检查更新", "Automatically Check for Updates on Launch"),
                subtitle: l10n.t(
                    "启动后在后台检查新版本，不打扰当前操作。",
                    "Checks for new releases in the background after launch."
                )
            ) {
                Toggle("", isOn: $autoCheckUpdates)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("当前版本", "Current Version"),
                subtitle: l10n.t(
                    "来源：GitHub Releases (\(AppUpdateChecker.repository))",
                    "Source: GitHub Releases (\(AppUpdateChecker.repository))"
                )
            ) {
                HStack(spacing: 8) {
                    Text(currentVersion)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await service.checkForAppUpdates() }
                    } label: {
                        if isChecking {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label(l10n.t("检查更新", "Check for Updates"), systemImage: "arrow.clockwise")
                        }
                    }
                    .controlSize(.small)
                    .disabled(isChecking || service.appUpdateInstallState.isBusy)
                }
            }

            switch service.appUpdateStatus {
            case .idle:
                EmptyView()
            case .checking:
                Text(l10n.t("正在检查 GitHub Releases…", "Checking GitHub Releases…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case let .upToDate(_, latest, releaseURL):
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(l10n.t("已是最新版本（\(latest)）。", "You are up to date (\(latest))."))
                        .font(.caption)
                    Spacer()
                    if let releaseURL {
                        Button(l10n.t("查看发布页", "View Release")) {
                            NSWorkspace.shared.open(releaseURL)
                        }
                        .controlSize(.small)
                    }
                }
            case let .updateAvailable(_, latest, releaseURL, downloadURL, _, sha256URL, assetName, _):
                Divider()
                let supportsInAppUpdate = (downloadURL != nil
                    && sha256URL != nil
                    && (assetName ?? downloadURL?.lastPathComponent ?? "").lowercased().hasSuffix(".zip"))
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.up.circle.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(l10n.t("发现新版本 \(latest)", "Update available: \(latest)"))
                            .font(.caption.weight(.semibold))
                        Spacer()
                        switch service.appUpdateInstallState {
                        case .readyToInstall(let stagedVer, _, _, _) where stagedVer == latest:
                            Button {
                                service.installPreparedAppUpdateAndRelaunch()
                            } label: {
                                Label(
                                    l10n.t("立即安装并重启", "Install & Relaunch Now"),
                                    systemImage: "arrow.triangle.2.circlepath.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        case .downloading, .verifying, .installing:
                            ProgressView()
                                .controlSize(.small)
                        default:
                            if supportsInAppUpdate {
                                Button {
                                    Task { await service.downloadAndPrepareAppUpdate() }
                                } label: {
                                    Label(
                                        l10n.t("下载更新", "Download Update"),
                                        systemImage: "arrow.down.circle.fill"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            } else if let downloadURL {
                                Button(l10n.t("下载更新", "Download")) {
                                    NSWorkspace.shared.open(downloadURL)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        Button(l10n.t("查看发布页", "View Release")) {
                            NSWorkspace.shared.open(releaseURL)
                        }
                        .controlSize(.small)
                    }

                    AppUpdateInstallProgressView(
                        installState: service.appUpdateInstallState,
                        progressStore: service.downloadProgressStore
                    )
                }
            case let .noReleasesYet(_, releasesPageURL):
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.secondary)
                    Text(l10n.t("仓库暂未发布正式 Release。", "No published GitHub releases found yet."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l10n.t("打开发布页", "Open Releases")) {
                        NSWorkspace.shared.open(releasesPageURL)
                    }
                    .controlSize(.small)
                }
            case let .failed(_, message, releasesPageURL):
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t("检查失败：\(message)", "Update check failed: \(message)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button(l10n.t("打开发布页", "Open Releases")) {
                        NSWorkspace.shared.open(releasesPageURL)
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

private struct AppUpdateInstallProgressView: View {
    let installState: AppUpdateInstallState
    @ObservedObject var progressStore: DownloadProgressStore
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        switch installState {
        case .idle:
            EmptyView()
        case .downloading, .verifying:
            let prog = progressStore.appUpdate
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: prog.progress)
                    .progressViewStyle(.linear)
                HStack(spacing: 8) {
                    Text(prog.statusText.isEmpty
                         ? l10n.t("正在准备下载更新…", "Preparing update download…")
                         : prog.statusText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if !prog.sourceLabel.isEmpty {
                        Text(prog.sourceLabel)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case let .readyToInstall(version, _, _, _):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(.green)
                Text(l10n.t(
                    "\(version) 已就绪，点击「立即安装并重启」应用更新。",
                    "\(version) is ready. Click Install & Relaunch to update."
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        case .installing(let version):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(l10n.t("正在安装 \(version) 并重启 Vulmet…", "Installing \(version) and relaunching Vulmet…"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case let .failed(_, message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }
}

private struct FSR4SettingsSectionContent: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject private var l10n: L10n

    private var probeDecision: FSR4ProbeDecision? {
        service.fsr4StackStatus?.probe
    }

    private var tierBadgeText: String {
        guard let probe = probeDecision else {
            return service.isAccelVKInstalled
                ? l10n.t("正在探测 GPU 能力…", "Probing GPU capabilities…")
                : l10n.t("需先安装 AccelVK", "Install AccelVK first")
        }
        switch probe.tier {
        case .tier4FP8:
            return "RDNA 4 · fp8 + MLFG"
        case .tier3INT8:
            let m = probe.recommendedModel?.rawValue ?? "int8"
            return "RDNA 3 · \(m)"
        case .tier2INT8RDNA2:
            return l10n.t("RDNA 2 · int8_rdna2（沿用 FSR 3.1 帧生成）", "RDNA 2 · int8_rdna2 (FSR 3.1 FG)")
        case .tier0Unsupported:
            return l10n.t("不支持 · 自动安全回退", "Unsupported · Safe Auto-Fallback")
        }
    }

    private var tierBadgeTint: Color {
        guard let probe = probeDecision else { return .secondary }
        return probe.tier.isSupported ? .green : .orange
    }

    private var componentsReadySummary: String {
        guard let st = service.fsr4StackStatus else {
            return l10n.t("尚未检查 FSR 4 运行时组件", "FSR 4 runtime components not inspected yet")
        }
        let shimOK = st.shimAmdxc64.installed ? "amdxc64 ✓" : "amdxc64 ✗"
        let ffxOK = st.ffx412Upscaler.installed ? "FFX 2.4.0 (4.1.2) ✓" : "FFX 2.4.0 ✗"
        let optiOK = st.optiScaler.installed ? "OptiScaler \(st.optiScaler.version ?? "✓") ✓" : "OptiScaler ✗"
        return "\(shimOK) · \(ffxOK) · \(optiOK)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ContainerLabeledRow(
                l10n.t("GPU 能力档位探测", "GPU Capability Tier"),
                subtitle: probeDecision?.capabilities.deviceName
                    ?? service.fsr4StackStatus?.probeError
                    ?? l10n.t("基于 Vulkan 运行时扩展自动分级（零 device_id 硬编码）。", "Auto-classified from live Vulkan capabilities (zero device_id hardcoding).")
            ) {
                HStack(spacing: 8) {
                    BadgeChip(text: tierBadgeText, tint: tierBadgeTint)
                    Button {
                        Task { await service.refreshFSR4Status() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help(l10n.t("重新探测 GPU 能力与组件状态", "Re-probe GPU capabilities & runtime status"))
                }
            }

            if let probe = probeDecision, !probe.tier.isSupported {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "shield.checkmark.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "当前显卡为 Tier 0（RDNA 1 / Vega / Polaris 或非 AMD GPU），缺少 FSR 4 必需的硬件能力。Vulmet 默认绝不触发 FSR 4 / OptiScaler 注入，自动零崩溃回退至游戏原生 FSR 3.1 / 抗锯齿。",
                        "Current GPU is Tier 0 (RDNA 1 / Vega / Polaris or non-AMD) without required FSR 4 capabilities. Vulmet never injects FSR 4 / OptiScaler by default and safely falls back to native upscaling."
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("运行时组件就绪状态", "Runtime Components"),
                subtitle: componentsReadySummary
            ) {
                Button {
                    Task { _ = await service.prepareFSR4Runtime(force: false) }
                } label: {
                    if service.isPreparingFSR4 {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(l10n.t("一键准备组件", "Prepare Runtime"), systemImage: "arrow.down.circle")
                    }
                }
                .controlSize(.small)
                .disabled(service.isPreparingFSR4)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("默认 FSR 4 升级模式", "Default FSR 4 Upgrade Mode"),
                subtitle: l10n.t(
                    "自动：模块化 FSR 3.1 走零注入原生接管，旧版 FSR / DLSS / XeSS 自动走可逆 OptiScaler 替换。",
                    "Auto: zero-injection native upgrade for modular FSR 3.1; reversible OptiScaler for legacy FSR / DLSS / XeSS."
                )
            ) {
                Picker("", selection: $service.globalFSR4Config.mode) {
                    Text(l10n.t("自动 (Auto)", "Auto")).tag(FSR4Mode.auto)
                    Text(l10n.t("仅原生接管 (Native)", "Native Only")).tag(FSR4Mode.native)
                    Text(l10n.t("OptiScaler 替换", "OptiScaler")).tag(FSR4Mode.optiscaler)
                    Text(l10n.t("关闭 (Off)", "Off")).tag(FSR4Mode.off)
                }
                .labelsHidden()
                .frame(width: 210)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("OptiScaler / FSR 4 信息水印", "FSR 4 / OptiScaler Watermark"),
                subtitle: l10n.t(
                    "默认关闭；开启后在游戏画面显示 FSR4 / FSR4-i8-2 模型与缩放核验水印。",
                    "Off by default; enable to show the FSR4 / FSR4-i8-2 verification watermark on screen."
                )
            ) {
                Toggle("", isOn: $service.globalFSR4Config.watermark)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("模型档位覆写", "Model Tier Override"),
                subtitle: l10n.t(
                    "推荐保持自动探测（按 GPU 能力自动选择 fp8 / int8 / int8_rdna2）。",
                    "Auto recommended (selects fp8 / int8 / int8_rdna2 based on Vulkan capabilities)."
                )
            ) {
                Picker("", selection: $service.globalFSR4Config.model) {
                    Text(l10n.t("自动探测 (Auto)", "Auto")).tag(FSR4Model.auto)
                    Text("fp8 (RDNA 4)").tag(FSR4Model.fp8)
                    Text("int8 (RDNA 3)").tag(FSR4Model.int8)
                    Text("int8_lite (iGPU)").tag(FSR4Model.int8Lite)
                    Text("int8_rdna2 (RDNA 2)").tag(FSR4Model.int8Rdna2)
                }
                .labelsHidden()
                .frame(width: 210)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("帧生成策略 (MLFG)", "Frame Generation (MLFG)"),
                subtitle: l10n.t(
                    "自动：仅在 RDNA 4 FP8 开启 MLFG，RDNA 2/3 自动关闭并沿用原生 FSR 3.1 帧生成。",
                    "Auto: enables MLFG on RDNA 4 FP8 only; keeps native FSR 3.1 FG on RDNA 2/3."
                )
            ) {
                Picker("", selection: $service.globalFSR4Config.mlfg) {
                    Text(l10n.t("自动 (Auto)", "Auto")).tag(FSR4MLFGMode.auto)
                    Text(l10n.t("开启 (On)", "On")).tag(FSR4MLFGMode.on)
                    Text(l10n.t("关闭 (Off)", "Off")).tag(FSR4MLFGMode.off)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 240)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("OptiScaler 接管输入源", "OptiScaler Input Source"),
                subtitle: l10n.t(
                    "控制 OptiScaler 优先截获的游戏中超分接口（自动 / DLSS / XeSS / FSR）。",
                    "Selects which upscaler inputs OptiScaler hooks (Auto / DLSS / XeSS / FSR)."
                )
            ) {
                Picker("", selection: $service.globalFSR4Config.optiScalerInput) {
                    Text(l10n.t("自动 (Auto)", "Auto")).tag(OptiScalerInputMode.auto)
                    Text("DLSS").tag(OptiScalerInputMode.dlss)
                    Text("XeSS").tag(OptiScalerInputMode.xess)
                    Text("FSR").tag(OptiScalerInputMode.fsr)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 260)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("OptiScaler 菜单 Overlay (OverlayMenu)", "OptiScaler Menu Overlay (OverlayMenu)"),
                subtitle: l10n.t(
                    "高级：默认关闭以避免 OptiInput 钩子干扰部分游戏的手柄或键盘输入；需要按 Insert 调出菜单时再开启。",
                    "Advanced: off by default so OptiInput hooks do not interfere with gamepad/keyboard input; enable to use Insert menu."
                )
            ) {
                Toggle("", isOn: $service.globalFSR4Config.optiScalerOverlayMenu)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("OptiScaler DXGI 伪装 (Dxgi)", "OptiScaler DXGI Spoofing (Dxgi)"),
                subtitle: l10n.t(
                    "高级：部分游戏（如虚幻 5 标题）遇贴图或阴影异常时，可在此切换为「关闭」禁用 DXGI 伪装。",
                    "Advanced: set to Off if a title shows texture or shadow artifacts under DXGI adapter spoofing."
                )
            ) {
                Picker("", selection: $service.globalFSR4Config.optiScalerDxgiSpoof) {
                    Text(l10n.t("自动 (Auto)", "Auto")).tag(OptiScalerDxgiSpoofMode.auto)
                    Text(l10n.t("强制开启 (On)", "On")).tag(OptiScalerDxgiSpoofMode.on)
                    Text(l10n.t("关闭 (Off)", "Off")).tag(OptiScalerDxgiSpoofMode.off)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 240)
            }
        }
        .task {
            await service.refreshFSR4Status()
        }
    }
}
