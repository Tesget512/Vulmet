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
            ContainerLabeledRow(
                l10n.t("容器默认图形后端", "Container Graphics Backend"),
                subtitle: l10n.t(
                    "默认按本机 GPU 自动匹配（AMD → AccelVK，NVIDIA → NVK Beta），也可为此容器单独覆写。",
                    "Auto-matches host GPU by default (AMD -> AccelVK, NVIDIA -> NVK Beta), or override per container."
                )
            ) {
                Picker(
                    "",
                    selection: Binding<GraphicsBackendKind?>(
                        get: { prefix.preferredGraphicsBackend },
                        set: { chosen in
                            Task { _ = await service.applyContainerGraphicsBackend(prefixPath: prefix.path, backend: chosen) }
                        }
                    )
                ) {
                    Text(l10n.t("自动跟随本机推荐", "Auto (Host Recommended)")).tag(GraphicsBackendKind?.none)
                    Text("AccelVK (RADV)").tag(Optional(GraphicsBackendKind.accelvk))
                    Text("NVIDIA NVK (Beta)").tag(Optional(GraphicsBackendKind.nvidiaNVK))
                    if service.isD3DMetalAvailable {
                        Text("D3DMetal-x86").tag(Optional(GraphicsBackendKind.d3dmetal))
                    }
                    if service.graphicsLayers.contains(where: { $0.kind == ManagedLayerKind.dxvk.rawValue && $0.installed })
                        || prefix.preferredGraphicsBackend == .dxvk {
                        Text("DXVK-macOS").tag(Optional(GraphicsBackendKind.dxvk))
                    }
                    if service.graphicsLayers.contains(where: { $0.kind == ManagedLayerKind.dxmt.rawValue && $0.installed })
                        || prefix.preferredGraphicsBackend == .dxmt {
                        Text("DXMT").tag(Optional(GraphicsBackendKind.dxmt))
                    }
                    Text(l10n.t("Wine 原生渲染", "WineD3D")).tag(Optional(GraphicsBackendKind.wine))
                }
                .labelsHidden()
                .frame(width: 200)
                .disabled(service.isBusy)
            }

            if prefix.preferredGraphicsBackend?.supportsMetalHUD == true
                || prefix.metalHUDEnabled
                || (prefix.preferredGraphicsBackend == nil && !service.rdnaDetection.isAMDRDNA && !service.nvidiaDetection.hasNVIDIAGPU) {
                ContainerLabeledRow(
                    l10n.t("Metal 性能浮层（MTL_HUD_ENABLED）", "Metal Performance HUD (MTL_HUD_ENABLED)"),
                    subtitle: l10n.t(
                        "为 D3DMetal-x86 / DXMT / DXVK-macOS / WineD3D 回退后端默认注入 MTL_HUD_ENABLED=1（AccelVK 与 NVIDIA NVK 下自动隔离禁用）。",
                        "Injects MTL_HUD_ENABLED=1 by default for D3DMetal-x86, DXMT, DXVK-macOS, and WineD3D fallback backends (strictly isolated on AccelVK & NVIDIA NVK)."
                    )
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { prefix.metalHUDEnabled },
                            set: { enabled in
                                Task { _ = await service.applyContainerMetalHUD(prefixPath: prefix.path, enabled: enabled) }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }
            }

            Divider()

            if prefix.preferredGraphicsBackend == .nvidiaNVK || prefix.nvkDeployed || service.isNVIDIANVKReady || service.nvidiaDetection.hasNVIDIAGPU {
                ContainerLabeledRow(
                    "NVIDIA NVK (Beta)",
                    subtitle: service.isNVIDIANVKReady
                        ? l10n.t(
                            "上游 Provider 就绪（\(service.nvkInspection.version ?? "-") · DXVK\(service.nvkInspection.supportsD3D12 ? " + D3D12" : "")\(service.nvkInspection.supportsDLSS ? " + DLSS" : "")）",
                            "Upstream provider ready (\(service.nvkInspection.version ?? "-") · DXVK\(service.nvkInspection.supportsD3D12 ? " + D3D12" : "")\(service.nvkInspection.supportsDLSS ? " + DLSS" : ""))"
                        )
                        : l10n.t(
                            "NVK 尚未就绪，请前往「设置 → 图形转译层」检查 /Library/GPUBundles/nvmtl/wine 与驱动状态",
                            "NVK not ready; check /Library/GPUBundles/nvmtl/wine and driver state in Settings -> Graphics Layers"
                        )
                ) {
                    HStack(spacing: 8) {
                        StatusPill(
                            label: prefix.nvkDeployed
                                ? l10n.t("已部署 \(prefix.nvkVersion ?? "")", "Deployed \(prefix.nvkVersion ?? "")").trimmingCharacters(in: .whitespaces)
                                : l10n.t("未部署", "Not Deployed"),
                            ok: prefix.nvkDeployed
                        )
                        Button(
                            prefix.nvkDeployed
                                ? l10n.t("重新部署 NVK", "Redeploy NVK")
                                : l10n.t("部署 NVK", "Deploy NVK")
                        ) {
                            Task { _ = await service.deployNVKToPrefix(prefixPath: prefix.path) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(service.isBusy || !service.isNVIDIANVKReady)
                    }
                }

                ContainerLabeledRow(
                    l10n.t("NVK 原生性能浮层（WINE_NVK_HUD）", "NVK Native HUD (WINE_NVK_HUD)"),
                    subtitle: l10n.t(
                        "NVK 后端默认不挂载 MangoHud-macOS，改用上游内置呈现浮层（fps,frametimes）。",
                        "NVK skips MangoHud-macOS by default and uses the upstream presentation HUD (fps,frametimes)."
                    )
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { prefix.nvkNativeHUD },
                            set: { enabled in
                                Task { _ = await service.applyContainerNVKSettings(prefixPath: prefix.path, nativeHUD: enabled) }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }

                ContainerLabeledRow(
                    l10n.t("NVK DLSS Super Resolution（实验性）", "NVK DLSS Super Resolution (Experimental)"),
                    subtitle: service.nvkInspection.supportsDLSS
                        ? l10n.t(
                            "注入上游 NGX/NVAPI 并设置 DXVK_ENABLE_NVAPI=1 与 WINE_NVK_EXPERIMENTAL=dlss。",
                            "Injects upstream NGX/NVAPI with DXVK_ENABLE_NVAPI=1 and WINE_NVK_EXPERIMENTAL=dlss."
                        )
                        : l10n.t(
                            "当前 Provider 不支持 DLSS（需 2.6.4+ 含 NGX/NVAPI 与 wine_child_options=1）。",
                            "Current provider lacks DLSS support (requires 2.6.4+ with NGX/NVAPI and wine_child_options=1)."
                        )
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { prefix.nvkDLSSEnabled && service.nvkInspection.supportsDLSS },
                            set: { enabled in
                                Task { _ = await service.applyContainerNVKSettings(prefixPath: prefix.path, dlssEnabled: enabled) }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(service.isBusy || !service.nvkInspection.supportsDLSS)
                }

                ContainerLabeledRow(
                    l10n.t("NVK 启用 MacDrvInputShim（鼠标相对位移修复）", "NVK MacDrvInputShim (Relative Mouse Fix)"),
                    subtitle: l10n.t(
                        "可独立关闭用于 NVK Metal drawable 呈现链路实机排障。",
                        "Can be toggled off independently when troubleshooting NVK Metal drawable presentation."
                    )
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { prefix.nvkMacDrvInputShimEnabled },
                            set: { enabled in
                                Task { _ = await service.applyContainerNVKSettings(prefixPath: prefix.path, macDrvInputShimEnabled: enabled) }
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }

                Divider()
            }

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

