import AppKit
import Port86Kit
import SwiftUI

enum SteamInstallDestinationMode: String, CaseIterable, Identifiable {
    case newContainer
    case existingContainer

    var id: String { rawValue }
}

struct SteamInstallRequest: Sendable {
    enum Target: Sendable {
        case newContainer(name: String, wineRoot: String, retinaMode: Bool, dpi: Int, cjkFonts: Bool = true)
        case existingContainer(prefixPath: String, wineRoot: String?)
    }

    let target: Target
}

struct InstallSteamSheet: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var mode: SteamInstallDestinationMode = .newContainer
    @State private var containerName = "Steam"
    @State private var wineRoot = ""
    @State private var retinaMode = false
    @State private var dpi = 96
    @State private var applyPanCJKFonts = true
    @State private var selectedExistingPrefixPath = ""

    private var hasCrossOverSteamBottle: Bool {
        if service.bottlesResponse?.bottles.contains(where: {
            $0.bottle.caseInsensitiveCompare("Steam") == .orderedSame
        }) == true {
            return true
        }
        let defaultCXSteam = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CrossOver/Bottles/Steam")
            .path
        return FileManager.default.fileExists(atPath: defaultCXSteam)
    }

    private var canSubmit: Bool {
        switch mode {
        case .newContainer:
            return !containerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !service.detectedWineEngines.isEmpty
        case .existingContainer:
            return !selectedExistingPrefixPath.isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(l10n.t("安装 Steam", "Install Steam"))
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            Form {
                Section(l10n.t("安装目标", "Installation Target")) {
                    Picker(l10n.t("容器方式", "Container Mode"), selection: $mode) {
                        Text(l10n.t("新建独立 Steam 专用容器", "Create Dedicated Steam Container"))
                            .tag(SteamInstallDestinationMode.newContainer)
                        Text(l10n.t("安装到已有 Wine 容器", "Install into Existing Wine Container"))
                            .tag(SteamInstallDestinationMode.existingContainer)
                    }
                    .pickerStyle(.radioGroup)
                }

                if mode == .newContainer {
                    Section(l10n.t("新建 Steam 容器配置", "New Steam Container")) {
                        TextField(l10n.t("容器名称", "Container Name"), text: $containerName)
                        Picker(l10n.t("Wine 引擎", "Wine Engine"), selection: $wineRoot) {
                            ForEach(service.detectedWineEngines) { engine in
                                Text(engine.pickerLabel(l10n)).tag(engine.wineRoot)
                            }
                        }
                        Picker("DPI", selection: $dpi) {
                            Text("96").tag(96)
                            Text("120").tag(120)
                            Text("144").tag(144)
                            Text("192").tag(192)
                        }
                        Toggle(
                            l10n.t("Retina 高清模式 (RetinaMode=Y + DPI 144)", "Retina HiDPI Mode (RetinaMode=Y + DPI 144)"),
                            isOn: $retinaMode
                        )
                        .onChange(of: retinaMode) { _, enabled in
                            if enabled && dpi <= 96 {
                                dpi = 144
                            } else if !enabled && dpi == 144 {
                                dpi = 96
                            }
                        }
                        Toggle(
                            l10n.t(
                                "自动配置泛 CJK 字体 (LXGWNeoXiHeiPlus + FontLink)",
                                "Auto-configure Pan-CJK Fonts (LXGWNeoXiHeiPlus + FontLink)"
                            ),
                            isOn: $applyPanCJKFonts
                        )
                    }
                } else {
                    Section(l10n.t("选择已有 Wine 容器", "Existing Wine Container")) {
                        if service.prefixes.isEmpty {
                            Text(l10n.t(
                                "当前尚未创建任何 Port86 Wine 容器，请切换为「新建独立 Steam 专用容器」。",
                                "No Port86 Wine containers exist yet. Switch to creating a dedicated Steam container."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Picker(l10n.t("目标容器", "Target Container"), selection: $selectedExistingPrefixPath) {
                                ForEach(service.prefixes) { prefix in
                                    Text(prefix.name).tag(prefix.path)
                                }
                            }
                        }
                    }
                }

                if hasCrossOverSteamBottle {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.blue)
                            Text(l10n.t(
                                "已检测到 CrossOver Steam 容器（Port86 不会修改它），如需独立运行请在上方选择或新建 Wine 容器。",
                                "An existing CrossOver Steam bottle was detected (Port86 will not modify it). Choose or create a Wine container above to run Steam independently."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()

            HStack {
                Spacer()
                Button(l10n.t("取消", "Cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(l10n.t("开始安装", "Install")) {
                    let request: SteamInstallRequest
                    switch mode {
                    case .newContainer:
                        let cleanName = containerName.trimmingCharacters(in: .whitespacesAndNewlines)
                        request = SteamInstallRequest(
                            target: .newContainer(
                                name: cleanName.isEmpty ? "Steam" : cleanName,
                                wineRoot: wineRoot,
                                retinaMode: retinaMode,
                                dpi: dpi,
                                cjkFonts: applyPanCJKFonts
                            )
                        )
                    case .existingContainer:
                        let matched = service.prefixes.first(where: { $0.path == selectedExistingPrefixPath })
                        request = SteamInstallRequest(
                            target: .existingContainer(
                                prefixPath: selectedExistingPrefixPath,
                                wineRoot: matched?.wineRoot
                            )
                        )
                    }
                    dismiss()
                    Task {
                        _ = await service.installSteam(request: request)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit || service.isBusy || service.isSteamBusy)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 520, height: hasCrossOverSteamBottle ? 500 : 440)
        .onAppear {
            if wineRoot.isEmpty {
                wineRoot = service.preferredWineRoot
            }
            let isRetinaDisplay = (NSScreen.main?.backingScaleFactor ?? 1.0) >= 2.0
            retinaMode = isRetinaDisplay
            dpi = isRetinaDisplay ? 144 : 96

            if selectedExistingPrefixPath.isEmpty {
                selectedExistingPrefixPath = service.selectedPrefixPath.isEmpty
                    ? (service.prefixes.first?.path ?? "")
                    : service.selectedPrefixPath
            }

            let existingNames = Set(service.prefixes.map { $0.name.lowercased() })
            if existingNames.contains("steam") {
                var suffix = 2
                while existingNames.contains("steam-\(suffix)") {
                    suffix += 1
                }
                containerName = "Steam-\(suffix)"
            }
        }
    }
}
