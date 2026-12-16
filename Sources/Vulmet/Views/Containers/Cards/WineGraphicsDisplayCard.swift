import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Level 1: Graphics Layer & Display

struct WineGraphicsDisplayCard: View {
    @ObservedObject var service: BackendService
    let prefix: PrefixSummary
    @Binding var selectedWinver: PrefixWinverOption
    @Binding var selectedDPI: Int
    let retinaDisplayValue: Bool
    let isApplyingRetina: Bool
    let onToggleRetina: (Bool) -> Void
    let onApplyDisplayPreset: (ContainerDisplayPreset) -> Void
    @EnvironmentObject private var l10n: L10n
    @State private var displayMetrics: HostDisplayMetrics = HostDisplayMetrics.currentMainScreen()
    @State private var customModeExpanded: Bool = false

    private var activePreset: ContainerDisplayPreset {
        if customModeExpanded {
            return .custom
        }
        return ContainerDisplayPreset.resolve(retinaMode: retinaDisplayValue, dpi: selectedDPI)
    }

    private var outputResolutionLine: String {
        ContainerDisplayPolicy.effectiveOutputSummary(
            metrics: displayMetrics,
            retinaEnabled: retinaDisplayValue,
            isChinese: l10n.language == .zhHans
        )
    }

    private var accelVKHostHint: String {
        let hostVersion = service.graphicsLayers
            .first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue && $0.installed })?
            .version
        if service.isAccelVKStackComplete {
            if let hostVersion, !hostVersion.isEmpty {
                return l10n.t(
                    "本机 AccelVK 三件套已就绪（\(hostVersion) · RADV + vkd3d-proton + DXVK）",
                    "Host AccelVK stack ready (\(hostVersion) · RADV + vkd3d-proton + DXVK)"
                )
            }
            return l10n.t(
                "本机 AccelVK 三件套已就绪（RADV + vkd3d-proton + DXVK）",
                "Host AccelVK stack ready (RADV + vkd3d-proton + DXVK)"
            )
        }
        if service.isAccelVKInstalled {
            return l10n.t(
                "已安装 AccelVK，请在「设置 → 图形转译层」补齐 vkd3d-proton / DXVK",
                "AccelVK installed; complete vkd3d-proton / DXVK in Settings → Graphics Layers"
            )
        }
        return l10n.t(
            "本机尚未安装 AccelVK 三件套，请先前往「设置 → 图形转译层」安装",
            "AccelVK stack not installed yet; install it in Settings → Graphics Layers"
        )
    }

    var body: some View {
        ContainerSectionCard(
            title: l10n.t("图形转译层与显示", "Graphics Layer & Display"),
            systemImage: "display"
        ) {
            ContainerLabeledRow("AccelVK (RADV)", subtitle: accelVKHostHint) {
                HStack(spacing: 8) {
                    StatusPill(
                        label: prefix.accelvkDeployed
                            ? l10n.t(
                                "已部署 \(prefix.accelvkVersion ?? "")",
                                "Deployed \(prefix.accelvkVersion ?? "")"
                            ).trimmingCharacters(in: .whitespaces)
                            : l10n.t("未部署", "Not Deployed"),
                        ok: prefix.accelvkDeployed
                    )
                    Button(
                        prefix.accelvkDeployed
                            ? l10n.t("重新部署 AccelVK", "Redeploy AccelVK")
                            : l10n.t("部署 AccelVK", "Deploy AccelVK")
                    ) {
                        Task { _ = await service.deployAccelVKToPrefix(prefixPath: prefix.path) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("平铺资源模拟（emulate_tiled_resources）", "Emulate Tiled Resources (emulate_tiled_resources)"),
                subtitle: l10n.t(
                    "默认关闭（仅启用 allow_fl_without_sparse）。仅当游戏需要 CreateReservedResource（如 RE Engine）时按需开启。",
                    "Off by default (allow_fl_without_sparse only). Enable only for titles requiring CreateReservedResource (e.g. RE Engine)."
                )
            ) {
                HStack(spacing: 8) {
                    BadgeChip(
                        text: prefix.emulateTiledResources ? "ON" : "OFF",
                        tint: prefix.emulateTiledResources ? .green : .secondary
                    )
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { prefix.emulateTiledResources },
                            set: { enabled in
                                Task { _ = await service.applyEmulateTiledResources(prefixPath: prefix.path, enabled: enabled) }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(service.isBusy)
                    .accessibilityLabel(l10n.t("平铺资源模拟", "Emulate Tiled Resources"))
                }
            }

            Divider()

            ContainerLabeledRow(l10n.t("Windows 版本", "Windows Version")) {
                HStack(spacing: 8) {
                    Picker("", selection: $selectedWinver) {
                        ForEach(PrefixWinverOption.allCases) { version in
                            Text(version.title(l10n)).tag(version)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    Button(l10n.t("应用", "Apply")) {
                        Task {
                            _ = await service.applyWinver(
                                prefixPath: prefix.path,
                                wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                version: selectedWinver.rawValue
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("高分显示预设（Retina + DPI）", "HiDPI Display Preset (Retina + DPI)"),
                subtitle: outputResolutionLine
            ) {
                Picker(
                    "",
                    selection: Binding(
                        get: { activePreset },
                        set: { preset in
                            if preset == .custom {
                                customModeExpanded = true
                            } else {
                                customModeExpanded = false
                                onApplyDisplayPreset(preset)
                            }
                        }
                    )
                ) {
                    Text(l10n.t("高分清晰", "HiDPI Sharp")).tag(ContainerDisplayPreset.hidpiSharp)
                    Text(l10n.t("性能优先", "Performance")).tag(ContainerDisplayPreset.gamePerformance)
                    Text(l10n.t("自定义", "Custom")).tag(ContainerDisplayPreset.custom)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 240)
                .disabled(isApplyingRetina || service.isBusy)
                .accessibilityLabel(l10n.t("高分显示预设", "HiDPI Display Preset"))
            }

            HStack(spacing: 8) {
                BadgeChip(
                    text: retinaDisplayValue ? "RetinaMode=Y" : "RetinaMode=N",
                    tint: retinaDisplayValue ? .green : .secondary
                )
                BadgeChip(
                    text: "\(prefix.dpi) DPI",
                    tint: .secondary
                )
                Text(
                    l10n.t(
                        "单款游戏可在主页「编辑配置 → 高分显示模式」独立覆写（同容器内可保持 Steam 高清、3D 游戏逻辑放大）。",
                        "Individual games can override HiDPI in Home → Edit Config (keep Steam crisp while 3D games use logical scaling)."
                    )
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            if activePreset == .custom || customModeExpanded {
                Divider()

                ContainerLabeledRow(
                    l10n.t("高分辨率模式（Retina）", "High Resolution Mode (Retina)"),
                    subtitle: l10n.t(
                        "切换时同步联动推荐 DPI，绝不改动 macOS 系统 HiDPI。",
                        "Auto-links recommended DPI on toggle without altering macOS system HiDPI."
                    )
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { retinaDisplayValue },
                            set: { enabled in
                                customModeExpanded = false
                                onToggleRetina(enabled)
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(isApplyingRetina || service.isBusy)
                    .accessibilityLabel(l10n.t("高分辨率模式（Retina）", "High Resolution Mode (Retina)"))
                }

                ContainerLabeledRow("DPI (LogPixels)") {
                    HStack(spacing: 8) {
                        Picker("", selection: $selectedDPI) {
                            Text("96 (100%)").tag(96)
                            Text("120 (125%)").tag(120)
                            Text("144 (150%)").tag(144)
                            Text("192 (200%)").tag(192)
                        }
                        .labelsHidden()
                        .frame(width: 120)
                        Button(l10n.t("应用", "Apply")) {
                            Task {
                                _ = await service.applyDPI(
                                    prefixPath: prefix.path,
                                    wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                    dpi: selectedDPI
                                )
                                if ContainerDisplayPreset.resolve(retinaMode: retinaDisplayValue, dpi: selectedDPI) != .custom {
                                    customModeExpanded = false
                                }
                            }
                        }
                        .controlSize(.small)
                        .disabled(service.isBusy)
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displayMetrics = HostDisplayMetrics.currentMainScreen()
        }
        .onAppear {
            displayMetrics = HostDisplayMetrics.currentMainScreen()
            customModeExpanded = (ContainerDisplayPreset.resolve(retinaMode: retinaDisplayValue, dpi: selectedDPI) == .custom)
        }
    }
}

