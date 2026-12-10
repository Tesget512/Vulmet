import Foundation

public enum OnboardingWineEngineFamily: String, CaseIterable, Identifiable, Codable, Sendable {
    case winecxFOSS = "winecx-foss"
    case winecxRebased = "winecx-rebased"
    case gcenx = "gcenx"

    public var id: String { rawValue }

    public var shortTitleZH: String {
        switch self {
        case .winecxFOSS: return "WineCX 26.3"
        case .winecxRebased: return "WineCX Rebase"
        case .gcenx: return "Gcenx"
        }
    }

    public var shortTitleEN: String {
        switch self {
        case .winecxFOSS: return "WineCX 26.3"
        case .winecxRebased: return "WineCX Rebase"
        case .gcenx: return "Gcenx"
        }
    }

    public var fullTitleZH: String {
        switch self {
        case .winecxFOSS: return "WineCX 26.3 (CrossOver-FOSS)"
        case .winecxRebased: return "WineCX 上游 Rebase (dappermint/winecx-gptk)"
        case .gcenx: return "Gcenx (macOS_Wine_builds)"
        }
    }

    public var fullTitleEN: String {
        switch self {
        case .winecxFOSS: return "WineCX 26.3 (CrossOver-FOSS)"
        case .winecxRebased: return "WineCX Upstream Rebase (dappermint/winecx-gptk)"
        case .gcenx: return "Gcenx (macOS_Wine_builds)"
        }
    }

    public var summaryZH: String {
        switch self {
        case .winecxFOSS:
            return "官方推荐 · 内置 Frameworks 与 SHA-256 校验，兼容 AccelVK / D3DMetal / Steam"
        case .winecxRebased:
            return "上游 Wine 11+ Rebase 构建 · 自动附带 .sha256 校验，适合追求新特性的容器"
        case .gcenx:
            return "社区 Gcenx macOS Wine 构建 · 支持 Stable / Staging / Devel 多分支版本"
        }
    }

    public var summaryEN: String {
        switch self {
        case .winecxFOSS:
            return "Recommended · Self-contained Frameworks with SHA-256 verification for AccelVK, D3DMetal & Steam"
        case .winecxRebased:
            return "Upstream Wine 11+ rebased builds with SHA-256 verification from dappermint/winecx-gptk"
        case .gcenx:
            return "Community Gcenx macOS Wine builds across Stable, Staging, and Devel releases"
        }
    }

    public var requiresOnlineReleaseList: Bool {
        switch self {
        case .winecxFOSS: return false
        case .winecxRebased, .gcenx: return true
        }
    }
}

public struct OnboardingGcenxReleaseInput: Equatable, Sendable {
    public let tagName: String
    public let name: String
    public let prerelease: Bool
    public let publishedAt: String?
    public let assetName: String
    public let assetSize: UInt64

    public init(
        tagName: String,
        name: String,
        prerelease: Bool,
        publishedAt: String? = nil,
        assetName: String,
        assetSize: UInt64
    ) {
        self.tagName = tagName
        self.name = name
        self.prerelease = prerelease
        self.publishedAt = publishedAt
        self.assetName = assetName
        self.assetSize = assetSize
    }
}

public struct OnboardingWineVersionOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let family: OnboardingWineEngineFamily
    public let tagName: String
    public let displayLabel: String
    public let subtitle: String
    public let isPrerelease: Bool
    public let downloadSizeBytes: UInt64

    public init(
        id: String,
        family: OnboardingWineEngineFamily,
        tagName: String,
        displayLabel: String,
        subtitle: String,
        isPrerelease: Bool,
        downloadSizeBytes: UInt64
    ) {
        self.id = id
        self.family = family
        self.tagName = tagName
        self.displayLabel = displayLabel
        self.subtitle = subtitle
        self.isPrerelease = isPrerelease
        self.downloadSizeBytes = downloadSizeBytes
    }
}

public struct OnboardingWineSelectionState: Equatable, Sendable {
    public var selectedFamily: OnboardingWineEngineFamily
    public var selectedVersionIDByFamily: [OnboardingWineEngineFamily: String]

    public init(
        selectedFamily: OnboardingWineEngineFamily = .winecxFOSS,
        selectedVersionIDByFamily: [OnboardingWineEngineFamily: String] = [
            .winecxFOSS: WineEngineCatalog.recommendedWineCX.id,
        ]
    ) {
        self.selectedFamily = selectedFamily
        self.selectedVersionIDByFamily = selectedVersionIDByFamily
    }

