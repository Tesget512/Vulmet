import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

struct WineContainerDetailView: View {
    @ObservedObject var service: BackendService
    let store: LibraryStore
    let prefix: PrefixSummary
    let onRequestClone: () -> Void
    let onRequestRename: () -> Void
    let onRequestDelete: () -> Void

    @EnvironmentObject private var l10n: L10n

    @State private var selectedWinver: PrefixWinverOption
    @State private var selectedDPI: Int
    @State private var retinaPendingPrefixPath: String?
    @State private var retinaPendingValue: Bool?
    @State private var isApplyingRetina = false
    @State private var selectedFontMode: FontPolicyMode
    @State private var selectedFontSmooth: FontSmoothMode
    @State private var selectedFontScriptID = "sc"
    @State private var selectedWinetricksCategory: WinetricksCategory = .cpp
    @State private var selectedRuntimeVerbs: Set<String> = []
    @State private var selectedVerbs = ""
    @State private var manualVerbsExpanded = false
    @State private var installedFontsExpanded = false
    @State private var advancedExpanded = false
    @State private var dllOverrides = ""
    @State private var newDriveLetter: String
    @State private var belowFoldStage = 0

    init(
        service: BackendService,
        store: LibraryStore,
        prefix: PrefixSummary,
        onRequestClone: @escaping () -> Void,
        onRequestRename: @escaping () -> Void,
        onRequestDelete: @escaping () -> Void
    ) {
        self.service = service
        self.store = store
        self.prefix = prefix
        self.onRequestClone = onRequestClone
        self.onRequestRename = onRequestRename
        self.onRequestDelete = onRequestDelete
        _selectedWinver = State(initialValue: prefix.resolvedWinver)
        _selectedDPI = State(initialValue: prefix.dpi)
        let resolvedFontMode: FontPolicyMode = prefix.resolvedFontMode == .windowsNative
            ? .reset
            : prefix.resolvedFontMode
        _selectedFontMode = State(initialValue: resolvedFontMode)
        _selectedFontSmooth = State(initialValue: prefix.resolvedFontSmooth)
        _newDriveLetter = State(initialValue: Self.availableDriveLetters(for: prefix).first ?? "D")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                WineOverviewCard(
                    service: service,
                    prefix: prefix,
                    onLaunchTool: { launchTool($0) },
                    onRequestClone: onRequestClone,
                    onRequestRename: onRequestRename
                )

                WineGraphicsDisplayCard(
                    service: service,
                    prefix: prefix,
                    selectedWinver: $selectedWinver,
                    selectedDPI: $selectedDPI,
                    retinaDisplayValue: retinaPendingValue ?? prefix.retinaMode,
                    isApplyingRetina: isApplyingRetina,
                    onToggleRetina: { enabled in
                        applyRetinaToggle(enabled)
                    }
                )

                if belowFoldStage >= 1 {
                    WineRuntimesCard(
                        service: service,
                        prefix: prefix,
                        selectedCategory: $selectedWinetricksCategory,
                        selectedRuntimeVerbs: $selectedRuntimeVerbs,
                        selectedVerbs: $selectedVerbs,
                        manualVerbsExpanded: $manualVerbsExpanded
                    )
                }

                if belowFoldStage >= 2 {
                    WineFontsCard(
                        service: service,
                        prefixFontsStore: service.prefixFontsStore,
                        prefix: prefix,
                        selectedDPI: selectedDPI,
                        selectedFontMode: $selectedFontMode,
                        selectedFontSmooth: $selectedFontSmooth,
                        selectedFontScriptID: $selectedFontScriptID,
                        installedFontsExpanded: $installedFontsExpanded,
                        onImportCustomFonts: { importCustomFontFiles() },
                        onImportWindowsFonts: { importWindowsFonts() }
                    )

                    WineLinkedAppsSection(
                        service: service,
                        store: store,
                        prefixPath: prefix.path
                    )

                    WineAdvancedConfigCard(
                        service: service,
                        store: store,
                        prefix: prefix,
                        isExpanded: $advancedExpanded,
                        dllOverrides: $dllOverrides,
                        newDriveLetter: $newDriveLetter,
                        availableDriveLetters: Self.availableDriveLetters(for: prefix),
                        onAddDriveMapping: { addDriveMapping() }
                    )

                    WineDangerZoneCard(
                        isBusy: service.isBusy,
                        isExternal: service.isExternalPrefix(prefix.path),
                        onRequestDelete: onRequestDelete
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .task {
            guard belowFoldStage < 2 else { return }
            await Task.yield()
            if belowFoldStage < 1 {
                belowFoldStage = 1
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            if !Task.isCancelled && belowFoldStage < 2 {
                belowFoldStage = 2
            }
        }
        .onChange(of: prefix) { oldPrefix, newPrefix in
            syncConfiguration(
                from: newPrefix,
                resetTransient: oldPrefix.path != newPrefix.path
            )
        }
    }

    private func syncConfiguration(from summary: PrefixSummary, resetTransient: Bool) {
        if selectedDPI != summary.dpi {
            selectedDPI = summary.dpi
        }
        let resolvedWinver = summary.resolvedWinver
        if selectedWinver != resolvedWinver {
            selectedWinver = resolvedWinver
        }
        let resolvedFontMode: FontPolicyMode = summary.resolvedFontMode == .windowsNative
            ? .reset
            : summary.resolvedFontMode
        if selectedFontMode != resolvedFontMode {
            selectedFontMode = resolvedFontMode
        }
        let resolvedSmooth = summary.resolvedFontSmooth
        if selectedFontSmooth != resolvedSmooth {
            selectedFontSmooth = resolvedSmooth
        }
        let available = Self.availableDriveLetters(for: summary)
        if !available.contains(newDriveLetter) {
            let nextLetter = available.first ?? "D"
            if newDriveLetter != nextLetter {
                newDriveLetter = nextLetter
            }
        }
        if resetTransient {
            retinaPendingPrefixPath = nil
            retinaPendingValue = nil
            isApplyingRetina = false
            selectedRuntimeVerbs = []
            selectedVerbs = ""
            dllOverrides = ""
        } else if let pending = retinaPendingValue, pending == summary.retinaMode {
            retinaPendingPrefixPath = nil
            retinaPendingValue = nil
        }
    }

    private func applyRetinaToggle(_ enabled: Bool) {
        let currentValue = retinaPendingValue ?? prefix.retinaMode
        guard enabled != currentValue, !isApplyingRetina else { return }
        let targetPath = prefix.path
        let targetWineRoot = prefix.wineRoot
        retinaPendingPrefixPath = targetPath
        retinaPendingValue = enabled
        isApplyingRetina = true
        Task {
            _ = await service.applyRetinaMode(
                prefixPath: targetPath,
                wineRoot: targetWineRoot,
                crossoverBottle: nil,
                enabled: enabled
            )
            if retinaPendingPrefixPath == targetPath {
                retinaPendingPrefixPath = nil
                retinaPendingValue = nil
                isApplyingRetina = false
            }
        }
    }

    private func launchTool(_ tool: String) {
        Task {
            await service.launchPrefixTool(
                prefixPath: prefix.path,
                wineRoot: prefix.wineRoot,
                crossoverBottle: nil,
                tool: tool
            )
        }
    }

    private static func availableDriveLetters(for summary: PrefixSummary) -> [String] {
        let used = Set(summary.drives.map { $0.letter.uppercased() })
        return (68...89)
            .compactMap { UnicodeScalar($0).map(String.init) }
            .filter { !used.contains($0) }
    }

    private func addDriveMapping() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = l10n.t("选择要映射进容器的目录", "Choose a folder to map into the container")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let targetPath = prefix.path
        let letter = newDriveLetter
        Task {
            _ = await service.managePrefixDrives(
                prefixPath: targetPath,
                setMapping: (letter, url)
            )
        }
    }

    private func importWindowsFonts() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = l10n.t("选择 Windows Fonts 文件夹", "Choose the Windows Fonts folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let targetPath = prefix.path
        let targetWineRoot = prefix.wineRoot
        let smooth = selectedFontSmooth.rawValue
        Task {
            _ = await service.importWindowsFontsDirectory(
                prefixPath: targetPath,
                wineRoot: targetWineRoot,
                crossoverBottle: nil,
                directoryURL: url,
                smooth: smooth
            )
        }
    }

    private func importCustomFontFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.font]
        panel.prompt = l10n.t("校验并导入", "Validate & Import")
        panel.message = l10n.t(
            "选择 .ttf / .otf / .ttc 字体文件（导入前自动校验字体文件头）",
            "Select .ttf / .otf / .ttc font files (binary header validated before import)"
        )
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let targetPath = prefix.path
        let urls = panel.urls
        Task {
            _ = await service.addCustomFonts(
                prefixPath: targetPath,
                crossoverBottle: nil,
                urls: urls
            )
        }
    }
}

