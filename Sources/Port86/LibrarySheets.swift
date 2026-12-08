import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
func promptAndExportAppShortcut(for item: LibraryItem, service: BackendService, l10n: L10n) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType.applicationBundle]
    panel.canCreateDirectories = true
    panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    let safeTitle = item.title
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: "-")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\0", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    panel.nameFieldStringValue = "\(safeTitle.isEmpty ? "Port86App" : safeTitle).app"
    panel.message = l10n.t(
        "选择 .app 快捷方式导出位置（默认桌面，双击直接拉起程序）",
        "Choose where to save the standalone macOS .app shortcut"
    )
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    Task {
        let res = await service.exportAppShortcut(for: item, destinationAppURL: dest)
        switch res {
        case .success(let appURL):
            service.appendConsole("[export .app] Created \(appURL.path)")
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        case .failure(let err):
            service.lastError = err.localizedDescription
        }
    }
}

struct GraphicsBackendPickerView: View {
    @Binding var selection: GraphicsBackend
    let runnerMode: LaunchTargetMode
    @ObservedObject var service: BackendService
    let onNavigateToLayers: () -> Void

    @EnvironmentObject var l10n: L10n

    private var resolution: BackendResolution {
        BackendCompatibility.resolve(
            containerKind: runnerMode == .crossoverBottle ? .crossover : .wine,
            requested: selection.rawValue,
            installedLayers: service.installedLayerKinds,
            d3dMetalAvailable: service.isD3DMetalAvailable
        )
    }

    private var allowedBackends: [GraphicsBackend] {
        resolution.allowed.compactMap { GraphicsBackend(rawValue: $0.rawValue) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if allowedBackends.count <= 3 {
                Picker("", selection: $selection) {
                    ForEach(allowedBackends) { b in
                        Text(b.title(l10n)).tag(b)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            } else {
                Picker("", selection: $selection) {
                    ForEach(allowedBackends) { b in
                        Text(b.title(l10n)).tag(b)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(selection.shortDescription(l10n))
                .font(.caption2)
                .foregroundStyle(.secondary)

            if runnerMode == .crossoverBottle {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "CrossOver 容器保留瓶子自身后端；Port86 的 D3DMetal/DXVK/DXMT 覆盖仅适用于独立 Wine 容器。",
                        "CrossOver bottles keep their own backend; Port86 D3DMetal/DXVK/DXMT overlays apply only to standalone Wine containers."
                    ))
                    .font(.caption2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
            } else if let warning = resolution.warning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.caption2)
                }
            } else if selection.requiresExternalLayer && !service.isLayerInstalled(selection) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "尚未下载安装 \(selection.title(l10n)) 转译层。",
                        "\(selection.title(l10n)) translation layer is not installed yet."
                    ))
                    .font(.caption2)
                    Spacer()
                    Button(l10n.t("前往下载安装…", "Download & Install…")) {
                        service.navigateToLayers()
                        onNavigateToLayers()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
            }
        }
        .task {
            if service.graphicsLayers.isEmpty {
                await service.refreshLayers()
            }
            normalizeSelection()
        }
        .onAppear { normalizeSelection() }
        .onChange(of: runnerMode) { _, _ in normalizeSelection() }
        .onChange(of: service.installedLayerKinds) { _, _ in normalizeSelection() }
    }

    private func normalizeSelection() {
        guard let effective = GraphicsBackend(rawValue: resolution.effective.rawValue) else { return }
        if effective != selection {
            selection = effective
        }
    }
}