    public static func winecxFOSSOptions() -> [OnboardingWineVersionOption] {
        WineEngineCatalog.curatedWineCX.map { release in
            OnboardingWineVersionOption(
                id: release.id,
                family: .winecxFOSS,
                tagName: release.tagName,
                displayLabel: "v\(release.version) (\(release.id))",
                subtitle: "SHA-256: \(release.archiveSha256.prefix(12))…",
                isPrerelease: false,
                downloadSizeBytes: release.totalDownloadSize
            )
        }
    }

    public static func rebasedOptions(from releases: [WineCXRebasedRelease]) -> [OnboardingWineVersionOption] {
        releases.compactMap { release in
            guard let asset = release.primaryAsset else { return nil }
            let hint = release.upstreamWineVersionHint.map { " · Wine \($0)" } ?? ""
            let preSuffix = release.prerelease ? " (Prerelease)" : ""
            return OnboardingWineVersionOption(
                id: release.tagName,
                family: .winecxRebased,
                tagName: release.tagName,
                displayLabel: "\(release.tagName)\(hint)\(preSuffix)",
                subtitle: asset.name,
                isPrerelease: release.prerelease,
                downloadSizeBytes: asset.size
            )
        }
    }

    public static func gcenxOptions(from releases: [OnboardingGcenxReleaseInput]) -> [OnboardingWineVersionOption] {
        releases.map { release in
            let rawTitle = release.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let baseLabel = rawTitle.isEmpty ? release.tagName : rawTitle
            let preSuffix = release.prerelease && !baseLabel.lowercased().contains("rc") ? " (Prerelease)" : ""
            return OnboardingWineVersionOption(
                id: release.tagName,
                family: .gcenx,
                tagName: release.tagName,
                displayLabel: "\(baseLabel)\(preSuffix)",
                subtitle: release.assetName,
                isPrerelease: release.prerelease,
                downloadSizeBytes: release.assetSize
            )
        }
    }

    /// Resolves the best default version ID: preserves an existing valid selection,
    /// otherwise selects the newest non-prerelease (latest stable), falling back to the first item.
    public static func defaultSelectedVersionID(
        in options: [OnboardingWineVersionOption],
        currentSelection: String?
    ) -> String? {
        if let currentSelection,
           options.contains(where: { $0.id == currentSelection }) {
            return currentSelection
        }
        if let stable = options.first(where: { !$0.isPrerelease }) {
            return stable.id
        }
        return options.first?.id
    }

    public mutating func selectFamily(_ family: OnboardingWineEngineFamily) {
        selectedFamily = family
    }

    public mutating func selectVersion(_ versionID: String, for family: OnboardingWineEngineFamily) {
        selectedVersionIDByFamily[family] = versionID
    }

    @discardableResult
    public mutating func syncOptions(
        _ options: [OnboardingWineVersionOption],
        for family: OnboardingWineEngineFamily
    ) -> String? {
        let resolved = Self.defaultSelectedVersionID(
            in: options,
            currentSelection: selectedVersionIDByFamily[family]
        )
        if let resolved {
            selectedVersionIDByFamily[family] = resolved
        } else {
            selectedVersionIDByFamily.removeValue(forKey: family)
        }
        return resolved
    }

    public func selectedVersion(
        for family: OnboardingWineEngineFamily,
        options: [OnboardingWineVersionOption]
    ) -> OnboardingWineVersionOption? {
        if let selectedID = selectedVersionIDByFamily[family],
           let matched = options.first(where: { $0.id == selectedID }) {
            return matched
        }
        if let fallbackID = Self.defaultSelectedVersionID(in: options, currentSelection: nil) {
            return options.first(where: { $0.id == fallbackID })
        }
        return nil
    }

    public func canTriggerDownloadAndPrepare(
        options: [OnboardingWineVersionOption],
        isFetchingList: Bool,
        isBusy: Bool
    ) -> Bool {
        guard !isBusy else { return false }
        if !selectedFamily.requiresOnlineReleaseList {
            return !options.isEmpty
        }
        guard !isFetchingList else { return false }
        return selectedVersion(for: selectedFamily, options: options) != nil
    }
}

public struct OnboardingEngineCandidate: Equatable, Sendable {
    public let name: String
    public let wineRoot: String
    public let runner: String
    public let flavor: WineEngineFlavor
    public let isReadOnly: Bool
    public let isDefault: Bool