// MARK: - Level 1: Overview & Quick Actions

private struct WineOverviewCard: View {
    @ObservedObject var service: BackendService
    let prefix: PrefixSummary
    let onLaunchTool: (String) -> Void
    let onRequestClone: () -> Void
    let onRequestRename: () -> Void
    @EnvironmentObject private var l10n: L10n
    @State private var isDropTargeted = false
    @State private var showRunningProcesses = false

    private var engineLabel: String? {
        guard let enginePath = prefix.wineRoot, !enginePath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: enginePath)
        if url.lastPathComponent == "engine" {
            return url.deletingLastPathComponent().lastPathComponent
        }
        return url.lastPathComponent
    }

    var body: some View {
        ContainerSectionCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(
                        Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(prefix.name)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                        if service.isExternalPrefix(prefix.path) {
                            BadgeChip(text: l10n.t("外置挂载", "External"), tint: .blue)
                        }
                        if let engineLabel {
                            BadgeChip(text: engineLabel, tint: .secondary)
                        }
                    }
                    Text(prefix.path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                StatusPill(
                    label: prefix.initialized
                        ? l10n.t("就绪", "Ready")
                        : l10n.t("未初始化", "Not Initialized"),
                    ok: prefix.initialized
                )
            }

            if let performance = service.lastClonePerformance,
               URL(fileURLWithPath: performance.dest).lastPathComponent == prefix.name {
                HStack(spacing: 8) {
                    Image(systemName: performance.cowUsed ? "bolt.fill" : "doc.on.doc.fill")
                        .foregroundStyle(performance.cowUsed ? .green : .orange)
                    Text(
                        performance.elapsedMs.map {
                            l10n.t(
                                "APFS CoW 克隆耗时 \($0) ms",
                                "APFS CoW clone took \($0) ms"
                            )
                        } ?? l10n.t("容器克隆完成", "Container clone completed")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Divider()

            ContainerFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                Button {
                    service.presentRunCommand(preselectedPrefixPath: prefix.path)
                } label: {
                    Label(l10n.t("运行命令…", "Run Command…"), systemImage: "play.rectangle")
                }
                .accessibilityLabel(l10n.t("运行命令…", "Run Command…"))

                Button {
                    service.revealInFinder(path: prefix.path + "/drive_c")
                } label: {
                    Label(l10n.t("打开 C 盘", "Open C: Drive"), systemImage: "folder")
                }

                Button {
                    onLaunchTool("terminal")
                } label: {
                    Label(l10n.t("在终端中打开", "Open in Terminal"), systemImage: "terminal")
                }

                Menu {
                    Button("winecfg") { onLaunchTool("winecfg") }
                    Button("regedit") { onLaunchTool("regedit") }
                    Button("taskmgr") { onLaunchTool("taskmgr") }
                    Button("uninstaller") { onLaunchTool("uninstaller") }
                } label: {
                    Label(l10n.t("Windows 工具", "Windows Tools"), systemImage: "wrench.and.screwdriver")
                }
                .fixedSize()

                Button {
                    onRequestClone()
                } label: {
                    Label(l10n.t("克隆", "Clone"), systemImage: "doc.on.doc")
                }

                Button {
                    onRequestRename()
                } label: {
                    Label(l10n.t("重命名", "Rename"), systemImage: "pencil")
                }
                .disabled(service.isBusy)

                Button {
                    promptExportArchive()
                } label: {
                    Label(l10n.t("导出备份", "Export Backup"), systemImage: "archivebox")
                }
                .disabled(service.isBusy)
                .help(l10n.t("打包为 .tar.gz 归档（自动跳过外部软链与大缓存）", "Export container to a .tar.gz backup"))

                Button {
                    showRunningProcesses = true
                } label: {
                    Label(l10n.t("运行中进程", "Running Processes"), systemImage: "list.bullet.rectangle")
                }
                .accessibilityLabel(l10n.t("运行中进程", "Running Processes"))

                Button(role: .destructive) {
                    onLaunchTool("kill")
                } label: {
                    Label(l10n.t("Kill Wineserver", "Kill Wineserver"), systemImage: "xmark.octagon")
                }
                .accessibilityLabel("Kill Wineserver")
            }
            .controlSize(.small)
        }
        .sheet(isPresented: $showRunningProcesses) {
            ContainerProcessesSheet(
                service: service,
                prefix: prefix,
                onKillWineserver: { onLaunchTool("kill") }
            )
            .environmentObject(l10n)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.08))
                    )
                    .overlay {
                        Label(
                            l10n.t("松开以在「\(prefix.name)」中运行或安装", "Drop to Run or Install in \(prefix.name)"),
                            systemImage: "arrow.down.doc.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                    }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        let url: URL?
                        if let u = item as? URL {
                            url = u
                        } else if let data = item as? Data {
                            url = URL(dataRepresentation: data, relativeTo: nil)
                        } else if let nsurl = item as? NSURL {
                            url = nsurl as URL
                        } else {
                            url = nil
                        }
                        guard let url, WindowsExecutableKind.classify(path: url.path) != nil else { return }
                        DispatchQueue.main.async {
                            service.routeIncomingURL(url, preselectedPrefixPath: prefix.path)
                        }
                    }
                    return true
                }
            }
            return false
        }
    }

    private func promptExportArchive() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gzip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(prefix.name)-backup.tar.gz"
        panel.message = l10n.t(
            "选择容器 .tar.gz 备份保存位置（自动跳过 dosdevices 软链与大缓存）",
            "Choose destination for the container .tar.gz backup"
        )
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let srcPath = prefix.path
        Task {
            if let exported = await service.exportPrefixArchive(prefixPath: srcPath, destinationURL: dest) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: exported.archivePath)])
            }
        }
    }
}

