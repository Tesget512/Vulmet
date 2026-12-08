import Port86Kit
import SwiftUI

struct GeneralSettingsView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let onSelectSection: (SettingsSection) -> Void
    @EnvironmentObject private var l10n: L10n

    private var supportPath: String {
        Port86Paths.supportDirectory().path
    }

    private var installedD3DMetalLayer: GraphicsLayerStatus? {
        service.graphicsLayers.first(where: {
            $0.kind == ManagedLayerKind.d3dmetal.rawValue && $0.installed
        })
    }

    private var d3dMetalStatusLabel: String? {
        guard service.isD3DMetalAvailable else { return nil }
        let layerVersion = installedD3DMetalLayer?.version?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let airconv = service.doctorResponse?.airconvVersion
        if let layerVersion, !layerVersion.isEmpty {
            if layerVersion.localizedCaseInsensitiveContains("airconv") {
                return "D3DMetal-x86 · \(layerVersion)"
            }
            if let airconv {
                return "D3DMetal-x86 \(layerVersion) · AIRCONV v\(airconv)"
            }
            return "D3DMetal-x86 \(layerVersion)"
        }
        if let airconv {
            return "D3DMetal-x86 · AIRCONV v\(airconv)"
        }
        return "D3DMetal-x86"
    }

    var body: some View {
        Form {
            Section(l10n.t("界面与语言", "Interface & Language")) {
                Picker(l10n.t("界面语言", "Interface Language"), selection: $l10n.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.segmented)

                Text(l10n.t(
                    "切换界面语言会立即生效，并在启动 Steam 时自动同步客户端显示语言。",
                    "Applies immediately across Port86 and synchronizes Steam client language on launch."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section(l10n.t("运行环境", "Runtime Environment")) {
                LabeledContent(l10n.t("目标平台", "Platform")) {
                    Text("macOS 26 x86_64 · Metal 3")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                LabeledContent(l10n.t("默认图形后端", "Default Graphics Backend")) {
                    HStack(spacing: 6) {
                        Text(service.recommendedDefaultBackend(isElectron: false).title(l10n))
                            .font(.caption.weight(.medium))
                        if service.rdnaDetection.isAMDRDNA {
                            BadgeChip(text: "AMD RDNA", tint: .green)
                        }
                    }
                }

                LabeledContent(l10n.t("内置图形运行时", "Built-in Graphics Runtime")) {
                    HStack(spacing: 8) {
                        if let statusLabel = d3dMetalStatusLabel {
                            Text(statusLabel)
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                        } else {
                            Text(l10n.t("未安装（可选）", "Not Installed (Optional)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button(l10n.t("管理…", "Manage…")) {
                            onSelectSection(.layers)
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent(l10n.t("默认 Wine 引擎", "Default Wine Engine")) {
                    HStack(spacing: 8) {
                        if let preferred = service.preferredWineEngine {
                            Text("\(preferred.name) v\(preferred.version)")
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

                LabeledContent(l10n.t("APFS 容器模板", "APFS Container Templates")) {
                    Text(l10n.t(
                        "\(service.containerTemplateCount) 个已就绪模板",
                        "\(service.containerTemplateCount) ready template(s)"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Section(l10n.t("原生性能监控浮层", "Native Performance HUD")) {
                HUDSettingsSectionContent(hudManager: service.hudManager)
            }

            Section(l10n.t("Steam 兼容与网络", "Steam Compatibility & Network")) {
                Toggle(
                    l10n.t(
                        "Steam 客户端防闪烁（写入 GPUAccelWebViews=0 注册表策略，不影响子游戏）",
                        "Steam Anti-Flicker (applies GPUAccelWebViews=0 registry policy for Steam only)"
                    ),
                    isOn: $service.globalSteamAntiFlicker
                )

                Picker(l10n.t("Steam UI 缩放倍率", "Steam UI Scaling"), selection: $service.globalSteamUIScale) {
                    ForEach(SteamUIScaleMode.allCases) { mode in
                        Text(l10n.t(mode.localizedLabelZH, mode.localizedLabelEN))
                            .tag(mode)
                    }
                }

                LabeledContent(l10n.t("/etc/hosts Steam 反代", "/etc/hosts Steam Loopback")) {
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

            Section(l10n.t("数据目录", "Data Storage")) {
                LabeledContent(l10n.t("Port86 数据根", "Port86 Data Root")) {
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
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HUDSettingsSectionContent: View {
    @ObservedObject var hudManager: PerformanceHUDManager
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        Picker(l10n.t("显示档位", "Display Mode"), selection: $hudManager.globalMode) {
            ForEach(HUDDisplayMode.allCases) { mode in
                Text(mode.title(l10n)).tag(mode)
            }
        }
        .pickerStyle(.segmented)

        Picker(l10n.t("停靠位置", "Screen Corner"), selection: $hudManager.corner) {
            ForEach(HUDCorner.allCases) { corner in
                Text(corner.title(l10n)).tag(corner)
            }
        }
        .pickerStyle(.segmented)

        Toggle(
            l10n.t("在桌面上实时预览性能浮层（1 Hz 轮询，点击穿透）", "Live Preview Overlay on Desktop (1 Hz, Click-Through)"),
            isOn: $hudManager.isPreviewEnabled
        )

        Text(l10n.t(
            "快捷键：⇧⌘O 切换档位 · ⌥⇧⌘O 切换角落。游戏运行时锚定跟随游戏窗口内角，切换后台或退出后自动隐藏并停止轮询。",
            "Shortcuts: ⇧⌘O cycle mode · ⌥⇧⌘O cycle corner. Anchors inside the active game window and hides automatically when backgrounded or closed."
        ))
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}
