import Foundation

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
