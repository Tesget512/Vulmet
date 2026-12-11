import AppKit
import VulmetKit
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
                    store: store,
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
        let targetWineRoot = service.resolveEffectiveEngine(for: prefix).resolution.wineRoot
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
            let targetWineRoot = service.resolveEffectiveEngine(for: prefix).resolution.wineRoot
            await service.launchPrefixTool(
                prefixPath: prefix.path,
                wineRoot: targetWineRoot,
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
        let targetWineRoot = service.resolveEffectiveEngine(for: prefix).resolution.wineRoot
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