struct InstallExecutableSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    let initialURL: URL?
    var preferredPrefixPath: String? = nil

    @State private var exeURLString: String = ""
    @State private var mode: LaunchTargetMode = .customWine
    @State private var selectedBottle: String = ""
    @State private var selectedPrefixPath: String = ""
    @State private var createNewPrefix: Bool = false
    @State private var newPrefixName: String = "DefaultApps"
    @State private var wineRoot: String = ""
    @State private var cjkFonts: Bool = true
    @State private var dpi: Int = 96
    @State private var preset: String = "app"
    @State private var category: AppCategory = .app
    @State private var backend: GraphicsBackend = .wineNative
    @State private var chromiumCompatMode: ChromiumCompatMode = .off
    @State private var detectedElectronMarkers: [String] = []
    @State private var localeCode: String = "zh_CN.UTF-8"
    @State private var customTitle: String = ""
    @State private var installResponse: InstallAppResponse?
    @State private var selectedShortcutIDs: Set<String> = []
    @State private var directMode: Bool = false

    private var missingStandaloneWine: Bool {
        mode == .customWine && service.detectedWineEngines.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if missingStandaloneWine {
                        noWineWarningBox
                    }
                    fileSection
                    containerSection
                    optionsSection
                    if let resp = installResponse {
                        discoveredSection(resp)
                    }
                    InstallAppLogBoxView(
                        sessionLogStore: service.sessionLogStore,
                        isInstallingApp: service.isInstallingApp
                    )
                }
                .padding(16)
            }
            .scrollContentBackground(.hidden)
            Divider()
            footer
        }
        .frame(width: 670, height: 630)
        .onAppear {
            if let initialURL {
                exeURLString = initialURL.path
                customTitle = initialURL.deletingPathExtension().lastPathComponent
                inferSelection(for: initialURL)
            }
            if selectedBottle.isEmpty {
                selectedBottle = service.bottlesResponse?.bottles.first?.bottle ?? ""
            }
            if wineRoot.isEmpty {
                wineRoot = service.preferredWineRoot
            }
            if let preferredPrefixPath,
               service.prefixes.contains(where: { $0.path == preferredPrefixPath }) {
                selectedPrefixPath = preferredPrefixPath
                createNewPrefix = false
            } else if let firstPrefix = service.prefixes.first {
                selectedPrefixPath = firstPrefix.path
                createNewPrefix = false
            } else {
                createNewPrefix = true
            }
            if mode == .customWine && service.prefixes.isEmpty && service.detectedWineEngines.isEmpty && !(service.bottlesResponse?.bottles.isEmpty ?? true) {
                mode = .crossoverBottle
            }
        }
    }

    private var header: some View {
        HStack {
            Label(l10n.t("安装或接入 Windows 程序 (.exe / .msi)", "Install or Add Windows Program (.exe / .msi)"), systemImage: "plus.app.fill")
                .font(.headline)
            Spacer()
            Button(l10n.t("关闭", "Close")) {
                if service.isInstallingApp {
                    Task { await service.cancelActiveInstaller(killPrefix: false) }
                }
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(14)
        .background(.bar)
    }

    private var noWineWarningBox: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.t("未检测到独立 Wine 引擎", "No Standalone Wine Engine Installed"))
                    .font(.subheadline.bold())
                Text(l10n.t("请先下载安装 Gcenx Wine，或切换至 CrossOver 容器。", "Download Gcenx Wine first or switch to CrossOver Bottle mode."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    private var fileSection: some View {
        GroupBox(l10n.t("1. 选择 .exe 或 .msi 文件", "1. Select .exe or .msi File")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("/path/to/installer.exe or .msi", text: $exeURLString)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                    Button(l10n.t("浏览…", "Browse…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = false
                        panel.allowsMultipleSelection = false
                        var types: [UTType] = []
                        if let e = UTType(filenameExtension: "exe") { types.append(e) }
                        if let m = UTType(filenameExtension: "msi") { types.append(m) }
                        if !types.isEmpty { panel.allowedContentTypes = types }
                        if panel.runModal() == .OK, let u = panel.url {
                            exeURLString = u.path
                            customTitle = u.deletingPathExtension().lastPathComponent
                            inferSelection(for: u)
                        }
                    }
                    .controlSize(.small)
                }

                Toggle(
                    l10n.t("这是绿色单文件程序（无需运行安装向导，直接加入应用库）", "Standalone single executable (skip installer wizard, add directly to Library)"),
                    isOn: $directMode
                )
                .font(.caption)
                .disabled(exeURLString.lowercased().hasSuffix(".msi"))
            }
            .padding(6)
        }
    }

    private var containerSection: some View {
        GroupBox(l10n.t("2. 选择目标容器与 Wine 引擎", "2. Target Container & Wine Engine")) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("", selection: $mode) {
                    ForEach(LaunchTargetMode.allCases) { m in
                        Text(m.title(l10n)).tag(m)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                if mode == .crossoverBottle {
                    Picker(l10n.t("CrossOver 容器：", "Bottle:"), selection: $selectedBottle) {
                        ForEach(service.bottlesResponse?.bottles ?? []) { b in
                            Text("\(b.bottle) (\(b.installed ? "D3DMetal-x86" : l10n.t("原生", "Stock")))").tag(b.bottle)
                        }
                    }
                } else {
                    Picker(l10n.t("Wine 引擎：", "Wine Engine:"), selection: $wineRoot) {
                        ForEach(service.detectedWineEngines) { eng in
                            Text(eng.pickerLabel(l10n)).tag(eng.wineRoot)
                        }
                    }

                    Toggle(l10n.t("新建独立容器", "Create New Prefix"), isOn: $createNewPrefix)
                        .font(.caption)

                    if createNewPrefix {
                        HStack(spacing: 8) {
                            Text(l10n.t("容器名称：", "Prefix Name:"))
                                .font(.caption)
                                .frame(width: 82, alignment: .leading)
                            TextField("DefaultApps", text: $newPrefixName)
                                .textFieldStyle(.roundedBorder)
                        }
                        HStack(spacing: 12) {
                            Toggle(l10n.t("霞鹜新晰黑（中/日文）+ 平滑", "LXGW Neo XiHei (CN/JP) + Smoothing"), isOn: $cjkFonts)
                                .font(.caption)
                            Picker("DPI:", selection: $dpi) {
                                Text("96 (100%)").tag(96)
                                Text("120 (125%)").tag(120)
                                Text("144 (150%)").tag(144)
                                Text("192 (200%)").tag(192)
                            }
                            .frame(width: 170)
                        }
                        Text(l10n.t("开源中/日文 TrueType 字库；首次使用自动下载并缓存。", "Open-source Chinese/Japanese TrueType font; downloaded and cached on first use."))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(l10n.t("韩文需导入自定义字体或运行 winetricks cjkfonts。", "Korean requires importing custom fonts or running winetricks cjkfonts."))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Picker(l10n.t("运行库预设：", "Preset:"), selection: $preset) {
                            Text(l10n.t("日常软件预设 (vcrun2022+riched20+gdiplus+corefonts)", "Daily App Preset")).tag("app")
                            Text(l10n.t("3D 游戏预设 (vcrun2022+d3dcompiler_47+d3dcompiler_43)", "3D Game Preset")).tag("game")
                            Text(l10n.t("仅中/日文字库（首次下载缓存，不运行 winetricks）", "Fonts Only (download/cache on first use, no Winetricks)")).tag("none")
                        }
                    } else {
                        Picker(l10n.t("已有容器：", "Existing Prefix:"), selection: $selectedPrefixPath) {
                            ForEach(service.prefixes) { p in
                                Text("\(p.name) (\(p.cjkFontsPresent ? l10n.t("已配字体", "Fonts configured") : l10n.t("未配字体", "No fonts")))").tag(p.path)
                            }
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    private var optionsSection: some View {
        GroupBox(l10n.t("3. 分类、区域与渲染后端", "3. Category, Locale & Graphics Backend")) {
            VStack(alignment: .leading, spacing: 8) {
                if directMode {
                    HStack(spacing: 8) {
                        Text(l10n.t("显示名称：", "Display Name:")).font(.caption).frame(width: 82, alignment: .leading)
                        TextField("App Name", text: $customTitle).textFieldStyle(.roundedBorder)
                    }
                }
                HStack(spacing: 12) {
                    Text(l10n.t("分类：", "Category:")).font(.caption).frame(width: 82, alignment: .leading)
                    Picker("", selection: $category) {
                        ForEach(AppCategory.allCases) { c in Text(c.title(l10n)).tag(c) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                    Spacer()
                }
                HStack(alignment: .top, spacing: 12) {
                    Text(l10n.t("图形渲染：", "Graphics:")).font(.caption).frame(width: 82, alignment: .leading).padding(.top, 4)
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
                if directMode || !detectedElectronMarkers.isEmpty {
                    Picker(l10n.t("Electron / Chromium 兼容：", "Electron / Chromium Compat:"), selection: $chromiumCompatMode) {
                        ForEach(ChromiumCompatMode.allCases) { mode in
                            Text(mode.title(l10n)).tag(mode)
                        }
                    }
                    if !detectedElectronMarkers.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(Color.accentColor)
                            Text(l10n.t(
                                "检测到 Electron / Chromium 特征（\(detectedElectronMarkers.joined(separator: ", "))），已自动建议开启兼容模式以消除切页黑块与残影。",
                                "Detected Electron / Chromium markers (\(detectedElectronMarkers.joined(separator: ", "))); compatibility mode is recommended to prevent page-transition artifacts."
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    private func inferSelection(for url: URL) {
        let low = url.lastPathComponent.lowercased()
        if low.contains("setup") || low.contains("install") || url.pathExtension.lowercased() == "msi" {
            category = .app
            backend = .wineNative
            preset = "app"
        } else {
            category = .game
            backend = service.recommendedDefaultBackend(isElectron: false)
            preset = "game"
        }
        let detection = ChromiumCompatibility.detectElectronOrChromium(forExecutable: url)
        detectedElectronMarkers = detection.markers
        if detection.detected {
            chromiumCompatMode = detection.recommendedMode
            backend = GraphicsBackend(rawValue: detection.recommendedBackend.rawValue) ?? .wineNative
        }
    }

    private func discoveredSection(_ resp: InstallAppResponse) -> some View {
        GroupBox(l10n.t("4. 安装结果与捕获到的程序 (\(resp.discoveredApps.count))", "4. Install Result & Discovered Apps (\(resp.discoveredApps.count))")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: resp.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(resp.ok ? .green : .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            resp.ok
                                ? l10n.t("安装程序已完成 (退出码 \(resp.installerExitCode))", "Installer finished successfully (exit code \(resp.installerExitCode))")
                                : l10n.t("安装程序异常退出 (退出码 \(resp.installerExitCode))", "Installer exited with error (code \(resp.installerExitCode))")
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(resp.ok ? .green : .red)

                        if !resp.ok {
                            Text(l10n.t("请展开下方安装输出日志排查原因；如主程序已写入容器，仍可点击重新扫描或手动选择 .exe。", "Check the output log below; you can still rescan or pick an .exe manually."))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else if resp.discoveredApps.isEmpty {
                            Text(l10n.t(
                                "未在容器内检测到新增快捷方式或主程序（如为静默覆盖、驱动组件或安装到自定义路径），可点击下方「手动选择 .exe 入库」。",
                                "No new shortcuts or Program Files executables detected. Use 'Pick .exe Manually' or 'Rescan Container' below."
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        } else if resp.isFallback {
                            Text(l10n.t(
                                "未检测到全新快捷方式，已列出容器内已有/更新后的可用程序供勾选入库。",
                                "No brand-new shortcuts detected; listing existing/updated programs in the container for selection."
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        } else {
                            Text(l10n.t(
                                "已自动捕获新增或本次覆盖更新的程序，请确认勾选并点击右下角「将选中项收入应用库」。",
                                "Captured new or updated executables; review the selection and click 'Add Selected to Library'."
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill((resp.ok ? Color.green : Color.red).opacity(0.12)))

                if !resp.discoveredApps.isEmpty {
                    ForEach(resp.discoveredApps) { sc in
                        Toggle(isOn: Binding(
                            get: { selectedShortcutIDs.contains(sc.id) },
                            set: { checked in
                                if checked { selectedShortcutIDs.insert(sc.id) } else { selectedShortcutIDs.remove(sc.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sc.title).font(.subheadline.weight(.medium))
                                Text(sc.targetWinPath)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await completeAndScanNow() }
                    } label: {
                        Label(l10n.t("重新扫描容器", "Rescan Container"), systemImage: "arrow.clockwise")
                    }
                    Button {
                        Task { await pickManualExecutableAndAdd() }
                    } label: {
                        Label(l10n.t("手动选择 .exe 入库…", "Pick .exe Manually…"), systemImage: "folder.badge.plus")
                    }
                    Spacer()
                }
                .controlSize(.small)
            }
            .padding(6)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if service.isInstallingApp {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text((service.activeOperation?.phase ?? "").isEmpty
                         ? l10n.t("安装器运行中；若主界面已开启或子进程卡在运行库，可随时使用下方控制：", "Installer running; use controls below if done or stuck on a redistributable:")
                         : (service.activeOperation?.phase ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                HStack(spacing: 8) {
                    Button {
                        Task { await completeAndScanNow() }
                    } label: {
                        Label(l10n.t("安装已完成，立即扫描入库", "Finished — Scan Now"), systemImage: "magnifyingglass.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        Task {
                            _ = await service.killStuckRedistributables(
                                prefixPath: mode == .customWine ? effectivePrefixPath : nil,
                                wineRoot: wineRoot,
                                crossoverBottle: mode == .crossoverBottle ? selectedBottle : nil
                            )
                        }
                    } label: {
                        Label(l10n.t("结束卡死的运行库子进程", "Kill Stuck Redistributables"), systemImage: "bolt.slash")
                    }

                    Spacer()

                    Button(role: .destructive) {
                        Task {
                            await service.cancelActiveInstaller(
                                killPrefix: true,
                                prefixPath: mode == .customWine ? effectivePrefixPath : nil,
                                wineRoot: wineRoot,
                                crossoverBottle: mode == .crossoverBottle ? selectedBottle : nil
                            )
                        }
                    } label: {
                        Label(l10n.t("强制停止整个安装 (wineserver -k)", "Force Stop Install"), systemImage: "stop.circle.fill")
                    }
                }
                .controlSize(.small)
            } else {
                HStack {
                    if service.isBusy {
                        ProgressView().controlSize(.small)
                        if let phase = service.activeOperation?.phase, !phase.isEmpty {
                            Text(phase)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if let resp = installResponse, !resp.discoveredApps.isEmpty {
                        Button(l10n.t("将选中项收入应用库", "Add Selected to Library")) {
                            Task { await commitDiscovered(resp) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedShortcutIDs.isEmpty)
                    } else if directMode {
                        Button(l10n.t("直接加入应用库", "Add Directly to Library")) {
                            Task { await addDirectExecutable() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canExecute)
                    } else {
                        Button(l10n.t("运行安装程序并自动扫描", "Run Installer & Capture Shortcuts")) {
                            Task { await runInstallerFlow() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canExecute || service.isInstallingApp)
                    }
                }
            }
        }
        .padding(14)
        .background(.bar)
    }

    private func completeAndScanNow() async {
        service.finishActiveInstaller()
        if let res = await service.scanInstallNow(
            prefixPath: mode == .customWine ? effectivePrefixPath : nil,
            crossoverBottle: mode == .crossoverBottle ? selectedBottle : nil
        ) {
            installResponse = res
            selectedShortcutIDs = (!res.isFallback || res.discoveredApps.count <= 3)
                ? Set(res.discoveredApps.map(\.id))
                : []
        }
    }

    private func pickManualExecutableAndAdd() async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .data]
        if mode == .customWine, !effectivePrefixPath.isEmpty {
            let dc = URL(fileURLWithPath: effectivePrefixPath).appendingPathComponent("drive_c", isDirectory: true)
            if FileManager.default.fileExists(atPath: dc.path) {
                panel.directoryURL = dc
            }
        }
        guard panel.runModal() == .OK, let exeURL = panel.url else { return }
        let itemID = UUID()
        let title = exeURL.deletingPathExtension().lastPathComponent
        let iconOut = store.iconDestinationPath(for: itemID)
        let gotIcon = await service.extractIcon(exeHostPath: exeURL.path, outPngPath: iconOut)
        let detection = ChromiumCompatibility.detectElectronOrChromium(forExecutable: exeURL)
        let resolvedBackend: GraphicsBackend = detection.detected
            ? (GraphicsBackend(rawValue: detection.recommendedBackend.rawValue) ?? .wineNative)
            : backend
        let item = LibraryItem(
            id: itemID,
            title: title,
            category: category,
            exePath: exeURL.path,
            workingDir: exeURL.deletingLastPathComponent().path,
            iconPath: gotIcon ? iconOut : "",
            runnerMode: mode,
            selectedBottle: selectedBottle,
            wineRoot: wineRoot,
            winePrefix: mode == .customWine ? effectivePrefixPath : "",
            graphicsBackend: resolvedBackend,
            chromiumCompatMode: detection.recommendedMode,
            locale: localeCode
        )
        store.add(item)
        dismiss()
    }

    private var effectivePrefixPath: String {
        if createNewPrefix {
            let safe = (newPrefixName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "DefaultApps" : newPrefixName)
                .replacingOccurrences(of: "/", with: "_")
            return service.defaultPrefixesRoot.appendingPathComponent(safe).path
        }
        return selectedPrefixPath
    }

    private var canExecute: Bool {
        guard !exeURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch mode {
        case .crossoverBottle: return !selectedBottle.isEmpty
        case .customWine: return !effectivePrefixPath.isEmpty && !service.detectedWineEngines.isEmpty
        }
    }

    private func runInstallerFlow() async {
        let url = URL(fileURLWithPath: exeURLString)
        let res = await service.runInstallerApp(
            installerURL: url,
            mode: mode,
            selectedBottle: selectedBottle,
            wineRoot: wineRoot,
            prefixPath: effectivePrefixPath,
            backend: backend,
            autoInit: true,
            cjkFonts: cjkFonts,
            dpi: dpi,
            preset: preset,
            locale: localeCode
        )
        installResponse = res
        if let res {
            selectedShortcutIDs = (!res.isFallback || res.discoveredApps.count <= 3)
                ? Set(res.discoveredApps.map(\.id))
                : []
        }
    }

    private func addDirectExecutable() async {
        var targetPrefix = effectivePrefixPath
        if mode == .customWine && createNewPrefix {
            guard let created = await service.createPrefix(
                name: newPrefixName,
                wineRoot: wineRoot,
                cjkFonts: cjkFonts,
                dpi: dpi,
                preset: preset,
                noWinetricks: preset == "none"
            ) else {
                return
            }
            targetPrefix = created.path
            selectedPrefixPath = created.path
            createNewPrefix = false
        }
        let itemID = UUID()
        let exeURL = URL(fileURLWithPath: exeURLString)
        let title = customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? exeURL.deletingPathExtension().lastPathComponent
            : customTitle
        let iconOut = store.iconDestinationPath(for: itemID)
        let gotIcon = await service.extractIcon(exeHostPath: exeURL.path, outPngPath: iconOut)

        let item = LibraryItem(
            id: itemID,
            title: title,
            category: category,
            exePath: exeURL.path,
            workingDir: exeURL.deletingLastPathComponent().path,
            iconPath: gotIcon ? iconOut : "",
            runnerMode: mode,
            selectedBottle: selectedBottle,
            wineRoot: wineRoot,
            winePrefix: targetPrefix,
            graphicsBackend: backend,
            chromiumCompatMode: chromiumCompatMode,
            locale: localeCode
        )
        store.add(item)
        dismiss()
    }

    private func commitDiscovered(_ resp: InstallAppResponse) async {
        for sc in resp.discoveredApps where selectedShortcutIDs.contains(sc.id) {
            let itemID = UUID()
            var iconPath = ""
            var detectedCompat: ChromiumCompatMode = .off
            var resolvedBackend: GraphicsBackend = backend
            if let hostExe = sc.targetHostPath, !hostExe.isEmpty {
                let iconOut = store.iconDestinationPath(for: itemID)
                if await service.extractIcon(exeHostPath: hostExe, outPngPath: iconOut) {
                    iconPath = iconOut
                }
                let detection = ChromiumCompatibility.detectElectronOrChromium(
                    forExecutable: URL(fileURLWithPath: hostExe)
                )
                detectedCompat = detection.recommendedMode
                if detection.detected {
                    resolvedBackend = GraphicsBackend(rawValue: detection.recommendedBackend.rawValue) ?? .wineNative
                }
            }
            let item = LibraryItem(
                id: itemID,
                title: sc.title,
                category: category,
                exePath: sc.targetWinPath,
                workingDir: sc.workingDir,
                arguments: sc.arguments,
                iconPath: iconPath,
                runnerMode: mode,
                selectedBottle: selectedBottle,
                wineRoot: wineRoot,
                winePrefix: mode == .customWine ? resp.root : "",
                graphicsBackend: resolvedBackend,
                chromiumCompatMode: detectedCompat,
                locale: localeCode
            )
            store.add(item)
        }
        dismiss()
    }
}

private struct InstallAppLogBoxView: View {
    @ObservedObject var sessionLogStore: SessionLogStore
    let isInstallingApp: Bool
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        if isInstallingApp || !sessionLogStore.liveLog.isEmpty {
            GroupBox(l10n.t("安装输出日志", "Installer Output")) {
                ReadOnlyLogTextView(
                    text: sessionLogStore.liveLog,
                    autoScrollToBottom: true,
                    fontSize: 10.5
                )
                .frame(height: 110)
            }
        }
    }
}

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

private enum LibraryItemConfigTab: String, CaseIterable, Identifiable {
    case general
    case runner
    case advanced

    var id: String { rawValue }
}

struct EditLibraryItemSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var draft: LibraryItem
    @State private var newEnvKey: String = ""
    @State private var newEnvVal: String = ""
    @State private var newDllName: String = ""
    @State private var newDllMode: String = "n,b"
    @State private var selectedTab: LibraryItemConfigTab = .general
    @State private var showDebugOptions = false
    @State private var virtualDesktopPreset: VirtualDesktopPreset = .hd720
    @State private var copiedCommandPreview = false

    init(service: BackendService, store: LibraryStore, item: LibraryItem) {
        self.service = service
        self.store = store
        _draft = State(initialValue: item)
        _virtualDesktopPreset = State(
            initialValue: VirtualDesktopPreset.matching(resolution: item.virtualDesktopResolution)
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                LibraryItemIcon(item: draft, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(draft.title.isEmpty ? l10n.t("编辑程序配置", "Configure Program") : draft.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(l10n.t("程序配置", "Program Settings"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Picker("", selection: $selectedTab) {
                    Text(l10n.t("通用", "General")).tag(LibraryItemConfigTab.general)
                    Text(l10n.t("运行器与图形", "Runner & Graphics")).tag(LibraryItemConfigTab.runner)
                    Text(l10n.t("高级", "Advanced")).tag(LibraryItemConfigTab.advanced)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 310)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()

            Form {
                if selectedTab == .general {
                    Section(l10n.t("基本信息", "General")) {
                        TextField(l10n.t("名称", "Title"), text: $draft.title)
                        Picker(l10n.t("分类", "Category"), selection: $draft.category) {
                            ForEach(AppCategory.allCases) { c in Text(c.title(l10n)).tag(c) }
                        }
                        .pickerStyle(.segmented)
                    }

                    Section(l10n.t("路径与启动参数", "Executable & Arguments")) {
                        LabeledContent(l10n.t("可执行文件", "Executable")) {
                            HStack(spacing: 6) {
                                TextField("", text: $draft.exePath)
                                    .font(.caption.monospaced())
                                    .labelsHidden()
                                Button(l10n.t("浏览…", "Browse…")) { browseExecutable() }
                                    .controlSize(.small)
                            }
                        }
                        LabeledContent(l10n.t("工作目录", "Work Dir")) {
                            HStack(spacing: 6) {
                                TextField("", text: $draft.workingDir)
                                    .font(.caption.monospaced())
                                    .labelsHidden()
                                Button(l10n.t("浏览…", "Browse…")) { browseWorkingDirectory() }
                                    .controlSize(.small)
                            }
                        }
                        TextField(l10n.t("启动参数", "Arguments"), text: $draft.arguments)
                            .font(.caption.monospaced())
                    }

                    Section(l10n.t("图标", "Icon")) {
                        HStack(spacing: 8) {
                            LibraryItemIcon(item: draft, size: 40)
                            Button(l10n.t("从 .exe 提取", "Extract from .exe")) {
                                Task {
                                    if let host = service.resolveHostPath(forPath: draft.exePath, item: draft) {
                                        let dst = store.iconDestinationPath(for: draft.id)
                                        if await service.extractIcon(exeHostPath: host, outPngPath: dst) {
                                            draft.iconPath = dst
                                        }
                                    }
                                }
                            }
                            Button(l10n.t("选择图片…", "Choose Image…")) {
                                let p = NSOpenPanel()
                                p.allowedContentTypes = [.png, .icns, .jpeg]
                                if p.runModal() == .OK, let u = p.url { draft.iconPath = u.path }
                            }
                            if !draft.iconPath.isEmpty {
                                Button(l10n.t("清除", "Clear"), role: .destructive) { draft.iconPath = "" }
                            }
                            Spacer()
                        }
                        .controlSize(.small)
                    }
                }

                if selectedTab == .runner {
                    Section(l10n.t("运行器与容器", "Runner & Container")) {
                        Picker(l10n.t("运行模式", "Mode"), selection: $draft.runnerMode) {
                            ForEach(LaunchTargetMode.allCases) { m in Text(m.title(l10n)).tag(m) }
                        }
                        .pickerStyle(.segmented)

                        if draft.runnerMode == .crossoverBottle {
                            Picker(l10n.t("CrossOver 容器", "Bottle"), selection: $draft.selectedBottle) {
                                ForEach(service.bottlesResponse?.bottles ?? []) { b in Text(b.bottle).tag(b.bottle) }
                            }
                        } else {
                            Picker(l10n.t("Wine 引擎", "Wine Engine"), selection: $draft.wineRoot) {
                                ForEach(service.detectedWineEngines) { e in Text(e.pickerLabel(l10n)).tag(e.wineRoot) }
                            }
                            Picker(l10n.t("Wine 容器", "Container"), selection: $draft.winePrefix) {
                                ForEach(service.prefixes) { p in Text(p.name).tag(p.path) }
                                if !draft.winePrefix.isEmpty && !service.prefixes.contains(where: { $0.path == draft.winePrefix }) {
                                    Text(draft.winePrefix).tag(draft.winePrefix)
                                }
                            }
                        }
                    }

                    Section(l10n.t("图形后端与区域设置", "Graphics & Locale")) {
                        GraphicsBackendPickerView(
                            selection: $draft.graphicsBackend,
                            runnerMode: draft.runnerMode,
                            service: service,
                            onNavigateToLayers: { dismiss() }
                        )

                        Picker(l10n.t("区域设置 (Locale)", "Locale"), selection: $draft.locale) {
                            ForEach(AppLocaleOption.all) { opt in
                                Text(l10n.t(opt.labelZh, opt.labelEn)).tag(opt.code)
                            }
                        }

                        Picker(
                            l10n.t("Electron / Chromium 兼容模式", "Electron / Chromium Compatibility"),
                            selection: $draft.chromiumCompatMode
                        ) {
                            ForEach(ChromiumCompatMode.allCases) { mode in
                                Text(mode.title(l10n)).tag(mode)
                            }
                        }

                        Text(draft.chromiumCompatMode.description(l10n))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Picker(
                            l10n.t("原生性能监控浮层", "Performance HUD Overlay"),
                            selection: $draft.hudOverride
                        ) {
                            ForEach(HUDOverride.allCases) { ov in
                                Text(ov.title(l10n)).tag(ov)
                            }
                        }

                        if isSteamEntry {
                            Picker(
                                l10n.t("Steam UI 缩放倍率", "Steam UI Scaling"),
                                selection: $draft.steamUIScaleOverride
                            ) {
                                Text(l10n.t(
                                    "跟随全局设置（\(service.globalSteamUIScale.localizedLabelZH)）",
                                    "Follow Global Setting (\(service.globalSteamUIScale.localizedLabelEN))"
                                ))
                                .tag(SteamUIScaleMode?.none)
                                ForEach(SteamUIScaleMode.allCases) { mode in
                                    Text(mode.title(l10n)).tag(Optional(mode))
                                }
                            }

                            Toggle(
                                l10n.t("关闭 Steam 网页硬件加速 (GPUAccelWebViews=0)", "Disable Steam WebView GPU Acceleration"),
                                isOn: $draft.steamAntiFlicker
                            )
                        }

                        if !isSteamEntry && (draft.chromiumCompatMode == .off || draft.graphicsBackend == .d3dmetal || draft.graphicsBackend == .accelvk) && !detectedDraftElectronMarkers.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(Color.accentColor)
                                Text(l10n.t(
                                    "检测到 Electron / Chromium 特征（\(detectedDraftElectronMarkers.joined(separator: ", "))），建议使用 WineD3D + 软件渲染兜底。",
                                    "Detected Electron / Chromium markers (\(detectedDraftElectronMarkers.joined(separator: ", "))); WineD3D + Software Rendering Fallback is recommended."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                Button(l10n.t("一键开启", "Enable")) {
                                    draft.chromiumCompatMode = .softwareFallback
                                    draft.graphicsBackend = .wineNative
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                            .padding(8)
                            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }

                    Section(l10n.t("虚拟桌面与同步", "Virtual Desktop & Sync")) {
                        Picker(l10n.t("Wine 同步模式", "Wine Sync Mode"), selection: $draft.options.syncMode) {
                            ForEach(WineSyncMode.allCases) { mode in
                                Text(l10n.t(mode.labelZH, mode.labelEN)).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: draft.options.syncMode) { _, mode in
                            switch mode {
                            case .auto:
                                break
                            case .msync:
                                draft.options.msync = true
                                draft.options.esync = false
                            case .esync:
                                draft.options.msync = false
                                draft.options.esync = true
                            case .none:
                                draft.options.msync = false
                                draft.options.esync = false
                            }
                        }

                        Text(l10n.t(draft.options.syncMode.descriptionZH, draft.options.syncMode.descriptionEN))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Toggle(
                            l10n.t("在独立虚拟桌面窗口内运行 (explorer /desktop)", "Run inside Wine Virtual Desktop"),
                            isOn: $draft.virtualDesktopEnabled
                        )
                        if draft.virtualDesktopEnabled {
                            Picker(l10n.t("分辨率预设", "Resolution Preset"), selection: $virtualDesktopPreset) {
                                ForEach(VirtualDesktopPreset.allCases) { preset in
                                    Text(l10n.t(preset.labelZH, preset.labelEN)).tag(preset)
                                }
                            }
                            .pickerStyle(.segmented)
                            .onChange(of: virtualDesktopPreset) { _, nextPreset in
                                if nextPreset != .custom {
                                    draft.virtualDesktopResolution = nextPreset.rawValue
                                }
                            }

                            if virtualDesktopPreset == .custom {
                                LabeledContent(l10n.t("自定义分辨率", "Custom Resolution")) {
                                    TextField("1280x720", text: $draft.virtualDesktopResolution)
                                        .font(.caption.monospaced())
                                        .frame(width: 140)
                                }
                            }
                        }

                        Picker(l10n.t("帧率上限 (DXVK_FRAME_RATE)", "Frame Rate Cap (DXVK_FRAME_RATE)"), selection: $draft.dxvkFrameRate) {
                            ForEach(FrameRateCapPreset.allCases) { preset in
                                Text(preset.label(isChinese: l10n.language == .zhHans)).tag(preset.rawValue)
                            }
                            if FrameRateCapPreset(rawValue: draft.dxvkFrameRate) == nil {
                                Text("\(draft.dxvkFrameRate) FPS").tag(draft.dxvkFrameRate)
                            }
                        }
                        .pickerStyle(.menu)

                        TextField(
                            l10n.t("启动前命令", "Pre-launch Command"),
                            text: $draft.preLaunchCommand,
                            prompt: Text(l10n.t("可选 shell 预处理命令", "Optional shell hook"))
                        )
                        .font(.caption.monospaced())
                        Toggle(l10n.t("禁用着色器缓存", "Disable Shader Cache"), isOn: $draft.noCache)
                    }
                }

                if selectedTab == .advanced {
                    if draft.graphicsBackend == .d3dmetal {
                        Section(l10n.t("D3DMetal-x86 调优", "D3DMetal-x86 Options")) {
                            Toggle("Metal HUD", isOn: $draft.options.hud)
                            Toggle("MetalFX Compat", isOn: $draft.options.metalfx)
                            Toggle("Spatial Upscale", isOn: $draft.options.metalfxSpatial)
                            DisclosureGroup(
                                l10n.t("开发者调试选项", "Developer Diagnostics"),
                                isExpanded: $showDebugOptions
                            ) {
                                Toggle("Extended HUD", isOn: $draft.options.extendedHud)
                                Toggle("DXR Raytracing", isOn: $draft.options.dxrEnabled)
                                Toggle("AMD GPU Errors", isOn: $draft.options.gpuErrors)
                                Toggle("MTL_DEBUG_LAYER", isOn: $draft.options.debugMetal)
                                Toggle(l10n.t("性能剖析 Profile", "Mullion Profile"), isOn: $draft.profile)
                            }
                        }
                    } else if draft.graphicsBackend == .dxvk {
                        Section(l10n.t("DXVK-macOS 调优", "DXVK-macOS Tuning")) {
                            Picker("DXVK_HUD", selection: $draft.dxvkHud) {
                                Text(l10n.t("默认（跟随 Metal HUD）", "Default (Follow HUD Toggle)")).tag("")
                                Text("fps,devinfo").tag("fps,devinfo")
                                Text("fps").tag("fps")
                                Text("full").tag("full")
                            }
                            LabeledContent(l10n.t("锁帧上限", "Frame Cap")) {
                                HStack(spacing: 6) {
                                    TextField("0", value: $draft.dxvkFrameRate, format: .number)
                                        .font(.caption.monospaced())
                                        .frame(width: 64)
                                    ForEach([0, 30, 60, 120, 144], id: \.self) { fps in
                                        Button(fps == 0 ? l10n.t("不限", "Uncapped") : "\(fps)") {
                                            draft.dxvkFrameRate = fps
                                        }
                                        .controlSize(.mini)
                                    }
                                }
                            }
                            Toggle(
                                l10n.t("关闭 MoltenVK Argument Buffers", "Disable MoltenVK Argument Buffers"),
                                isOn: $draft.dxvkDisableMetalArgBuffers
                            )
                        }
                    } else if draft.graphicsBackend == .dxmt {
                        Section(l10n.t("DXMT 调优", "DXMT Tuning")) {
                            Toggle("DXMT_HUD=1", isOn: $draft.dxmtHud)
                        }
                    } else {
                        Section(l10n.t("WineD3D 选项", "WineD3D Options")) {
                            Toggle("Metal HUD", isOn: $draft.options.hud)
                        }
                    }

                    Section(l10n.t("DLL 覆写 (WINEDLLOVERRIDES)", "DLL Overrides (WINEDLLOVERRIDES)")) {
                        HStack(spacing: 6) {
                            Text(l10n.t("预设", "Presets"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach([("winmm", "n,b"), ("version", "n,b"), ("dinput8", "n,b"), ("dsound", "n,b")], id: \.0) { dll, mode in
                                Button("+ \(dll)=\(mode)") { draft.dllOverrides[dll] = mode }
                                    .controlSize(.mini)
                            }
                            Spacer()
                        }

                        ForEach(draft.dllOverrides.keys.sorted(), id: \.self) { dll in
                            HStack {
                                Text("\(dll) = \(draft.dllOverrides[dll] ?? "")")
                                    .font(.caption.monospaced())
                                Spacer()
                                Button(role: .destructive) {
                                    draft.dllOverrides.removeValue(forKey: dll)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }

                        HStack(spacing: 6) {
                            TextField("winmm", text: $newDllName)
                                .frame(width: 150)
                            Picker("", selection: $newDllMode) {
                                Text("n,b (原生优先)").tag("n,b")
                                Text("b,n (内置优先)").tag("b,n")
                                Text("n (仅原生)").tag("n")
                                Text("b (仅内置)").tag("b")
                            }
                            .labelsHidden()
                            .frame(width: 140)
                            Button(l10n.t("添加", "Add")) {
                                let raw = newDllName.trimmingCharacters(in: .whitespacesAndNewlines)
                                let clean = raw.lowercased().hasSuffix(".dll") ? String(raw.dropLast(4)) : raw
                                guard !clean.isEmpty else { return }
                                draft.dllOverrides[clean] = newDllMode
                                newDllName = ""
                            }
                            .controlSize(.small)
                        }
                    }

                    Section(l10n.t("环境变量", "Environment Variables")) {
                        ForEach(draft.customEnv.keys.sorted(), id: \.self) { key in
                            HStack {
                                Text("\(key)=\(draft.customEnv[key] ?? "")")
                                    .font(.caption.monospaced())
                                Spacer()
                                Button(role: .destructive) {
                                    draft.customEnv.removeValue(forKey: key)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        HStack(spacing: 6) {
                            TextField("KEY", text: $newEnvKey).frame(width: 150)
                            TextField("VALUE", text: $newEnvVal)
                            Button(l10n.t("添加", "Add")) {
                                let k = newEnvKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !k.isEmpty else { return }
                                draft.customEnv[k] = newEnvVal
                                newEnvKey = ""
                                newEnvVal = ""
                            }
                            .controlSize(.small)
                        }
                    }

                    Section(l10n.t("预览最终生效命令与环境变量", "Effective Launch Command & Environment Preview")) {
                        let preview = buildEffectiveCommandPreview()
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(l10n.t(
                                    "只读实时预览（反映当前未保存的调优与环境变量，方便终端排错）",
                                    "Read-only live preview reflecting current settings for easy troubleshooting."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(preview.copyableShellPreview, forType: .string)
                                    copiedCommandPreview = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                        copiedCommandPreview = false
                                    }
                                } label: {
                                    Label(
                                        copiedCommandPreview
                                            ? l10n.t("已复制", "Copied")
                                            : l10n.t("一键复制", "Copy Command"),
                                        systemImage: copiedCommandPreview ? "checkmark" : "doc.on.doc"
                                    )
                                }
                                .controlSize(.small)
                            }

                            ScrollView([.vertical, .horizontal]) {
                                Text(preview.copyableShellPreview)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                            }
                            .frame(minHeight: 110, maxHeight: 170)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                            )
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
            if let err = hardValidationError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    Text(err).font(.caption2).foregroundStyle(.red)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08))
            } else if let warn = softPathWarning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(warn).font(.caption2).foregroundStyle(.orange)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.08))
            }
            HStack {
                if isManagedSteamClient {
                    Button(l10n.t("恢复默认配置", "Reset to Defaults"), role: .destructive) {
                        service.resetSteamClientConfig()
                        dismiss()
                    }
                } else {
                    Button(l10n.t("删除条目", "Delete"), role: .destructive) {
                        store.delete(id: draft.id)
                        dismiss()
                    }
                }
                Button {
                    promptAndExportAppShortcut(for: draft, service: service, l10n: l10n)
                } label: {
                    Label(l10n.t("导出 .app 快捷方式…", "Export .app Shortcut…"), systemImage: "square.and.arrow.up.on.square")
                }
                Spacer()
                Button(l10n.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(l10n.t("保存", "Save")) {
                    draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.exePath = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.workingDir = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isManagedSteamClient {
                        service.saveSteamClientConfig(from: draft)
                    } else {
                        store.update(draft)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(hardValidationError != nil)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 660, height: 620)
    }

    private var isSteamEntry: Bool {
        draft.isSteamProduct || SteamCompat.isSteamExecutable(draft.exePath)
    }

    private func buildEffectiveCommandPreview() -> EffectiveLaunchCommandPreview {
        let exe = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let splitArgs = service.splitShellArgs(draft.arguments)
        let rawCwd = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let workDir = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
            workingDir: rawCwd.isEmpty ? nil : rawCwd,
            exePath: exe,
            prefixPath: draft.winePrefix
        )
        let isElectron = ChromiumCompatibility.isElectronOrChromiumApp(
            exePath: exe,
            mode: draft.chromiumCompatMode,
            prefixPath: draft.winePrefix
        )
        let resolution = service.backendResolution(for: draft)
        let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? draft.graphicsBackend
        let backendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine
        let effectiveHUD = service.hudManager.effectiveMode(for: draft.hudOverride) != .off

        let baseEngine = service.resolveWineEngine(forRoot: draft.wineRoot)
        let wineBin = baseEngine?.runner ?? "/path/to/wine"
        let wineRoot = baseEngine?.wineRoot ?? draft.wineRoot
        let accelVKDir = service.installedLayerPath(for: .accelvk)
        let vkd3dCache = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Port86/vkd3d-proton", isDirectory: true).path
        let d3dMetalRT = service.resolvedRuntimePath

        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: backendKind,
            wineRoot: wineRoot.isEmpty ? "/path/to/wine" : wineRoot,
            frameworksDir: baseEngine?.frameworksDir,
            prefixPath: draft.winePrefix,
            accelVKDir: accelVKDir,
            vkd3dCacheDir: backendKind == .accelvk ? vkd3dCache : nil,
            d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
            locale: draft.locale,
            userDLLOverrides: draft.dllOverrides,
            userEnv: draft.customEnv,
            baseEnv: [:],
            hudEnabled: effectiveHUD,
            syncMode: draft.options.syncMode,
            msync: draft.options.msync,
            esync: draft.options.esync,
            dxvkDisableMetalArgBuffers: draft.dxvkDisableMetalArgBuffers,
            dxvkHud: draft.dxvkHud,
            dxvkFrameRate: draft.dxvkFrameRate,
            dxmtHud: draft.dxmtHud,
            isElectronOrChromium: isElectron,
            workingDir: workDir
        ))

        let appArgs = ChromiumCompatibility.mergeLaunchArguments(
            mode: draft.chromiumCompatMode,
            existingArgs: splitArgs
        )
        let wineArgs = WineCommandInvocation.buildWineArguments(
            exePath: exe.isEmpty ? "<executable.exe>" : exe,
            appArguments: appArgs,
            virtualDesktopEnabled: draft.virtualDesktopEnabled,
            virtualDesktopResolution: draft.virtualDesktopResolution
        )
        return LaunchCommandPreviewBuilder.build(
            executablePath: wineBin,
            arguments: wineArgs,
            environment: env,
            userEnvKeys: Set(draft.customEnv.keys),
            workingDirectory: workDir,
            preLaunchCommand: draft.preLaunchCommand
        )
    }

    private var isManagedSteamClient: Bool {
        draft.isManagedSteamClient
            || (draft.isSteamProduct && !store.items.contains(where: { $0.id == draft.id }))
    }

    private var hardValidationError: String? {
        if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("应用名称不能为空。", "Title cannot be empty.")
        }
        if isManagedSteamClient {
            return nil
        }
        if draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("可执行文件路径不能为空。", "Executable path cannot be empty.")
        }
        if draft.runnerMode == .crossoverBottle && draft.selectedBottle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("请选择目标 CrossOver 容器。", "Please select a CrossOver bottle.")
        }
        if draft.runnerMode == .customWine && draft.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return l10n.t("请选择目标 Wine 容器目录。", "Please select a target Wine prefix.")
        }
        return nil
    }

    private var detectedDraftElectronMarkers: [String] {
        if let hostExe = service.resolveHostPathStrict(forPath: draft.exePath, item: draft) {
            let res = ChromiumCompatibility.detectElectronOrChromium(
                forExecutable: URL(fileURLWithPath: hostExe)
            )
            if res.detected { return res.markers }
        }
        if let linked = draft.linkedSourceFolder, !linked.isEmpty {
            let res = ChromiumCompatibility.detectElectronOrChromium(
                atDirectory: URL(fileURLWithPath: linked)
            )
            if res.detected { return res.markers }
        }
        return []
    }

    private var softPathWarning: String? {
        if isManagedSteamClient {
            return nil
        }
        let exe = draft.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !exe.isEmpty && (exe.contains("/") || exe.contains("\\") || exe.contains(":")) {
            if service.resolveHostPathStrict(forPath: exe, item: draft) == nil {
                return l10n.t(
                    "提示：当前无法在磁盘定位该可执行文件，请检查路径或目标容器是否存在。",
                    "Warning: Executable path could not be resolved inside the target prefix/host."
                )
            }
        }
        let wd = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wd.isEmpty && (wd.contains("/") || wd.contains("\\") || wd.contains(":")) {
            if service.resolveHostPathStrict(forPath: wd, item: draft) == nil {
                return l10n.t(
                    "提示：工作目录当前在磁盘上不可见，请确认目录是否正确。",
                    "Warning: Working directory could not be resolved on disk."
                )
            }
        }
        return nil
    }

    private func normalizeComparablePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "\\")
            .lowercased()
        while s.count > 3 && s.hasSuffix("\\") {
            s.removeLast()
        }
        return s
    }

    private func windowsParentDirectory(_ rawExe: String) -> String {
        let trimmed = rawExe.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let idx = trimmed.lastIndex(where: { $0 == "\\" || $0 == "/" }) {
            let prefix = String(trimmed[..<idx])
            if prefix.count == 2 && prefix.last == ":" {
                return prefix + "\\"
            }
            return prefix
        }
        return ""
    }

    private func browseExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.allowedContentTypes = ["exe", "msi", "bat", "cmd"].compactMap { UTType(filenameExtension: $0) }
        panel.message = l10n.t(
            "选择 Windows 可执行文件 (.exe / .msi / .bat / .cmd)",
            "Choose a Windows executable (.exe / .msi / .bat / .cmd)"
        )
        if let dirURL = service.initialDirectoryURL(for: draft.exePath, item: draft) {
            panel.directoryURL = dirURL
        }
        guard panel.runModal() == .OK, let pickedURL = panel.url else { return }

        let oldExeParentNorm = normalizeComparablePath(windowsParentDirectory(draft.exePath))
        let oldHostParentNorm = normalizeComparablePath(
            service.resolveHostPath(forPath: draft.exePath, item: draft)
                .map { URL(fileURLWithPath: $0).deletingLastPathComponent().path } ?? ""
        )
        let currentWorkNorm = normalizeComparablePath(draft.workingDir)

        let newExePath = service.hostPathToContainerPath(pickedURL, item: draft)
        let newWorkDir = service.hostPathToContainerPath(pickedURL.deletingLastPathComponent(), item: draft)
        draft.exePath = newExePath

        if currentWorkNorm.isEmpty
            || (!oldExeParentNorm.isEmpty && currentWorkNorm == oldExeParentNorm)
            || (!oldHostParentNorm.isEmpty && currentWorkNorm == oldHostParentNorm) {
            draft.workingDir = newWorkDir
        }
    }

    private func browseWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.message = l10n.t("选择程序运行时的工作目录", "Choose working directory for launching this app")
        let seedPath = draft.workingDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? draft.exePath : draft.workingDir
        if let dirURL = service.initialDirectoryURL(for: seedPath, item: draft) {
            panel.directoryURL = dirURL
        }
        guard panel.runModal() == .OK, let pickedURL = panel.url else { return }
        draft.workingDir = service.hostPathToContainerPath(pickedURL, item: draft)
    }
}

struct BatchScanSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    enum ScanSource: Int {
        case steamCommonFolder = 0
        case prefixShortcuts = 1
    }

    struct FolderHit: Identifiable {
        let id = UUID()
        let folderURL: URL
        let exe: ScannedExecutable
    }

    @State private var tab: ScanSource = .steamCommonFolder
    @State private var rootFolder: String = ""
    @State private var selectedPrefixPath: String = ""
    @State private var wineRoot: String = ""
    @State private var folderHits: [FolderHit] = []
    @State private var shortcuts: [DiscoveredShortcut] = []
    @State private var selectedIDs: Set<String> = []
    @State private var isScanning: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(l10n.t("批量扫描导入 (Steam 库 / 容器快捷方式)", "Batch Scan & Import"), systemImage: "magnifyingglass.circle")
                    .font(.headline)
                Spacer()
                Button(l10n.t("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            .background(.bar)
            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Picker("", selection: $tab) {
                    Text(l10n.t("扫描游戏/软件库根目录 (如 steamapps/common)", "Scan Library Folder (e.g. steamapps/common)")).tag(ScanSource.steamCommonFolder)
                    Text(l10n.t("扫描已有容器菜单快捷方式 (.lnk)", "Scan Prefix Start Menu Shortcuts (.lnk)")).tag(ScanSource.prefixShortcuts)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Picker(l10n.t("关联容器：", "Target Prefix:"), selection: $selectedPrefixPath) {
                        ForEach(service.prefixes) { p in Text(p.name).tag(p.path) }
                    }
                    Picker(l10n.t("引擎：", "Engine:"), selection: $wineRoot) {
                        ForEach(service.detectedWineEngines) { e in Text(e.pickerLabel(l10n)).tag(e.wineRoot) }
                    }
                }

                if tab == .steamCommonFolder {
                    HStack(spacing: 8) {
                        TextField("/path/to/steamapps/common", text: $rootFolder).textFieldStyle(.roundedBorder).font(.caption.monospaced())
                        Button(l10n.t("选择…", "Browse…")) {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true
                            p.canChooseFiles = false
                            if p.runModal() == .OK, let u = p.url { rootFolder = u.path }
                        }
                        .controlSize(.small)
                        Button(l10n.t("扫描子目录", "Scan")) { Task { await scanCommonFolders() } }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(rootFolder.isEmpty || isScanning)
                    }
                } else {
                    Button(l10n.t("扫描容器快捷方式", "Scan Shortcuts")) { Task { await scanExistingShortcuts() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(selectedPrefixPath.isEmpty || isScanning)
                }

                if isScanning { ProgressView(l10n.t("正在扫描…", "Scanning…")) }

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if tab == .steamCommonFolder {
                            ForEach(folderHits) { hit in
                                let key = hit.folderURL.path
                                Toggle(isOn: Binding(
                                    get: { selectedIDs.contains(key) },
                                    set: { if $0 { selectedIDs.insert(key) } else { selectedIDs.remove(key) } }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.folderURL.lastPathComponent).font(.subheadline.weight(.medium))
                                        Text(hit.exe.relativePath).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } else {
                            ForEach(shortcuts) { sc in
                                Toggle(isOn: Binding(
                                    get: { selectedIDs.contains(sc.id) },
                                    set: { if $0 { selectedIDs.insert(sc.id) } else { selectedIDs.remove(sc.id) } }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sc.title).font(.subheadline.weight(.medium))
                                        Text(sc.targetWinPath).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollContentBackground(.hidden)
            }
            .padding(16)

            Divider()
            HStack {
                Spacer()
                Button(l10n.t("批量导入选中项", "Import Selected")) {
                    Task { await commitBatchImport() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedIDs.isEmpty || selectedPrefixPath.isEmpty)
            }
            .padding(14)
            .background(.bar)
        }
        .frame(width: 640, height: 520)
        .onAppear {
            if selectedPrefixPath.isEmpty { selectedPrefixPath = service.prefixes.first?.path ?? "" }
            if wineRoot.isEmpty { wineRoot = service.preferredWineRoot }
        }
    }

    private func scanCommonFolders() async {
        isScanning = true
        folderHits = []
        selectedIDs = []
        let base = URL(fileURLWithPath: rootFolder)
        let subdirs = await Task.detached(priority: .userInitiated) { () -> [URL] in
            let fm = FileManager.default
            let children = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            return children.filter { dir in
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
            }
        }.value
        var hits: [FolderHit] = []
        for dir in subdirs {
            if let res = await service.scanFolderExecutables(folderURL: dir, prefixPath: nil), let rec = res.recommended {
                hits.append(FolderHit(folderURL: dir, exe: rec))
                selectedIDs.insert(dir.path)
            }
        }
        folderHits = hits
        isScanning = false
    }

    private func scanExistingShortcuts() async {
        isScanning = true
        shortcuts = await service.scanShortcuts(prefixPath: selectedPrefixPath, crossoverBottle: nil)
        selectedIDs = Set(shortcuts.map(\.id))
        isScanning = false
    }

    private func commitBatchImport() async {
        if tab == .steamCommonFolder {
            for hit in folderHits where selectedIDs.contains(hit.folderURL.path) {
                guard let linked = await service.linkGreenFolder(prefixPath: selectedPrefixPath, crossoverBottle: nil, sourceURL: hit.folderURL),
                      let rec = linked.recommended else { continue }
                let id = UUID()
                let iconOut = store.iconDestinationPath(for: id)
                let okIcon = await service.extractIcon(exeHostPath: rec.path, outPngPath: iconOut)
                let detection = ChromiumCompatibility.detectElectronOrChromium(atDirectory: hit.folderURL)
                let resolvedBackend = service.recommendedDefaultBackend(isElectron: detection.detected)
                store.add(LibraryItem(
                    id: id,
                    title: hit.folderURL.lastPathComponent,
                    category: .game,
                    exePath: rec.windowsPath ?? rec.path,
                    workingDir: rec.windowsWorkdir ?? "",
                    iconPath: okIcon ? iconOut : "",
                    runnerMode: .customWine,
                    wineRoot: wineRoot,
                    winePrefix: selectedPrefixPath,
                    graphicsBackend: resolvedBackend,
                    chromiumCompatMode: detection.recommendedMode,
                    linkedSourceFolder: hit.folderURL.path
                ))
            }
        } else {
            for sc in shortcuts where selectedIDs.contains(sc.id) {
                let id = UUID()
                var iconPath = ""
                var detectedCompat: ChromiumCompatMode = .off
                if let hostExe = sc.targetHostPath, !hostExe.isEmpty {
                    let dst = store.iconDestinationPath(for: id)
                    if await service.extractIcon(exeHostPath: hostExe, outPngPath: dst) { iconPath = dst }
                    detectedCompat = ChromiumCompatibility.detectElectronOrChromium(
                        forExecutable: URL(fileURLWithPath: hostExe)
                    ).recommendedMode
                }
                store.add(LibraryItem(
                    id: id,
                    title: sc.title,
                    category: .app,
                    exePath: sc.targetWinPath,
                    workingDir: sc.workingDir,
                    arguments: sc.arguments,
                    iconPath: iconPath,
                    runnerMode: .customWine,
                    wineRoot: wineRoot,
                    winePrefix: selectedPrefixPath,
                    graphicsBackend: .wineNative,
                    chromiumCompatMode: detectedCompat
                ))
            }
        }
        dismiss()
    }
}