// MARK: - Level 1: Graphics Layer & Display

private struct WineGraphicsDisplayCard: View {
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
                                wineRoot: prefix.wineRoot,
                                crossoverBottle: nil,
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
                                wineRoot: prefix.wineRoot,
                                crossoverBottle: nil,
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
                l10n.t("Retina 高清模式", "Retina HiDPI Mode"),
                subtitle: l10n.t(
                    "仅主动切换时写入 RetinaMode=Y 并同步 LogPixels",
                    "Writes RetinaMode=Y & syncs LogPixels only when toggled"
                )
            ) {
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
                .accessibilityLabel(l10n.t("Retina 高清模式", "Retina HiDPI Mode"))
            }
        }
    }
}

// MARK: - Level 1: Runtimes & Components

private struct WineRuntimesCard: View {
    @ObservedObject var service: BackendService
    let prefix: PrefixSummary
    @Binding var selectedCategory: WinetricksCategory
    @Binding var selectedRuntimeVerbs: Set<String>
    @Binding var selectedVerbs: String
    @Binding var manualVerbsExpanded: Bool
    @EnvironmentObject private var l10n: L10n

    private var isInstallingRuntimes: Bool {
        service.winetricksStepTotal > 0
            || service.activeOperation?.kind == .runtimeInstall
            || service.activeOperation?.kind == .runtimeRepair
    }