    public init(
        name: String = "",
        wineRoot: String,
        runner: String,
        flavor: WineEngineFlavor,
        isReadOnly: Bool = false,
        isDefault: Bool = false
    ) {
        self.name = name
        self.wineRoot = wineRoot
        self.runner = runner
        self.flavor = flavor
        self.isReadOnly = isReadOnly
        self.isDefault = isDefault
    }
}

public enum ContainerInitPreflightResult: Equatable, Sendable {
    case ready(engine: OnboardingEngineCandidate)
    case missingEngine(reasonZH: String, reasonEN: String)
    case incompatibleEngine(reasonZH: String, reasonEN: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var errorMessageZH: String? {
        switch self {
        case .ready:
            return nil
        case let .missingEngine(reasonZH, _), let .incompatibleEngine(reasonZH, _):
            return reasonZH
        }
    }

    public var errorMessageEN: String? {
        switch self {
        case .ready:
            return nil
        case let .missingEngine(_, reasonEN), let .incompatibleEngine(_, reasonEN):
            return reasonEN
        }
    }
}

public enum DefaultContainerPreparationAction: Equatable, Sendable {
    case runWineboot(engine: OnboardingEngineCandidate)
    case downloadEngineFirst(reasonZH: String, reasonEN: String)
    case requireUserAction(reasonZH: String, reasonEN: String)
}

public enum WineEngineReadiness {
    public static let missingEngineReasonZH =
        "未检测到可用 Wine 引擎，无法执行容器初始化（wineboot）。请先下载推荐引擎或手动导入本地 Wine 目录。"
    public static let missingEngineReasonEN =
        "No usable standalone Wine engine was detected to initialize a container (wineboot). Download the recommended engine or import a local Wine directory first."
    public static let crossOverWrapperReasonZH =
        "检测到本机 CrossOver 商业版只读包，其内置启动脚本仅用于 CrossOver Bottle，无法直接执行独立容器初始化（wineboot）。请先下载推荐开源 WineCX 引擎，或手动导入本地 Wine 目录。"
    public static let crossOverWrapperReasonEN =
        "Only a read-only CrossOver.app bundle was detected; its bottle launcher cannot initialize standalone Wine containers (wineboot). Download the recommended WineCX engine or import a local Wine directory first."

    public static func isCrossOverNonStandalone(_ candidate: OnboardingEngineCandidate) -> Bool {
        if candidate.flavor == .crossoverReadOnly {
            return true
        }
        if WineEngineCatalog.isCrossOverBundlePath(candidate.wineRoot)
            || WineEngineCatalog.isCrossOverBundlePath(candidate.runner) {
            return true
        }
        return false
    }

    public static func isUsableForStandaloneContainerInit(
        _ candidate: OnboardingEngineCandidate,
        fileManager: FileManager = .default
    ) -> Bool {
        let runner = candidate.runner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !runner.isEmpty else { return false }
        guard !isCrossOverNonStandalone(candidate) else { return false }
        return fileManager.isExecutableFile(atPath: runner)
    }

    public static func usableStandaloneEngines(
        from candidates: [OnboardingEngineCandidate],
        fileManager: FileManager = .default
    ) -> [OnboardingEngineCandidate] {
        candidates.filter { isUsableForStandaloneContainerInit($0, fileManager: fileManager) }
    }

    public static func selectPreferredStandaloneEngine(
        from candidates: [OnboardingEngineCandidate],
        savedDefault: String?,
        fileManager: FileManager = .default
    ) -> OnboardingEngineCandidate? {
        let usable = usableStandaloneEngines(from: candidates, fileManager: fileManager)
        guard !usable.isEmpty else { return nil }
        let tuples = usable.map { (wineRoot: $0.wineRoot, flavor: $0.flavor, isDefault: $0.isDefault) }
        if let chosenRoot = WineEngineCatalog.selectPreferredWineRoot(engines: tuples, savedDefault: savedDefault),
           let match = usable.first(where: { $0.wineRoot == chosenRoot }) {
            return match
        }
        return usable.first
    }

