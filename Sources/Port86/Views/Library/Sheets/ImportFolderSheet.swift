import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

struct ImportFolderSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    let initialFolder: URL?

    @State private var folderPath: String = ""
    @State private var appTitle: String = ""
    @State private var mode: LaunchTargetMode = .customWine
    @State private var selectedBottle: String = ""
    @State private var selectedPrefixPath: String = ""
    @State private var createNewPrefix: Bool = false
    @State private var newPrefixName: String = "DefaultApps"
    @State private var wineRoot: String = ""
    @State private var preset: String = "game"
    @State private var category: AppCategory = .game
    @State private var backend: GraphicsBackend = .d3dmetal
    @State private var chromiumCompatMode: ChromiumCompatMode = .off
    @State private var detectedElectronMarkers: [String] = []
    @State private var localeCode: String = "zh_CN.UTF-8"
    @State private var isScanning: Bool = false
    @State private var isCommitting: Bool = false
    @State private var scannedPrefixPath: String = ""
    @State private var inlineError: String? = nil
    @State private var scanResult: LinkFolderResponse?
    @State private var selectedCandidateID: String = ""

    private var missingStandaloneWine: Bool {
        mode == .customWine && service.detectedWineEngines.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(l10n.t("导入绿色 / 免安装软件文件夹", "Link Portable App / Game Folder"), systemImage: "folder.badge.plus")
                    .font(.headline)
                Spacer()
                Button(l10n.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)
            .background(.bar)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let err = inlineError, !err.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                            Text(err).font(.caption).foregroundStyle(.red)
                            Spacer()
                            Button { inlineError = nil } label: {
                                Image(systemName: "xmark").font(.caption2)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.12)))
                    }

                    if missingStandaloneWine {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("尚未安装独立 Wine 引擎", "No Standalone Wine Engine Installed")).font(.subheadline.bold())
                                Text(l10n.t("需先下载 Gcenx Wine 引擎（或切换至 CrossOver），才可将文件夹软链进容器。", "Install Gcenx Wine first or switch to CrossOver Bottle mode."))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(l10n.t("前往下载 Wine", "Get Gcenx Wine")) {
                                dismiss()
                                service.navigateToEngines()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
                    }

                    GroupBox(l10n.t("1. 选择绿色文件夹（零拷贝符号链接进容器）", "1. Select Portable Folder (Zero-Copy Symlink into Container)")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField("/path/to/PortableApp", text: $folderPath)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption.monospaced())
                                Button(l10n.t("选择文件夹…", "Choose Folder…")) {
                                    let panel = NSOpenPanel()
                                    panel.canChooseFiles = false
                                    panel.canChooseDirectories = true
                                    panel.allowsMultipleSelection = false
                                    if panel.runModal() == .OK, let u = panel.url {
                                        folderPath = u.path
                                        appTitle = u.lastPathComponent
                                        refreshElectronDetection(folderURL: u, exePath: nil)
                                    }
                                }
                                .controlSize(.small)
                            }
                            HStack(spacing: 8) {
                                Text(l10n.t("应用名称：", "Title:")).font(.caption).frame(width: 72, alignment: .leading)
                                TextField("App Name", text: $appTitle).textFieldStyle(.roundedBorder)
                            }
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.shield.fill")
                                    .foregroundStyle(.orange)
                                    .font(.caption)
                                Text(l10n.t(
                                    "安全提示：通过符号链接映射进容器（零拷贝），请勿在 Windows 卸载器中删除 C:\\Port86Apps 下的对应目录，否则会影响原文件夹。在 Port86 中删除容器会自动先解除软链并移入废纸篓，不会波及原文件夹。",
                                    "Safety Note: Mapped into C:\\Port86Apps via symlink (zero-copy). Do not delete that folder inside a Windows uninstaller, as it affects the original folder. Deleting a Port86 prefix detaches symlinks first and moves only the prefix to Trash."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(7)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.10)))
                        }
                        .padding(6)
                    }

                    GroupBox(l10n.t("2. 目标容器、区域与启动配置", "2. Target Container, Locale & Runtime")) {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("", selection: $mode) {
                                ForEach(LaunchTargetMode.allCases) { m in Text(m.title(l10n)).tag(m) }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)

                            if mode == .crossoverBottle {
                                Picker(l10n.t("CrossOver 容器：", "Bottle:"), selection: $selectedBottle) {
                                    ForEach(service.bottlesResponse?.bottles ?? []) { b in
                                        Text(b.bottle).tag(b.bottle)
                                    }
                                }
                            } else {
                                Picker(l10n.t("Wine 引擎：", "Wine Engine:"), selection: $wineRoot) {
                                    ForEach(service.detectedWineEngines) { eng in
                                        Text(eng.pickerLabel(l10n)).tag(eng.wineRoot)
                                    }
                                }
                                Toggle(l10n.t("新建独立容器：自动配置开源中/日文 TrueType 字库（霞鹜新晰黑）+ 平滑", "Create New Prefix: Open-Source Chinese/Japanese TrueType Fonts (LXGW Neo XiHei Plus) + Smoothing"), isOn: $createNewPrefix)
                                    .font(.caption)
                                Text(l10n.t("韩文需导入自定义字体或运行 winetricks cjkfonts。", "Korean requires importing custom fonts or running winetricks cjkfonts."))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if createNewPrefix {
                                    HStack(spacing: 8) {
                                        TextField("DefaultApps", text: $newPrefixName).textFieldStyle(.roundedBorder)
                                        Picker(l10n.t("运行库预设：", "Preset:"), selection: $preset) {
                                            Text(l10n.t("仅中/日文字库（秒建）", "Chinese/Japanese Fonts Only")).tag("none")
                                            Text(l10n.t("日常软件预设", "App Preset")).tag("app")
                                            Text(l10n.t("3D 游戏预设", "Game Preset")).tag("game")
                                        }
                                        .frame(width: 220)
                                    }
                                } else {
                                    Picker(l10n.t("目标容器：", "Prefix:"), selection: $selectedPrefixPath) {
                                        ForEach(service.prefixes) { p in Text(p.name).tag(p.path) }
                                    }
                                }
                            }

                            HStack(spacing: 12) {
                                Text(l10n.t("分类：", "Category:")).font(.caption).frame(width: 78, alignment: .leading)
                                Picker("", selection: $category) {
                                    ForEach(AppCategory.allCases) { c in Text(c.title(l10n)).tag(c) }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 220)
                                Spacer()
                            }
                            HStack(alignment: .top, spacing: 12) {
                                Text(l10n.t("图形渲染：", "Graphics:")).font(.caption).frame(width: 78, alignment: .leading).padding(.top, 4)
                                GraphicsBackendPickerView(
                                    selection: $backend,
                                    runnerMode: mode,
                                    service: service,
                                    onNavigateToLayers: { dismiss() }
                                )
                            }
                            Picker(l10n.t("区域设置 (Locale)：", "Locale:"), selection: $localeCode) {
                                ForEach(AppLocaleOption.all) { opt in
                                    Text(l10n.t(opt.labelZh, opt.labelEn)).tag(opt.code)
                                }
                            }
                            Picker(l10n.t("Electron / Chromium 兼容：", "Electron / Chromium Compat:"), selection: $chromiumCompatMode) {
                                ForEach(ChromiumCompatMode.allCases) { mode in
                                    Text(mode.title(l10n)).tag(mode)
                                }
                            }
                            if !detectedElectronMarkers.isEmpty {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "sparkles")
                                        .foregroundStyle(Color.accentColor)
                                    Text(l10n.t(
                                        "检测到 Electron / Chromium 应用（\(detectedElectronMarkers.joined(separator: ", "))），已自动建议开启「禁用 DirectComposition」以消除切页黑块与残影。",
                                        "Detected Electron / Chromium app (\(detectedElectronMarkers.joined(separator: ", "))); Disable DirectComposition is suggested to eliminate page-transition artifacts."
                                    ))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(7)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.08)))
                            }
                        }
                        .padding(6)
                    }

                    GroupBox(l10n.t("3. 智能递归扫描结果 (.exe 候选)", "3. Recursive .exe Scanner Candidates")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Button {
                                    Task { await performLinkAndScan() }
                                } label: {
                                    Label(l10n.t("链接进容器并递归扫描 .exe", "Link Folder & Scan .exe"), systemImage: "link.badge.plus")
                                }
                                .disabled(isScanning || !canLink)
                                if isScanning || service.isBusy {
                                    ProgressView().controlSize(.small)
                                    if let phase = service.activeOperation?.phase, !phase.isEmpty {
                                        Text(phase).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }

                            if let res = scanResult {
                                Text(l10n.t("已链接到容器路径：", "Symlinked at: ") + (res.windowsDir ?? res.linkPath))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.green)

                                if res.candidates.isEmpty {
                                    Text(l10n.t("未在该文件夹及其子目录找到有效 .exe 文件。", "No valid PE .exe files found in folder or subfolders."))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(res.candidates) { cand in
                                        let isSel = selectedCandidateID == cand.id
                                        Button {
                                            selectedCandidateID = cand.id
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: isSel ? "largecircle.fill.circle" : "circle")
                                                    .foregroundStyle(isSel ? Color.accentColor : .secondary)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 6) {
                                                        Text(cand.relativePath)
                                                            .font(.callout.monospaced())
                                                            .foregroundStyle(.primary)
                                                        if cand.id == res.recommended?.id {
                                                            BadgeChip(text: l10n.t("推荐", "Recommended"), tint: .green)
                                                        }
                                                    }
                                                    Text("\(cand.windowsPath ?? cand.path) · \(formatByteCount(cand.size)) · score \(cand.score)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                                Spacer()
                                            }
                                            .padding(6)
                                            .background(RoundedRectangle(cornerRadius: 6).fill(isSel ? Color.accentColor.opacity(0.12) : Color.clear))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(6)
                    }
                }
                .padding(16)
            }
            .scrollContentBackground(.hidden)

            Divider()
            HStack {
                Spacer()
                if isCommitting {
                    ProgressView().controlSize(.small)
                }
                Button(l10n.t("确认导入应用库", "Add to Library")) {
                    Task { await commitImport() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCandidate == nil || isCommitting)
            }
            .padding(14)
            .background(.bar)
        }
        .frame(width: 670, height: 630)
        .onAppear {
            backend = service.recommendedDefaultBackend(isElectron: false)
            if let initialFolder {
                folderPath = initialFolder.path
                appTitle = initialFolder.lastPathComponent
                refreshElectronDetection(folderURL: initialFolder, exePath: nil)
            }
            if selectedBottle.isEmpty { selectedBottle = service.bottlesResponse?.bottles.first?.bottle ?? "" }
            if wineRoot.isEmpty { wineRoot = service.preferredWineRoot }
            if let firstPrefix = service.prefixes.first {
                selectedPrefixPath = firstPrefix.path
                createNewPrefix = false
            } else {
                createNewPrefix = true
            }
            if initialFolder != nil && !service.prefixes.isEmpty {
                Task { await performLinkAndScan() }
            }
        }
    }

    private var canLink: Bool {
        guard !folderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if mode == .crossoverBottle { return !selectedBottle.isEmpty }
        return !effectivePrefixPath.isEmpty && !service.detectedWineEngines.isEmpty
    }

    private var effectivePrefixPath: String {
        if createNewPrefix {
            let safe = (newPrefixName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "DefaultApps" : newPrefixName)
                .replacingOccurrences(of: "/", with: "_")
            return service.defaultPrefixesRoot.appendingPathComponent(safe).path
        }
        return selectedPrefixPath
    }

    private var selectedCandidate: ScannedExecutable? {
        scanResult?.candidates.first(where: { $0.id == selectedCandidateID })
    }

    private func performLinkAndScan() async {
        inlineError = nil
        isScanning = true
        defer { isScanning = false }
        var prefixTarget = effectivePrefixPath
        if mode == .customWine && createNewPrefix && !FileManager.default.fileExists(atPath: prefixTarget + "/system.reg") {
            guard let created = await service.createPrefix(
                name: newPrefixName,
                wineRoot: wineRoot,
                cjkFonts: true,
                dpi: 96,
                preset: preset,
                noWinetricks: (preset == "none")
            ) else {
                inlineError = service.lastError ?? l10n.t("创建目标 Wine 容器失败。", "Failed to create target Wine prefix.")
                return
            }
            prefixTarget = created.path
            selectedPrefixPath = created.path
            createNewPrefix = false
        }
        let res = await service.linkGreenFolder(
            prefixPath: mode == .customWine ? prefixTarget : nil,
            crossoverBottle: mode == .crossoverBottle ? selectedBottle : nil,
            sourceURL: URL(fileURLWithPath: folderPath),
            customName: appTitle
        )
        guard let res else {
            inlineError = service.lastError ?? l10n.t("映射文件夹或扫描可执行文件失败。", "Failed to link folder and scan executables.")
            return
        }
        scannedPrefixPath = (mode == .customWine) ? prefixTarget : ""
        scanResult = res
        if let rec = res.recommended {
            selectedCandidateID = rec.id
            refreshElectronDetection(folderURL: URL(fileURLWithPath: folderPath), exePath: rec.path)
        } else if let first = res.candidates.first {
            selectedCandidateID = first.id
            refreshElectronDetection(folderURL: URL(fileURLWithPath: folderPath), exePath: first.path)
        }
    }

    private func refreshElectronDetection(folderURL: URL, exePath: String?) {
        var detection = ChromiumCompatibility.detectElectronOrChromium(atDirectory: folderURL)
        if !detection.detected, let exePath, !exePath.isEmpty {
            detection = ChromiumCompatibility.detectElectronOrChromium(
                forExecutable: URL(fileURLWithPath: exePath)
            )
        }
        detectedElectronMarkers = detection.markers
        if detection.detected && chromiumCompatMode == .off {
            chromiumCompatMode = detection.recommendedMode
            if backend == .d3dmetal || backend == .accelvk {
                backend = GraphicsBackend(rawValue: detection.recommendedBackend.rawValue) ?? .wineNative
            }
        }
    }

    private func commitImport() async {
        guard !isCommitting, let cand = selectedCandidate else { return }
        isCommitting = true
        defer { isCommitting = false }
        let targetPrefix = scannedPrefixPath.isEmpty ? effectivePrefixPath : scannedPrefixPath
        let itemID = UUID()
        let iconOut = store.iconDestinationPath(for: itemID)
        let gotIcon = await service.extractIcon(exeHostPath: cand.path, outPngPath: iconOut)
        let title = appTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? URL(fileURLWithPath: cand.name).deletingPathExtension().lastPathComponent
            : appTitle
        let item = LibraryItem(
            id: itemID,
            title: title,
            category: category,
            exePath: cand.windowsPath ?? cand.path,
            workingDir: cand.windowsWorkdir ?? URL(fileURLWithPath: cand.path).deletingLastPathComponent().path,
            iconPath: gotIcon ? iconOut : "",
            runnerMode: mode,
            selectedBottle: selectedBottle,
            wineRoot: wineRoot,
            winePrefix: mode == .customWine ? targetPrefix : "",
            graphicsBackend: backend,
            chromiumCompatMode: chromiumCompatMode,
            locale: localeCode,
            linkedSourceFolder: folderPath
        )
        store.add(item)
        dismiss()
    }
}

