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
    @EnvironmentObject private var l10n: L10n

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

            ContainerLabeledRow("DPI") {
                HStack(spacing: 8) {
                    Picker("", selection: $selectedDPI) {
                        Text("96").tag(96)
                        Text("120").tag(120)
                        Text("144").tag(144)
                        Text("192").tag(192)
                    }
                    .labelsHidden()
                    .frame(width: 100)
                    Button(l10n.t("应用", "Apply")) {
                        Task {
                            _ = await service.applyDPI(
                                prefixPath: prefix.path,
                                wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                dpi: selectedDPI
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }
            }

            Divider()

            ContainerLabeledRow(
                l10n.t("高分辨率模式（Retina）", "High Resolution Mode (Retina)"),
                subtitle: l10n.t(
                    "默认关闭（RetinaMode=N），防止 3D 游戏在 2× 显示器上被拉升至 4K/5K；修改与启动容器时同步写入 user.reg，绝不动 macOS 系统 HiDPI。",
                    "Off by default (RetinaMode=N) to keep 3D games from silently scaling to 4K/5K on 2x displays. Synced to user.reg on toggle & launch without touching macOS HiDPI."
                )
            ) {
                HStack(spacing: 8) {
                    BadgeChip(
                        text: retinaDisplayValue ? "RetinaMode=Y" : "RetinaMode=N",
                        tint: retinaDisplayValue ? .green : .secondary
                    )
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { retinaDisplayValue },
                            set: { enabled in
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
            }
        }
    }
}

