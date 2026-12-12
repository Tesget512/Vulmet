import AppKit
import VulmetKit
import SwiftUI

struct SteamScanSheetTarget: Identifiable, Equatable {
    let id = UUID()
    let prefixPath: String?
    let itemExePath: String?
    let itemWorkingDir: String?

    init(prefixPath: String? = nil, itemExePath: String? = nil, itemWorkingDir: String? = nil) {
        self.prefixPath = prefixPath
        self.itemExePath = itemExePath
        self.itemWorkingDir = itemWorkingDir
    }
}

struct ScanSteamGamesSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let initialPrefixPath: String?
    let initialItemExePath: String?
    let initialItemWorkingDir: String?

    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var discoveredContainers: [DiscoveredSteamContainer] = []
    @State private var selectedPrefixPath: String = ""
    @State private var resolvedSteamRoot: URL? = nil
    @State private var extraLibraryURLs: [URL] = []
    @State private var scanResponse: SteamScanResponse? = nil
    @State private var selectedAppIDs: Set<String> = []
    @State private var isLoadingContainers: Bool = true
    @State private var isScanning: Bool = false
    @State private var isImporting: Bool = false
    @State private var scanTask: Task<Void, Never>? = nil
    @State private var scanGeneration: UInt64 = 0
    @State private var hasCompletedInitialLoad: Bool = false

    init(
        service: BackendService,
        store: LibraryStore,
        initialPrefixPath: String? = nil,
        initialItemExePath: String? = nil,
        initialItemWorkingDir: String? = nil
    ) {
        self.service = service
        self.store = store
        self.initialPrefixPath = initialPrefixPath
        self.initialItemExePath = initialItemExePath
        self.initialItemWorkingDir = initialItemWorkingDir
    }

    private var normalizedSelectedPrefix: String {
        ContainerProcessMonitor.normalizePrefixPath(selectedPrefixPath)
    }

    private var importedAppIDs: Set<String> {
        guard !normalizedSelectedPrefix.isEmpty else { return [] }
        return service.importedSteamAppIDs(in: store, prefixPath: normalizedSelectedPrefix)
    }

    private var installedGames: [SteamGame] {
        (scanResponse?.apps ?? []).filter(\.installed)
    }

    private var importableGames: [SteamGame] {
        let imported = importedAppIDs
        return installedGames.filter { !imported.contains($0.appid) }
    }

    private var selectedImportCount: Int {
        let imported = importedAppIDs
        return installedGames.filter { !imported.contains($0.appid) && selectedAppIDs.contains($0.appid) }.count
    }

    private var excludedToolCount: Int {
        (scanResponse?.skipped ?? []).filter { $0.reason == "non-game-tool" }.count
    }

    private var scannedLibraryCount: Int {
        scanResponse?.libraries.count ?? 0
    }

    private var selectedContainerName: String {
        if let match = discoveredContainers.first(where: { $0.id == normalizedSelectedPrefix }) {
            return match.prefixName
        }
        let fallback = URL(fileURLWithPath: selectedPrefixPath).lastPathComponent
        return fallback.isEmpty ? l10n.t("未选择容器", "No Container") : fallback
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            VStack(alignment: .leading, spacing: 12) {
                containerControlBar

                if !extraLibraryURLs.isEmpty {
                    extraLibrariesBar
                }

                if isLoadingContainers || isScanning {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(l10n.t("正在扫描 Steam 库目录与 appmanifest…", "Scanning Steam library folders and appmanifests…"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if resolvedSteamRoot == nil {
                    ContentUnavailableView(
                        l10n.t("未在容器中检测到 Steam", "Steam Not Found in Container"),
                        systemImage: "gamecontroller",
                        description: Text(l10n.t(
                            "请确认目标容器已安装 Steam，或点击上方「添加额外库目录…」手动选择包含 steamapps 的文件夹。",
                            "Ensure Steam is installed in the selected container, or add an extra library folder containing steamapps."
                        ))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if installedGames.isEmpty {
                    ContentUnavailableView(
                        l10n.t("未发现已安装的 Steam 游戏", "No Installed Steam Games Found"),
                        systemImage: "magnifyingglass",
                        description: Text(l10n.t(
                            "已扫描 \(scannedLibraryCount) 个 Steam 库目录，未检测到已完成安装的游戏（运行库/工具项已自动过滤）。",
                            "Scanned \(scannedLibraryCount) Steam library folder(s); no installed games found (tools/redistributables excluded)."
                        ))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    summaryAndSelectionBar
                    gamesList
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()
            footerBar
        }
        .frame(width: 640, height: 520)
        .accessibilityIdentifier("scan-steam-games-sheet")
        .task {
            await initializeAndScan()
        }
        .onDisappear {
            scanGeneration &+= 1
            scanTask?.cancel()
            scanTask = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.t("扫描 Steam 游戏", "Scan Steam Games"))
                    .font(.headline)
                Text(l10n.t(
                    "从容器内 libraryfolders.vdf 与挂载库目录识别已安装游戏并绑定至对应容器",
                    "Discover installed games from libraryfolders.vdf and mounted drives for the target container"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(l10n.t("关闭", "Close")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(isImporting)
        }
        .padding(14)
        .background(.bar)
    }

    private var containerControlBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(l10n.t("目标容器", "Container"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                if discoveredContainers.count > 1 {
                    Picker(
                        l10n.t("目标容器", "Container"),
                        selection: $selectedPrefixPath
                    ) {
                        ForEach(discoveredContainers) { container in
                            Text(container.prefixName).tag(container.prefixPath)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .disabled(isScanning || isImporting)
                    .onChange(of: selectedPrefixPath) { oldValue, newValue in
                        guard hasCompletedInitialLoad, !oldValue.isEmpty, oldValue != newValue, !newValue.isEmpty else { return }
                        startScan(prefixPath: newValue)
                    }
                } else {
                    Label(selectedContainerName, systemImage: "shippingbox")
                        .font(.callout.weight(.medium))
                }

                Spacer(minLength: 8)

                Button {
                    promptAddExtraLibrary()
                } label: {
                    Label(l10n.t("添加额外库目录…", "Add Library Folder…"), systemImage: "folder.badge.plus")
                }
                .controlSize(.small)
                .disabled(isScanning || isImporting || selectedPrefixPath.isEmpty)

                Button {
                    startScan(prefixPath: selectedPrefixPath)
                } label: {
                    Label(l10n.t("重新扫描", "Rescan"), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isScanning || isImporting || selectedPrefixPath.isEmpty)
            }

            if let steamRoot = resolvedSteamRoot {
                Text(steamRoot.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }

    private var extraLibrariesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(extraLibraryURLs, id: \.path) { url in
                    HStack(spacing: 4) {
                        Image(systemName: "externaldrive")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(url.lastPathComponent)
                            .font(.caption2)
                            .help(url.path)
                        Button {
                            extraLibraryURLs.removeAll { $0.path == url.path }
                            startScan(prefixPath: selectedPrefixPath)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isImporting)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
        }
    }

    private var summaryAndSelectionBar: some View {
        let importable = importableGames
        let allNewSelected = !importable.isEmpty && importable.allSatisfy { selectedAppIDs.contains($0.appid) }
        return HStack(spacing: 8) {
            Text(summaryText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if !importable.isEmpty {
                Button(allNewSelected ? l10n.t("取消全选", "Deselect All") : l10n.t("全选新增", "Select All New")) {
                    if allNewSelected {
                        selectedAppIDs.removeAll()
                    } else {
                        selectedAppIDs = Set(importable.map(\.appid))
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(isImporting)
            }
        }
    }

    private var summaryText: String {
        let total = installedGames.count
        let importedCount = total - importableGames.count
        if l10n.language == .zhHans {
            var parts = ["识别 \(total) 个游戏", "\(scannedLibraryCount) 个库目录"]
            if importedCount > 0 { parts.append("已导入 \(importedCount) 个") }
            if excludedToolCount > 0 { parts.append("已排除 \(excludedToolCount) 个工具项") }
            return parts.joined(separator: " · ")
        } else {
            var parts = ["\(total) game(s)", "\(scannedLibraryCount) library folder(s)"]
            if importedCount > 0 { parts.append("\(importedCount) imported") }
            if excludedToolCount > 0 { parts.append("\(excludedToolCount) tool(s) excluded") }
            return parts.joined(separator: " · ")
        }
    }

    private var gamesList: some View {
        let imported = importedAppIDs
        return ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(installedGames, id: \.appid) { game in
                    let alreadyImported = imported.contains(game.appid)
                    let isChecked = alreadyImported || selectedAppIDs.contains(game.appid)
                    HStack(alignment: .center, spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { isChecked },
                            set: { checked in
                                guard !alreadyImported else { return }
                                if checked {
                                    selectedAppIDs.insert(game.appid)
                                } else {
                                    selectedAppIDs.remove(game.appid)
                                }
                            }
                        )) {
                            EmptyView()
                        }
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .disabled(alreadyImported || isImporting)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(game.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text("AppID \(game.appid)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                if let size = game.sizeOnDisk, size > 0 {
                                    Text("· \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(game.libraryPath)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)

                        if alreadyImported {
                            BadgeChip(text: l10n.t("已在主页", "Imported"), tint: .secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if isImporting {
                ProgressView()
                    .controlSize(.small)
                Text(l10n.t("正在导入并补全游戏封面…", "Importing games and fetching artwork…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(l10n.t(
                    "导入的游戏将自动绑定到容器「\(selectedContainerName)」",
                    "Imported games will bind to container '\(selectedContainerName)'"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(l10n.t("取消", "Cancel")) {
                dismiss()
            }
            .disabled(isImporting)

            Button {
                Task { await commitImport() }
            } label: {
                Text(
                    selectedImportCount > 0
                        ? l10n.t("导入到主页 (\(selectedImportCount))", "Import to Home (\(selectedImportCount))")
                        : l10n.t("导入到主页", "Import to Home")
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedImportCount == 0 || resolvedSteamRoot == nil || isScanning || isImporting)
        }
        .padding(14)
        .background(.bar)
    }

    private func initializeAndScan() async {
        hasCompletedInitialLoad = false
        isLoadingContainers = true
        let found = await service.discoverSteamContainers(libraryItems: store.items)
        guard !Task.isCancelled else { return }
        discoveredContainers = found

        let preferredNorm = initialPrefixPath.map(ContainerProcessMonitor.normalizePrefixPath) ?? ""
        if !preferredNorm.isEmpty {
            selectedPrefixPath = preferredNorm
        } else if let first = found.first {
            selectedPrefixPath = first.prefixPath
        } else if let fallback = service.prefixes.first?.path {
            selectedPrefixPath = ContainerProcessMonitor.normalizePrefixPath(fallback)
        }
        isLoadingContainers = false
        hasCompletedInitialLoad = true

        guard !selectedPrefixPath.isEmpty else { return }
        startScan(prefixPath: selectedPrefixPath)
    }

    private func startScan(prefixPath: String) {
        let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        scanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration
        let extraURLs = extraLibraryURLs
        isScanning = true

        scanTask = Task { @MainActor in
            let useInitialHints = initialPrefixPath.map {
                ContainerProcessMonitor.normalizePrefixPath($0) == ContainerProcessMonitor.normalizePrefixPath(trimmed)
            } ?? false
            let result = await service.scanSteamGames(
                inPrefix: trimmed,
                itemExePath: useInitialHints ? initialItemExePath : nil,
                itemWorkingDir: useInitialHints ? initialItemWorkingDir : nil,
                extraLibraryURLs: extraURLs
            )
            guard !Task.isCancelled, scanGeneration == generation else { return }
            resolvedSteamRoot = result.steamRoot
            scanResponse = result.response
            let imported = service.importedSteamAppIDs(in: store, prefixPath: trimmed)
            selectedAppIDs = Set(
                result.response.apps
                    .filter { $0.installed && !imported.contains($0.appid) }
                    .map(\.appid)
            )
            isScanning = false
            scanTask = nil
        }
    }

    private func promptAddExtraLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = l10n.t(
            "选择额外的 Steam 库根目录（包含 steamapps 文件夹）",
            "Select an extra Steam library root folder (containing steamapps)"
        )
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !extraLibraryURLs.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) {
            extraLibraryURLs.append(url.standardizedFileURL)
        }
        startScan(prefixPath: selectedPrefixPath)
    }

    private func commitImport() async {
        guard !isImporting else { return }
        guard let steamRoot = resolvedSteamRoot else { return }
        let imported = importedAppIDs
        let toImport = installedGames.filter { !imported.contains($0.appid) && selectedAppIDs.contains($0.appid) }
        guard !toImport.isEmpty else { return }
        isImporting = true
        _ = await service.importScannedSteamGames(
            toImport,
            prefixPath: selectedPrefixPath,
            steamRoot: steamRoot,
            into: store
        )
        isImporting = false
        dismiss()
    }
}
