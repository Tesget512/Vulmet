import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var isImporting: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(l10n.t("批量扫描导入 (Steam 库 / 容器快捷方式)", "Batch Scan & Import"), systemImage: "magnifyingglass.circle")
                    .font(.headline)
                Spacer()
                Button(l10n.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isImporting)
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
                .disabled(isImporting)

                HStack(spacing: 8) {
                    Picker(l10n.t("关联容器：", "Target Prefix:"), selection: $selectedPrefixPath) {
                        ForEach(service.prefixes) { p in Text(p.name).tag(p.path) }
                    }
                    Picker(l10n.t("引擎：", "Engine:"), selection: $wineRoot) {
                        ForEach(service.detectedWineEngines) { e in Text(e.pickerLabel(l10n)).tag(e.wineRoot) }
                    }
                }
                .disabled(isImporting)

                if tab == .steamCommonFolder {
                    HStack(spacing: 8) {
                        TextField("/path/to/steamapps/common", text: $rootFolder).textFieldStyle(.roundedBorder).font(.caption.monospaced())
                            .disabled(isImporting)
                        Button(l10n.t("选择…", "Browse…")) {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true
                            p.canChooseFiles = false
                            if p.runModal() == .OK, let u = p.url { rootFolder = u.path }
                        }
                        .controlSize(.small)
                        .disabled(isImporting)
                        Button(l10n.t("扫描子目录", "Scan")) { Task { await scanCommonFolders() } }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(rootFolder.isEmpty || isScanning || isImporting)
                    }
                } else {
                    Button(l10n.t("扫描容器快捷方式", "Scan Shortcuts")) { Task { await scanExistingShortcuts() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(selectedPrefixPath.isEmpty || isScanning || isImporting)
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
                    .disabled(isImporting)
                }
                .scrollContentBackground(.hidden)
            }
            .padding(16)

            Divider()
            HStack(spacing: 8) {
                Spacer()
                if isImporting {
                    ProgressView()
                        .controlSize(.small)
                }
                Button(
                    isImporting
                        ? l10n.t("正在导入…", "Importing…")
                        : l10n.t("批量导入选中项", "Import Selected")
                ) {
                    Task { await commitBatchImport() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedIDs.isEmpty || selectedPrefixPath.isEmpty || isScanning || isImporting)
            }
            .padding(14)
            .background(.bar)
        }
        .frame(width: 640, height: 520)
        .interactiveDismissDisabled(isImporting)
        .onAppear {
            let validPrefixPaths = Set(service.prefixes.map(\.path))
            if selectedPrefixPath.isEmpty || !validPrefixPaths.contains(selectedPrefixPath) {
                if !service.selectedPrefixPath.isEmpty && validPrefixPaths.contains(service.selectedPrefixPath) {
                    selectedPrefixPath = service.selectedPrefixPath
                } else {
                    selectedPrefixPath = service.prefixes.first?.path ?? ""
                }
            }
            let validEngineRoots = Set(service.detectedWineEngines.map(\.wineRoot))
            if wineRoot.isEmpty || (!validEngineRoots.isEmpty && !validEngineRoots.contains(wineRoot)) {
                if !service.preferredWineRoot.isEmpty && (validEngineRoots.isEmpty || validEngineRoots.contains(service.preferredWineRoot)) {
                    wineRoot = service.preferredWineRoot
                } else {
                    wineRoot = service.detectedWineEngines.first?.wineRoot ?? ""
                }
            }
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
        shortcuts = await service.scanShortcuts(prefixPath: selectedPrefixPath)
        selectedIDs = Set(shortcuts.map(\.id))
        isScanning = false
    }

    private func commitBatchImport() async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }

        let resolvedWineRoot = wineRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        if tab == .steamCommonFolder {
            for hit in folderHits where selectedIDs.contains(hit.folderURL.path) {
                guard let linked = await service.linkGreenFolder(prefixPath: selectedPrefixPath, sourceURL: hit.folderURL),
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
                    wineRoot: resolvedWineRoot,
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
                    wineRoot: resolvedWineRoot,
                    winePrefix: selectedPrefixPath,
                    graphicsBackend: .wineNative,
                    chromiumCompatMode: detectedCompat
                ))
            }
        }
        dismiss()
    }
}
