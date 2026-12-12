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
                    title: l10n.t("原生性能监控浮层", "Native Performance HUD"),
                    systemImage: "gauge.with.dots.needle.67percent"
                ) {
                    HUDSettingsSectionContent(hudManager: service.hudManager)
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
            }
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

private struct HUDSettingsSectionContent: View {
    @ObservedObject var hudManager: PerformanceHUDManager
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ContainerLabeledRow(l10n.t("显示档位", "Display Mode")) {
                Picker("", selection: $hudManager.globalMode) {
                    ForEach(HUDDisplayMode.allCases) { mode in
                        Text(mode.title(l10n)).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
            }

            Divider()

            ContainerLabeledRow(l10n.t("停靠位置", "Screen Corner")) {
                Picker("", selection: $hudManager.corner) {
                    ForEach(HUDCorner.allCases) { corner in
                        Text(corner.title(l10n)).tag(corner)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("在桌面上实时预览性能浮层", "Live Preview Overlay on Desktop"),
                subtitle: l10n.t(
                    "1 Hz 轮询，点击穿透；快捷键 ⇧⌘O 切换档位 · ⌥⇧⌘O 切换角落",
                    "1 Hz polling, click-through; shortcuts ⇧⌘O cycle mode · ⌥⇧⌘O cycle corner"
                )
            ) {
                Toggle("", isOn: $hudManager.isPreviewEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }
}
