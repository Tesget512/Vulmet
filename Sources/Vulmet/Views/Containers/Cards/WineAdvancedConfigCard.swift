import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Collapsed Advanced Container Settings (Low-Frequency Expert Items Only)

struct WineAdvancedConfigCard: View {
    @ObservedObject var service: BackendService
    let store: LibraryStore
    let prefix: PrefixSummary
    @Binding var isExpanded: Bool
    @Binding var dllOverrides: String
    @Binding var newDriveLetter: String
    let availableDriveLetters: [String]
    let onAddDriveMapping: () -> Void
    @EnvironmentObject private var l10n: L10n
    @State private var hasSteamExecutable = false
    @State private var selectedGamepadMode: GamepadInputMode = .auto
    @State private var selectedProxyMode: NetworkProxyMode = ContainerProxyPolicy.defaultMode

    var body: some View {
        ContainerSectionCard {
            ContainerDisclosureSection(
                title: l10n.t("高级容器配置", "Advanced Container Settings"),
                subtitle: l10n.t(
                    "盘符映射 (dosdevices)、手柄输入栈、DLL 手动覆写与 Steam /etc/hosts 302 诊断",
                    "Drive mappings (dosdevices), gamepad input stack, manual DLL overrides, and Steam /etc/hosts 302 diagnostics"
                ),
                systemImage: "slider.horizontal.3",
                isExpanded: $isExpanded
            ) {
                VStack(alignment: .leading, spacing: 14) {
                    Divider()

                    // 1. Drive Mappings (dosdevices)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n.t("盘符映射 (dosdevices)", "Drive Mappings (dosdevices)"))
                            .font(.subheadline.weight(.semibold))

                        if prefix.drives.isEmpty {
                            Text(l10n.t("暂无盘符映射记录。", "No drive mappings found."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(prefix.drives) { drive in
                                    HStack(spacing: 8) {
                                        Text("\(drive.letter):")
                                            .font(.caption.monospaced().bold())
                                            .frame(width: 24, alignment: .leading)
                                        Text(drive.exists ? (drive.resolved.isEmpty ? drive.target : drive.resolved) : drive.target)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(drive.exists ? Color.secondary : Color.orange)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
                                        if !drive.exists {
                                            BadgeChip(
                                                text: l10n.t("未挂载", "Missing"),
                                                tint: .orange
                                            )
                                        }
                                        Spacer(minLength: 8)
                                        if !drive.protected {
                                            Button(role: .destructive) {
                                                Task {
                                                    _ = await service.managePrefixDrives(
                                                        prefixPath: prefix.path,
                                                        removeLetter: drive.letter
                                                    )
                                                }
                                            } label: {
                                                Image(systemName: "trash")
                                            }
                                            .buttonStyle(.borderless)
                                            .disabled(service.isBusy)
                                            .help(l10n.t("移除盘符映射", "Remove Drive Mapping"))
                                        }
                                    }
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            if !availableDriveLetters.isEmpty {
                                Picker("", selection: $newDriveLetter) {
                                    ForEach(availableDriveLetters, id: \.self) { letter in
                                        Text("\(letter):").tag(letter)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 66)
                            }
                            Button {
                                onAddDriveMapping()
                            } label: {
                                Label(l10n.t("添加盘符映射…", "Add Drive Mapping…"), systemImage: "plus")
                            }
                            .controlSize(.small)
                            .disabled(service.isBusy || availableDriveLetters.isEmpty)
                        }
                    }

                    Divider()

                    // 1.5 Gamepad & Input Stack (WineBus)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n.t("手柄与输入栈 (WineBus)", "Gamepad & Input Stack (WineBus)"))
                            .font(.subheadline.weight(.semibold))
                        HStack(spacing: 8) {
                            Picker("", selection: $selectedGamepadMode) {
                                ForEach(GamepadInputMode.allCases) { mode in
                                    Text(l10n.t(mode.labelZH, mode.labelEN)).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            Button(l10n.t("应用到容器", "Apply to Container")) {
                                Task {
                                    _ = await service.applyGamepadMode(
                                        prefixPath: prefix.path,
                                        wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                        mode: selectedGamepadMode
                                    )
                                }
                            }
                            .controlSize(.small)
                            .disabled(service.isBusy)
                        }
                        Text(l10n.t(selectedGamepadMode.descriptionZH, selectedGamepadMode.descriptionEN))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()

                    // 1.75 Container Network Proxy Boundary
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n.t("容器网络代理边界", "Container Network Proxy Policy"))
                            .font(.subheadline.weight(.semibold))
                        HStack(spacing: 8) {
                            Picker("", selection: $selectedProxyMode) {
                                ForEach(NetworkProxyMode.allCases) { mode in
                                    Text(l10n.t(mode.labelZH, mode.labelEN)).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            Button(l10n.t("应用", "Apply")) {
                                Task {
                                    _ = await service.applyNetworkProxyMode(
                                        prefixPath: prefix.path,
                                        mode: selectedProxyMode
                                    )
                                }
                            }
                            .controlSize(.small)
                            .disabled(service.isBusy)
                        }
                        Text(l10n.t(selectedProxyMode.descriptionZH, selectedProxyMode.descriptionEN))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()

                    // 2. Manual DLL Overrides
                    VStack(alignment: .leading, spacing: 8) {
                        Text(l10n.t("DLL 手动覆写", "Manual DLL Overrides"))
                            .font(.subheadline.weight(.semibold))
                        HStack(spacing: 8) {
                            TextField("d3dcompiler_47=n,b; winmm=native,builtin", text: $dllOverrides)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                            Button(l10n.t("应用", "Apply")) {
                                Task {
                                    _ = await service.applyPrefixDLLOverrides(
                                        prefixPath: prefix.path,
                                        wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                        specifications: dllOverrides
                                    )
                                }
                            }
                            .controlSize(.small)
                            .disabled(
                                service.isBusy
                                    || dllOverrides.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                        }
                    }

                    Divider()

                    // 3. Steam Network / /etc/hosts 302 Diagnostics
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(l10n.t("Steam 网络 / /etc/hosts 302 诊断", "Steam Network & /etc/hosts 302 Diagnostics"))
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            if service.steamHostsStatus.detected {
                                StatusPill(
                                    label: service.steamHostsStatus.markerHint
                                        ?? l10n.t(
                                            "已检测 302 反代 (\(service.steamHostsStatus.matchedCount))",
                                            "Loopback Proxy (\(service.steamHostsStatus.matchedCount))"
                                        ),
                                    ok: true
                                )
                            } else {
                                BadgeChip(
                                    text: l10n.t("未检测到 302 hosts 规则", "No hosts 302 rules"),
                                    tint: .secondary
                                )
                            }
                        }

                        if !service.steamHostsStatus.sampleDomains.isEmpty {
                            Text(
                                l10n.t("命中域名：", "Matched domains: ")
                                    + service.steamHostsStatus.sampleDomains.joined(separator: ", ")
                            )
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        }

                        if hasSteamExecutable {
                            Button(l10n.t("重启 Steam（应用网络/hosts）", "Restart Steam (Apply Network/hosts)")) {
                                Task {
                                    await service.restartSteamForNetworkChange(
                                        prefixPath: prefix.path,
                                        store: store
                                    )
                                }
                            }
                            .controlSize(.small)
                            .disabled(service.isBusy)
                        } else {
                            Text(l10n.t(
                                "当前容器未检测到 Steam 客户端；安装 Steam 后可在此一键重启以应用 /etc/hosts 变更。",
                                "Steam is not installed in this container; once installed, restart Steam here to apply /etc/hosts changes."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .task(id: isExpanded ? prefix.path : "") {
            guard isExpanded else { return }
            let steamPath = URL(fileURLWithPath: prefix.path)
                .appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe")
                .path
            let prefixPath = prefix.path
            let (exists, detectedGamepad) = await Task.detached(priority: .utility) {
                (
                    FileManager.default.fileExists(atPath: steamPath),
                    BackendService.readPrefixGamepadModeSync(prefixPath: prefixPath)
                )
            }.value
            if hasSteamExecutable != exists {
                hasSteamExecutable = exists
            }
            selectedGamepadMode = detectedGamepad
            selectedProxyMode = prefix.networkProxyMode
        }
    }
}

// MARK: - Level 1: Standalone Danger Zone

struct WineDangerZoneCard: View {
    let isBusy: Bool
    let isExternal: Bool
    let onRequestDelete: () -> Void
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        ContainerSectionCard(
            title: isExternal
                ? l10n.t("外置容器挂载管理", "External Container Mount")
                : l10n.t("危险操作", "Danger Zone"),
            subtitle: isExternal
                ? l10n.t(
                    "此容器位于外置路径，解除挂载仅从 Vulmet 移除托管记录，绝不会删除原盘目录。",
                    "This container lives at an external path. Unmounting removes it from Vulmet without deleting your files."
                )
                : l10n.t(
                    "删除容器将永久移除该 Wine 前缀目录及内部配置，操作前需二次确认。",
                    "Deleting a container permanently removes its Wine prefix directory and configuration after confirmation."
                ),
            systemImage: isExternal ? "externaldrive.badge.minus" : "exclamationmark.triangle.fill",
            isDestructive: !isExternal
        ) {
            HStack {
                Spacer()
                Button(role: .destructive) {
                    onRequestDelete()
                } label: {
                    Label(
                        isExternal
                            ? l10n.t("解除外置挂载", "Unmount External Prefix")
                            : l10n.t("删除容器", "Delete Container"),
                        systemImage: isExternal ? "eject.fill" : "trash"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(isExternal ? .orange : .red)
                .controlSize(.small)
                .disabled(isBusy)
                .accessibilityLabel(isExternal ? l10n.t("解除外置挂载", "Unmount External Prefix") : l10n.t("删除容器", "Delete Container"))
            }
        }
    }
}