    private var orderedSelectedVerbs: [String] {
        let catalogOrder = WinetricksCatalog.items.map(\.verb)
        var ordered = catalogOrder.filter { selectedRuntimeVerbs.contains($0) }
        let catalogSet = Set(catalogOrder)
        let extras = selectedRuntimeVerbs.filter { !catalogSet.contains($0) }.sorted()
        ordered.append(contentsOf: extras)
        return ordered
    }

    private func selectedCount(in category: WinetricksCategory) -> Int {
        WinetricksCatalog.items(in: category)
            .filter { selectedRuntimeVerbs.contains($0.verb) }
            .count
    }

    var body: some View {
        let installedSet = WinetricksCatalog.installedSet(from: prefix.winetricksApplied)

        ContainerSectionCard(
            title: l10n.t("运行库与组件", "Runtimes & Components"),
            systemImage: "cube.box"
        ) {
            Button {
                Task {
                    _ = await service.runWinetricks(
                        prefixPath: prefix.path,
                        wineRoot: prefix.wineRoot,
                        preset: "app",
                        verbs: []
                    )
                }
            } label: {
                Label(
                    l10n.t("一键修复运行库", "Repair Runtimes"),
                    systemImage: "wrench.adjustable"
                )
            }
            .controlSize(.small)
            .disabled(service.isBusy)
        } content: {
            if isInstallingRuntimes || !selectedRuntimeVerbs.isEmpty {
                batchActionStatusBar
                Divider()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.t("场景一键预设", "One-Click Scene Presets"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ContainerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(WinetricksCatalog.presets) { preset in
                        Button {
                            Task {
                                _ = await service.runWinetricks(
                                    prefixPath: prefix.path,
                                    wineRoot: prefix.wineRoot,
                                    preset: preset.id,
                                    verbs: []
                                )
                            }
                        } label: {
                            Text(l10n.t(preset.zhTitle, preset.enTitle))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(service.isBusy)
                        .help(l10n.t(preset.zhSummary, preset.enSummary))
                    }
                }
            }

            Divider()

            Picker("", selection: $selectedCategory) {
                ForEach(WinetricksCategory.allCases) { category in
                    let count = selectedCount(in: category)
                    let baseTitle = l10n.t(category.zhTitle, category.enTitle)
                    Label(
                        count > 0 ? "\(baseTitle) (\(count))" : baseTitle,
                        systemImage: category.symbolName
                    )
                    .tag(category)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(WinetricksCatalog.items(in: selectedCategory)) { item in
                    WinetricksComponentTile(
                        item: item,
                        installed: installedSet.contains(item.verb.lowercased()),
                        checked: selectedRuntimeVerbs.contains(item.verb),
                        isNative: NativeRuntimeInstaller.supportsNativeInstall(verb: item.verb),
                        isDisabled: service.isBusy,
                        onToggle: {
                            if selectedRuntimeVerbs.contains(item.verb) {
                                selectedRuntimeVerbs.remove(item.verb)
                            } else {
                                selectedRuntimeVerbs.insert(item.verb)
                            }
                        }
                    )
                }
            }

            Divider()

            ContainerDisclosureSection(
                title: l10n.t("手动输入 Winetricks verbs", "Manual Winetricks Verbs"),
                isExpanded: $manualVerbsExpanded
            ) {
                HStack(spacing: 8) {
                    TextField(
                        l10n.t("逗号分隔的 verbs，例如 d3dcompiler_47, faudio", "Comma-separated verbs, e.g. d3dcompiler_47, faudio"),
                        text: $selectedVerbs
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    Button(l10n.t("安装", "Install")) {
                        let verbs = selectedVerbs
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        Task {
                            _ = await service.runWinetricks(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                preset: nil,
                                verbs: verbs
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(
                        service.isBusy
                            || selectedVerbs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var batchActionStatusBar: some View {
        if isInstallingRuntimes {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    if service.winetricksStepTotal > 0 {
                        let verb = service.winetricksCurrentVerb.isEmpty
                            ? l10n.t("运行库", "runtime")
                            : service.winetricksCurrentVerb
                        Text(l10n.t(
                            "正在安装 \(verb)（\(service.winetricksStepIndex)/\(service.winetricksStepTotal)）",
                            "Installing \(verb) (\(service.winetricksStepIndex)/\(service.winetricksStepTotal))"
                        ))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    } else if let op = service.activeOperation {
                        Text(op.phase.isEmpty ? op.title : op.phase)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    } else {
                        Text(l10n.t("正在安装运行库…", "Installing runtimes…"))
                            .font(.caption.weight(.medium))
                    }
                    Spacer(minLength: 0)
                    if let op = service.activeOperation, !op.detail.isEmpty {
                        Text(op.detail)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let op = service.activeOperation {
                    ProgressView(value: op.progress)
                        .progressViewStyle(.linear)
                } else if service.winetricksStepTotal > 0 {
                    ProgressView(
                        value: Double(service.winetricksStepIndex),
                        total: Double(service.winetricksStepTotal)
                    )
                    .progressViewStyle(.linear)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            )
        } else if !selectedRuntimeVerbs.isEmpty {
            let ordered = orderedSelectedVerbs
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "checklist")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(ordered.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Button(l10n.t("清空选择", "Clear Selection")) {
                    selectedRuntimeVerbs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(service.isBusy)

                Button(l10n.t("安装已选 (\(ordered.count))", "Install Selected (\(ordered.count))")) {
                    Task {
                        let ok = await service.runWinetricks(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot,
                            preset: nil,
                            verbs: ordered
                        )
                        if ok {
                            selectedRuntimeVerbs.removeAll()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isBusy)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            )
        }
    }
}

// MARK: - Level 1: Multilingual Fonts

private struct WinetricksComponentTile: View {
    let item: WinetricksVerbItem
    let installed: Bool
    let checked: Bool
    let isNative: Bool
    let isDisabled: Bool
    let onToggle: () -> Void
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.caption)
                        .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                    Text(item.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isNative {
                        BadgeChip(text: l10n.t("原生直装", "Native"), tint: .accentColor)
                    }
                    Spacer(minLength: 0)
                    if installed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                            .help(l10n.t("已安装", "Installed"))
                    }
                }
                HStack(spacing: 6) {
                    Text(l10n.t(item.zhSummary, item.enSummary))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(item.verb)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tileFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(tileStroke, lineWidth: checked ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private var tileFill: Color {
        if checked { return Color.accentColor.opacity(0.09) }
        if installed { return Color.green.opacity(0.05) }
        return Color.primary.opacity(0.03)
    }

    private var tileStroke: Color {
        if checked { return Color.accentColor }
        if installed { return Color.green.opacity(0.35) }
        return Color.primary.opacity(0.10)
    }
}

private struct WineLinkedAppsSection: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let prefixPath: String

    private var linkedItems: [LibraryItem] {
        store.items.filter {
            $0.runnerMode == .customWine && $0.winePrefix == prefixPath
        }
    }

    var body: some View {
        ContainerLinkedAppsCard(
            service: service,
            store: store,
            items: linkedItems
        )
    }
}

private struct WineFontsCard: View {
    @ObservedObject var service: BackendService
    @ObservedObject var prefixFontsStore: PrefixFontsStore
    let prefix: PrefixSummary
    let selectedDPI: Int
    @Binding var selectedFontMode: FontPolicyMode
    @Binding var selectedFontSmooth: FontSmoothMode
    @Binding var selectedFontScriptID: String
    @Binding var installedFontsExpanded: Bool
    let onImportCustomFonts: () -> Void
    let onImportWindowsFonts: () -> Void
    @EnvironmentObject private var l10n: L10n
    @State private var hasPanCJKFont: Bool? = nil

    private var fontPresenceCheckKey: String {
        "\(prefix.path)|\(prefix.cjkFontsFiles.joined(separator: ","))|\(prefix.customFonts.joined(separator: ","))|\(prefixFontsStore.items.count)"
    }

    var body: some View {
        let custom = Set(prefix.customFonts)
        let builtin = prefix.cjkFontsFiles.filter { !custom.contains($0) }
        let inventory = ContainerFontInventory(
            mode: prefix.fontMode,
            smooth: prefix.fontSmooth,
            builtinFiles: builtin,
            customFiles: prefix.customFonts
        )
        let presentation = fontStatusPresentation(for: inventory)
        let activeScript = FontCatalog.scriptPacks.first(where: { $0.id == selectedFontScriptID })
            ?? FontCatalog.scriptPacks.first
        let allInstalledFonts = inventory.sortedAllInstalledFonts

        ContainerSectionCard(
            title: l10n.t("多语种字库（简中 / 繁中 / 日文 / 韩文）", "Multi-Language Fonts (SC / TC / JP / KR)"),
            systemImage: "textformat"
        ) {
            if hasPanCJKFont == false {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "未检测到有效的中/日文泛 CJK 字体，Windows 界面或游戏可能出现 □□ 方块乱码。",
                        "No valid Pan-CJK font detected in this container; Windows UI or games may show □□ tofu boxes."
                    ))
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(l10n.t("一键修复 CJK 字体（解决 □□ 方块）", "Repair CJK Fonts (Fix □□ Tofu)")) {
                        Task {
                            _ = await service.applyCJKFonts(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                crossoverBottle: nil,
                                mode: "noto",
                                smooth: nil,
                                dpi: nil
                            )
                            let path = prefix.path
                            hasPanCJKFont = await Task.detached(priority: .utility) {
                                WineFontManager.hasPanCJKFontInstalled(prefixPath: path)
                            }.value
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                )
            }

            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(presentation.dotColor)
                    .frame(width: 8, height: 8)
                    .padding(.top, 5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(presentation.statusText)
                            .font(.subheadline.weight(.medium))
                        BadgeChip(text: presentation.badgeText, tint: presentation.badgeTint)
                    }
                    Text(l10n.t(
                        "平滑：\(inventory.smooth.uppercased()) · 内置 \(inventory.builtinCount) · 自定义 \(inventory.customCount) · 33 项核心系统字体自动注册",
                        "Smoothing: \(inventory.smooth.uppercased()) · Built-in \(inventory.builtinCount) · Custom \(inventory.customCount) · 33 core system fonts registered"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(presentation.hint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            Picker(l10n.t("语言预览", "Script Preview"), selection: $selectedFontScriptID) {
                ForEach(FontCatalog.scriptPacks) { pack in
                    Text(l10n.t(pack.zhTitle, pack.enTitle)).tag(pack.id)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let activeScript {
                VStack(alignment: .leading, spacing: 3) {
                    Text(activeScript.sampleText)
                        .font(.callout)
                    Text(
                        l10n.t("映射 Windows 字体：", "Mapped Windows families: ")
                            + activeScript.windowsFamilies.joined(separator: ", ")
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(l10n.t("容器字库预设（4 档）", "Container Font Presets (4 Modes)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 180), spacing: 8),
                        GridItem(.flexible(minimum: 180), spacing: 8),
                    ],
                    spacing: 8
                ) {
                    FontPresetTileView(
                        isSelected: selectedFontMode == .noto,
                        title: l10n.t(FontPolicyMode.noto.presetTitleZh, FontPolicyMode.noto.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.noto.presetBadgeZh, FontPolicyMode.noto.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.noto.presetSubtitleZh, FontPolicyMode.noto.presetSubtitleEn),
                        onSelect: { selectedFontMode = .noto }
                    )
                    FontPresetTileView(
                        isSelected: selectedFontMode == .lxgw,
                        title: l10n.t(FontPolicyMode.lxgw.presetTitleZh, FontPolicyMode.lxgw.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.lxgw.presetBadgeZh, FontPolicyMode.lxgw.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.lxgw.presetSubtitleZh, FontPolicyMode.lxgw.presetSubtitleEn),
                        onSelect: { selectedFontMode = .lxgw }
                    )
                    FontPresetTileView(
                        isSelected: selectedFontMode == .galgameCN,
                        title: l10n.t(FontPolicyMode.galgameCN.presetTitleZh, FontPolicyMode.galgameCN.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.galgameCN.presetBadgeZh, FontPolicyMode.galgameCN.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.galgameCN.presetSubtitleZh, FontPolicyMode.galgameCN.presetSubtitleEn),
                        onSelect: { selectedFontMode = .galgameCN }
                    )
                    FontPresetTileView(
                        isSelected: selectedFontMode == .reset || selectedFontMode == .windowsNative,
                        title: l10n.t(FontPolicyMode.reset.presetTitleZh, FontPolicyMode.reset.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.reset.presetBadgeZh, FontPolicyMode.reset.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.reset.presetSubtitleZh, FontPolicyMode.reset.presetSubtitleEn),
                        onSelect: { selectedFontMode = .reset }
                    )
                }
            }

            ContainerLabeledRow(l10n.t("字体平滑", "Font Smoothing")) {
                Picker("", selection: $selectedFontSmooth) {
                    ForEach(FontSmoothMode.allCases) { mode in
                        Text(l10n.t(mode.labelZh, mode.labelEn)).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 240)
            }

            ContainerFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                Button(
                    applyPresetButtonTitle
                ) {
                    Task {
                        _ = await service.applyCJKFonts(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot,
                            crossoverBottle: nil,
                            mode: selectedFontMode.rawValue,
                            smooth: selectedFontSmooth.rawValue,
                            dpi: selectedDPI
                        )
                        let path = prefix.path
                        hasPanCJKFont = await Task.detached(priority: .utility) {
                            WineFontManager.hasPanCJKFontInstalled(prefixPath: path)
                        }.value
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(service.isBusy)

                Button(l10n.t("导入字体文件…", "Add Font File…")) {
                    onImportCustomFonts()
                }
                .disabled(service.isBusy)

                Button(l10n.t("导入 Windows 字体…", "Import Windows Fonts…")) {
                    onImportWindowsFonts()
                }
                .disabled(service.isBusy)

                Button(l10n.t("恢复默认", "Reset")) {
                    Task {
                        _ = await service.applyCJKFonts(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot,
                            crossoverBottle: nil,
                            mode: "reset",
                            smooth: selectedFontSmooth.rawValue
                        )
                    }
                }
                .disabled(service.isBusy)

                Button(l10n.t("清理冲突字库", "Clean Conflicts")) {
                    Task {
                        _ = await service.cleanConflictingFonts(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot
                        )
                    }
                }
                .disabled(service.isBusy)
            }
            .controlSize(.small)

            if !allInstalledFonts.isEmpty {
                Divider()
                ContainerDisclosureSection(
                    title: l10n.t(
                        "查看已安装字体（\(allInstalledFonts.count)）",
                        "Installed fonts (\(allInstalledFonts.count))"
                    ),
                    isExpanded: $installedFontsExpanded
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(allInstalledFonts, id: \.self) { file in
                            Text(file)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .task(id: fontPresenceCheckKey) {
            let path = prefix.path
            hasPanCJKFont = await Task.detached(priority: .utility) {
                WineFontManager.hasPanCJKFontInstalled(prefixPath: path)
            }.value
        }
    }

    private var applyPresetButtonTitle: String {
        l10n.t(selectedFontMode.applyButtonTitleZh, selectedFontMode.applyButtonTitleEn)
    }

    private func fontStatusPresentation(
        for inventory: ContainerFontInventory
    ) -> (statusText: String, badgeText: String, badgeTint: Color, dotColor: Color, hint: String) {
        if inventory.usesGalgameCNOverride {
            return (
                l10n.t("已启用 Galgame-CN 统一黑体", "Galgame-CN Unified Sans Enabled"),
                l10n.t(FontPolicyMode.galgameCN.shortZh, FontPolicyMode.galgameCN.shortEn),
                .accentColor,
                .green,
                l10n.t(
                    FontPolicyMode.galgameCN.presetSubtitleZh,
                    FontPolicyMode.galgameCN.presetSubtitleEn
                )
            )
        }
        if inventory.usesStandardMultiStyleCJK {
            let roles = inventory.installedRoles
            var roleTags: [String] = []
            if roles.contains(.sans) { roleTags.append(l10n.t("黑体", "Sans")) }
            if roles.contains(.serif) { roleTags.append(l10n.t("宋体", "Serif")) }
            if roles.contains(.mono) { roleTags.append(l10n.t("等宽/韩文", "Mono/KR")) }
            let roleSummary = roleTags.isEmpty
                ? l10n.t("多风格分类映射", "Categorized CJK")
                : roleTags.joined(separator: " · ")
            return (
                l10n.t("已启用全能标准 CJK 字库（\(roleSummary)）", "All-Round Standard CJK Enabled (\(roleSummary))"),
                l10n.t("全能标准 CJK", "Standard CJK"),
                .green,
                .green,
                l10n.t(
                    FontPolicyMode.noto.presetSubtitleZh,
                    FontPolicyMode.noto.presetSubtitleEn
                )
            )
        }
        if inventory.usesLXGWSingleCJK {
            return (
                l10n.t("已启用霞鹜新晰黑（轻量单字库）", "LXGW Neo XiHei Plus (Lightweight Single Font) Enabled"),
                l10n.t("霞鹜新晰黑", "LXGW Single"),
                .green,
                .green,
                l10n.t(
                    FontPolicyMode.lxgw.presetSubtitleZh,
                    FontPolicyMode.lxgw.presetSubtitleEn
                )
            )
        }
        if inventory.usesWindowsNativeFonts {
            return (
                l10n.t("Windows 原生字体模式", "Windows Native Font Mode"),
                l10n.t("原生字体", "Native"),
                .secondary,
                .secondary,
                l10n.t(
                    FontPolicyMode.reset.presetSubtitleZh,
                    FontPolicyMode.reset.presetSubtitleEn
                )
            )
        }
        return (
            l10n.t("字体状态待确认", "Font status needs review"),
            prefix.fontMode,
            .orange,
            .orange,
            l10n.t(
                "建议应用开源字库或汉化视觉小说强覆写（Galgame-CN）以补全字库注册与映射。",
                "Apply Open-Source CJK or Galgame-CN Forced Override to complete font registration and mappings."
            )
        )
    }
}

private struct FontPresetTileView: View {
    let isSelected: Bool
    let title: String
    let badge: String
    let subtitle: String
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .font(.subheadline)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                BadgeChip(text: badge, tint: isSelected ? .accentColor : .secondary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(9)
            .background(
                isSelected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Collapsed Advanced Container Settings (Low-Frequency Expert Items Only)

private struct WineAdvancedConfigCard: View {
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

    var body: some View {
        ContainerSectionCard {
            ContainerDisclosureSection(
                title: l10n.t("高级容器配置", "Advanced Container Settings"),
                subtitle: l10n.t(
                    "盘符映射 (dosdevices)、DLL 手动覆写与 Steam /etc/hosts 302 诊断",
                    "Drive mappings (dosdevices), manual DLL overrides, and Steam /etc/hosts 302 diagnostics"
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
                                        Text(drive.resolved.isEmpty ? drive.target : drive.resolved)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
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
                                        wineRoot: prefix.wineRoot,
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
            let exists = await Task.detached(priority: .utility) {
                FileManager.default.fileExists(atPath: steamPath)
            }.value
            if hasSteamExecutable != exists {
                hasSteamExecutable = exists
            }
        }
    }
}

// MARK: - Level 1: Standalone Danger Zone

private struct WineDangerZoneCard: View {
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
                    "此容器位于外置路径，解除挂载仅从 Port86 移除托管记录，绝不会删除原盘目录。",
                    "This container lives at an external path. Unmounting removes it from Port86 without deleting your files."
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
