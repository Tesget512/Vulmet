import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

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