    public static func validateForWinebootInit(
        selectedEngine: OnboardingEngineCandidate?,
        availableEngines: [OnboardingEngineCandidate],
        fileManager: FileManager = .default
    ) -> ContainerInitPreflightResult {
        if let engine = selectedEngine {
            if isCrossOverNonStandalone(engine) {
                return .incompatibleEngine(
                    reasonZH: crossOverWrapperReasonZH,
                    reasonEN: crossOverWrapperReasonEN
                )
            }
            let runner = engine.runner.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !runner.isEmpty, fileManager.isExecutableFile(atPath: runner) else {
                let displayPath = runner.isEmpty ? engine.wineRoot : runner
                return .missingEngine(
                    reasonZH: "当前 Wine 引擎缺少可执行文件（\(displayPath)），无法执行容器初始化（wineboot）。请先重新检测、下载推荐引擎或手动导入本地 Wine 目录。",
                    reasonEN: "The selected Wine engine binary is missing or not executable (\(displayPath)), so wineboot cannot run. Retry detection, download the recommended engine, or import a local Wine directory."
                )
            }
            return .ready(engine: engine)
        }

        if availableEngines.contains(where: isCrossOverNonStandalone) {
            return .incompatibleEngine(
                reasonZH: crossOverWrapperReasonZH,
                reasonEN: crossOverWrapperReasonEN
            )
        }

        return .missingEngine(
            reasonZH: missingEngineReasonZH,
            reasonEN: missingEngineReasonEN
        )
    }

    public static func planDefaultContainerPreparation(
        availableEngines: [OnboardingEngineCandidate],
        savedDefault: String?,
        autoDownloadEngineIfMissing: Bool,
        fileManager: FileManager = .default
    ) -> DefaultContainerPreparationAction {
        if let preferred = selectPreferredStandaloneEngine(
            from: availableEngines,
            savedDefault: savedDefault,
            fileManager: fileManager
        ) {
            let preflight = validateForWinebootInit(
                selectedEngine: preferred,
                availableEngines: availableEngines,
                fileManager: fileManager
            )
            if case let .ready(readyEngine) = preflight {
                return .runWineboot(engine: readyEngine)
            }
        }

        let preflight = validateForWinebootInit(
            selectedEngine: nil,
            availableEngines: availableEngines,
            fileManager: fileManager
        )
        let reasonZH = preflight.errorMessageZH ?? missingEngineReasonZH
        let reasonEN = preflight.errorMessageEN ?? missingEngineReasonEN

        if autoDownloadEngineIfMissing {
            return .downloadEngineFirst(reasonZH: reasonZH, reasonEN: reasonEN)
        }
        return .requireUserAction(reasonZH: reasonZH, reasonEN: reasonEN)
    }
}

public enum OnboardingState: Equatable, Sendable {
    case loading
    case needsEngine
    case needsContainer
    case ready
    case failed(String)

    public static func derive(
        loading: Bool,
        engineCount: Int,
        containerCount: Int,
        failure: String? = nil
    ) -> OnboardingState {
        if let failure, !failure.isEmpty {
            return .failed(failure)
        }
        if loading {
            return .loading
        }
        if engineCount <= 0 {
            return .needsEngine
        }
        if containerCount <= 0 {
            return .needsContainer
        }
        return .ready
    }

    public static func deriveForColdStart(
        loading: Bool,
        engineCount: Int,
        containerCount: Int,
        hasCachedSnapshot: Bool,
        libraryItemCount: Int,
        hasLocalContainersOnDisk: Bool,
        failure: String? = nil
    ) -> OnboardingState {
        if hasCachedSnapshot || libraryItemCount > 0 || containerCount > 0 || hasLocalContainersOnDisk {
            return .ready
        }
        return derive(
            loading: loading,
            engineCount: engineCount,
            containerCount: containerCount,
            failure: failure
        )
    }

    public static func deriveForColdStart(
        loading: Bool,
        engines: [OnboardingEngineCandidate],
        containerCount: Int,
        hasCachedSnapshot: Bool,
        libraryItemCount: Int,
        hasLocalContainersOnDisk: Bool,
        failure: String? = nil,
        fileManager: FileManager = .default
    ) -> OnboardingState {
        let usableEngineCount = WineEngineReadiness.usableStandaloneEngines(
            from: engines,
            fileManager: fileManager
        ).count
        return deriveForColdStart(
            loading: loading,
            engineCount: usableEngineCount,
            containerCount: containerCount,
            hasCachedSnapshot: hasCachedSnapshot,
            libraryItemCount: libraryItemCount,
            hasLocalContainersOnDisk: hasLocalContainersOnDisk,
            failure: failure
        )
    }
}
