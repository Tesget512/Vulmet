import AppKit
import Combine
import Foundation
import VulmetKit

/// Scoped observable store for the active container's font inventory so background font scans
/// do not trigger whole-app `BackendService` SwiftUI invalidation storms during page switches.
@MainActor
final class PrefixFontsStore: ObservableObject {
    @Published private(set) var items: [PrefixFontItem] = []

    func update(_ next: [PrefixFontItem]) {
        guard items != next else { return }
        items = next
    }
}

/// Scoped observable store for high-frequency engine and graphics layer download progress so
/// streaming ticks only invalidate active progress views instead of the entire `BackendService` graph.
@MainActor
final class DownloadProgressStore: ObservableObject {
    struct EngineProgress: Equatable, Sendable {
        var progress: Double = 0.0
        var downloadedBytes: Int64 = 0
        var expectedBytes: Int64 = 0
        var phase: String = ""
        var statusText: String = ""
    }

    struct LayerProgress: Equatable, Sendable {
        var phase: String = ""
        var progress: Double = 0.0
        var statusText: String = ""
    }

    struct AppUpdateProgress: Equatable, Sendable {
        var progress: Double = 0.0
        var downloadedBytes: Int64 = 0
        var expectedBytes: Int64 = 0
        var phase: String = ""
        var statusText: String = ""
        var sourceLabel: String = ""
    }

    @Published private(set) var engine = EngineProgress()
    @Published private(set) var layer = LayerProgress()
    @Published private(set) var appUpdate = AppUpdateProgress()

    private var lastEngineEmitTime: CFAbsoluteTime = 0
    private var lastLayerEmitTime: CFAbsoluteTime = 0
    private var lastAppUpdateEmitTime: CFAbsoluteTime = 0
    private let minUpdateInterval: TimeInterval
    private let minProgressDelta: Double

    init(minUpdateInterval: TimeInterval = 0.1, minProgressDelta: Double = 0.005) {
        self.minUpdateInterval = minUpdateInterval
        self.minProgressDelta = minProgressDelta
    }

    var downloadProgress: Double { engine.progress }
    var downloadedBytes: Int64 { engine.downloadedBytes }
    var expectedBytes: Int64 { engine.expectedBytes }
    var downloadPhase: String { engine.phase }
    var downloadStatusText: String { engine.statusText }

    var layerDownloadPhase: String { layer.phase }
    var layerDownloadProgress: Double { layer.progress }
    var layerDownloadStatusText: String { layer.statusText }

    func updateEngineProgress(
        progress: Double? = nil,
        downloadedBytes: Int64? = nil,
        expectedBytes: Int64? = nil,
        phase: String? = nil,
        statusText: String? = nil,
        force: Bool = false
    ) {
        var next = engine
        if let progress { next.progress = progress }
        if let downloadedBytes { next.downloadedBytes = downloadedBytes }
        if let expectedBytes { next.expectedBytes = expectedBytes }
        if let phase { next.phase = phase }
        if let statusText { next.statusText = statusText }
        guard next != engine else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let phaseChanged = next.phase != engine.phase
        let isBoundary = next.progress <= 0.0 || next.progress >= 1.0
        if !force && !phaseChanged && !isBoundary {
            let elapsed = now - lastEngineEmitTime
            let progressDelta = abs(next.progress - engine.progress)
            if elapsed < minUpdateInterval && progressDelta < minProgressDelta {
                return
            }
        }
        lastEngineEmitTime = now
        engine = next
    }

    func resetEngineProgress(progress: Double = 0.0) {
        let next = EngineProgress(
            progress: progress,
            downloadedBytes: 0,
            expectedBytes: 0,
            phase: "",
            statusText: ""
        )
        lastEngineEmitTime = CFAbsoluteTimeGetCurrent()
        guard next != engine else { return }
        engine = next
    }

    func updateLayerProgress(
        phase: String? = nil,
        progress: Double? = nil,
        statusText: String? = nil,
        force: Bool = false
    ) {
        var next = layer
        if let phase { next.phase = phase }
        if let progress { next.progress = progress }
        if let statusText { next.statusText = statusText }
        guard next != layer else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let phaseChanged = next.phase != layer.phase
        let isBoundary = next.progress <= 0.0 || next.progress >= 1.0
        if !force && !phaseChanged && !isBoundary {
            let elapsed = now - lastLayerEmitTime
            let progressDelta = abs(next.progress - layer.progress)
            if elapsed < minUpdateInterval && progressDelta < minProgressDelta {
                return
            }
        }
        lastLayerEmitTime = now
        layer = next
    }

    func resetLayerProgress(progress: Double = 0.0) {
        let next = LayerProgress(
            phase: "",
            progress: progress,
            statusText: ""
        )
        lastLayerEmitTime = CFAbsoluteTimeGetCurrent()
        guard next != layer else { return }
        layer = next
    }

    func updateAppUpdateProgress(
        progress: Double? = nil,
        downloadedBytes: Int64? = nil,
        expectedBytes: Int64? = nil,
        phase: String? = nil,
        statusText: String? = nil,
        sourceLabel: String? = nil,
        force: Bool = false
    ) {
        var next = appUpdate
        if let progress { next.progress = progress }
        if let downloadedBytes { next.downloadedBytes = downloadedBytes }
        if let expectedBytes { next.expectedBytes = expectedBytes }
        if let phase { next.phase = phase }
        if let statusText { next.statusText = statusText }
        if let sourceLabel { next.sourceLabel = sourceLabel }
        guard next != appUpdate else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let phaseChanged = next.phase != appUpdate.phase || next.sourceLabel != appUpdate.sourceLabel
        let isBoundary = next.progress <= 0.0 || next.progress >= 1.0
        if !force && !phaseChanged && !isBoundary {
            let elapsed = now - lastAppUpdateEmitTime
            let progressDelta = abs(next.progress - appUpdate.progress)
            if elapsed < minUpdateInterval && progressDelta < minProgressDelta {
                return
            }
        }
        lastAppUpdateEmitTime = now
        appUpdate = next
    }

    func resetAppUpdateProgress(progress: Double = 0.0) {
        let next = AppUpdateProgress(
            progress: progress,
            downloadedBytes: 0,
            expectedBytes: 0,
            phase: "",
            statusText: "",
            sourceLabel: ""
        )
        lastAppUpdateEmitTime = CFAbsoluteTimeGetCurrent()
        guard next != appUpdate else { return }
        appUpdate = next
    }
}

/// Central `@MainActor` coordinator for container discovery, engine/layer management, Steam
/// integration, app launches, performance HUD, and long-running background operations.
///
/// Domain-specific workflows live in `Services/*.swift` extensions to keep state ownership unified
/// while isolating high-frequency updates (such as `PrefixFontsStore` and `SessionLogStore`).
@MainActor
final class BackendService: ObservableObject {
    nonisolated static let steamClientItemID = UUID(uuidString: "57E4A100-0000-4000-8000-000000000001")!
    private static let globalSteamAntiFlickerDefaultsKey = VulmetDefaults.Keys.globalSteamAntiFlicker

    @Published var enginesResponse: WineEnginesResponse?
    @Published var enginesState: ResourceState<WineEnginesResponse> = .loading

    @Published var doctorResponse: DoctorResponse?
    @Published var doctorState: ResourceState<DoctorResponse> = .loading
    @Published var rawDoctorJSON: String = ""
    @Published var win64ProbeReport: Win64GraphicsProbeReport?
    @Published var win64ProbeRawJSON: String = ""
    @Published var win64ProbeSummary: String = ""
    @Published var win64ProbeError: String?
    @Published var isRunningWin64Probe: Bool = false
    @Published var win64ProbePrefixPath: String = ""
    @Published var win64ProbeBackend: GraphicsBackend = .accelvk
    @Published var prefixAudioHealth: PrefixAudioHealth?
    @Published var audioRepairStatusMessage: String?
    @Published var cacheResponse: CacheStatusResponse?
    @Published var cacheState: ResourceState<CacheStatusResponse> = .loading

    @Published var prefixesDir: String = ""
    @Published var prefixes: [PrefixSummary] = []
    @Published var prefixesState: ResourceState<[PrefixSummary]> = .loading
    @Published var selectedPrefixPath: String = ""
    let prefixFontsStore = PrefixFontsStore()

    var selectedPrefixFonts: [PrefixFontItem] {
        get { prefixFontsStore.items }
        set { prefixFontsStore.update(newValue) }
    }

    @Published var gcenxReleases: [GcenxRelease] = []
    @Published var isFetchingReleases: Bool = false
    @Published var isDownloadingEngine: Bool = false
    let downloadProgressStore = DownloadProgressStore()

    var downloadProgress: Double {
        get { downloadProgressStore.downloadProgress }
        set { downloadProgressStore.updateEngineProgress(progress: newValue, force: true) }
    }
    var downloadedBytes: Int64 {
        get { downloadProgressStore.downloadedBytes }
        set { downloadProgressStore.updateEngineProgress(downloadedBytes: newValue, force: true) }
    }
    var expectedBytes: Int64 {
        get { downloadProgressStore.expectedBytes }
        set { downloadProgressStore.updateEngineProgress(expectedBytes: newValue, force: true) }
    }
    var downloadPhase: String {
        get { downloadProgressStore.downloadPhase }
        set { downloadProgressStore.updateEngineProgress(phase: newValue, force: true) }
    }
    var downloadStatusText: String {
        get { downloadProgressStore.downloadStatusText }
        set { downloadProgressStore.updateEngineProgress(statusText: newValue, force: true) }
    }

    @Published var graphicsLayers: [GraphicsLayerStatus] = []
    @Published var layersState: ResourceState<[GraphicsLayerStatus]> = .loading
    @Published var layersDir: String = ""
    @Published var accelvkReleases: [GcenxRelease] = []
    @Published var nvkReleases: [GcenxRelease] = []
    @Published var vkd3dReleases: [GcenxRelease] = []
    @Published var dxvkUpstreamReleases: [GcenxRelease] = []
    @Published var d3dMetalReleases: [GcenxRelease] = []
    @Published var dxvkReleases: [GcenxRelease] = []
    @Published var dxmtReleases: [GcenxRelease] = []
    @Published var isFetchingLayerReleases: Bool = false
    @Published var isInstallingLayer: Bool = false
    @Published var activeLayerKind: String = ""
    var layerDownloadPhase: String {
        get { downloadProgressStore.layerDownloadPhase }
        set { downloadProgressStore.updateLayerProgress(phase: newValue, force: true) }
    }
    var layerDownloadProgress: Double {
        get { downloadProgressStore.layerDownloadProgress }
        set { downloadProgressStore.updateLayerProgress(progress: newValue, force: true) }
    }
    var layerDownloadStatusText: String {
        get { downloadProgressStore.layerDownloadStatusText }
        set { downloadProgressStore.updateLayerProgress(statusText: newValue, force: true) }
    }

    @Published var isRefreshing: Bool = false
    @Published var hasCachedStartupSnapshot: Bool = false
    @Published var rdnaDetection: AMDRDNADetection = AMDRDNADetection(isAMDRDNA: false)
    @Published var nvidiaDetection: NVIDIADriverDetection = NVIDIADriverDetection()
    @Published var nvkInspection: NVIDIANVKProviderInspection = NVIDIANVKProviderInspection(readiness: .providerMissing)
    @Published var preferredDiscreteGPUVendor: String? = nil
    @Published var steamHostsStatus: SteamHostsStatus = SteamHostsStatus(detected: false, matchedCount: 0, sampleDomains: [], markerHint: nil)
    @Published var globalSteamAntiFlicker: Bool = VulmetDefaults.bool(
        forKey: VulmetDefaults.Keys.globalSteamAntiFlicker,
        legacyKey: VulmetDefaults.Keys.legacyGlobalSteamAntiFlicker,
        defaultValue: true
    ) {
        didSet {
            UserDefaults.standard.set(globalSteamAntiFlicker, forKey: Self.globalSteamAntiFlickerDefaultsKey)
        }
    }
    @Published var globalSteamUIScale: SteamUIScaleMode = SteamUIScaleMode.load() {
        didSet {
            globalSteamUIScale.save()
        }
    }

    @Published var lastError: String?
    @Published var isInstallingApp: Bool = false
    @Published var lastLaunchedItem: LibraryItem?

    @Published var winetricksStepIndex: Int = 0
    @Published var winetricksStepTotal: Int = 0
    @Published var winetricksCurrentVerb: String = ""

    @Published var detectedMissingVerbs: [MissingDllSuggestion] = []
    @Published var detectedLocaleEmulatorHint: Bool = false

    @Published var requestedTab: PatcherTab?
    @Published var requestedSettingsSection: SettingsSection?

    @Published var steamStatus: SteamStatus?
    @Published var steamState: ResourceState<SteamStatus> = .loading
    @Published var steamScanResponse: SteamScanResponse?
    @Published var steamMode: SteamCEFMode = .inProcessDisableGPU
    @Published var isSteamBusy: Bool = false

    @Published var resolvedRuntimePath: String = ""
    @Published var pendingIncomingURLs: [URL] = []
    @Published var pendingIncomingFileRequest: IncomingFileRequest?
    @Published var pendingIncomingFolderURL: URL?
    @Published var pendingRunCommandRequest: RunCommandRequest?
    @Published var pendingInstallRequest: InstallExecutableRequest?
    @Published var appUpdateStatus: AppUpdateStatus = .idle
    @Published var appUpdateInstallState: AppUpdateInstallState = .idle
    @Published var requestedContainerID: ContainerID?
    @Published var lastClonePerformance: ClonePerformance?
    @Published var defaultWineEngineRoot: String?
    @Published var containerTemplateCount: Int = 0
    @Published private(set) var hasActiveOperation: Bool = false
    @Published private(set) var hasLocalContainersOnDisk: Bool = false
    @Published private(set) var itemHealthIssues: [UUID: LibraryItemIssue] = [:]
    var itemHealthCheckedKeys: [UUID: String] = [:]
    var itemHealthPendingIDs: Set<UUID> = []

    var steamClientConfigCacheLoaded: Bool = false
    var cachedSteamClientConfig: SteamClientConfig? = nil
    @Published var globalFSR4Config: FSR4Config = FSR4GlobalConfigStore.load() {
        didSet {
            FSR4GlobalConfigStore.save(globalFSR4Config)
        }
    }
    @Published private(set) var fsr4StackStatus: FSR4StackStatus?
    @Published var isPreparingFSR4: Bool = false

    let sessionLogStore = SessionLogStore()
    let operations = OperationCenter()
    let hudManager = PerformanceHUDManager()
    let wineCXRebasedStore = WineCXRebasedCatalogStore()
    private var autoDismissTasks: [UUID: Task<Void, Never>] = [:]
    private var operationsActiveCancellable: AnyCancellable?
    var didScheduleAutoUpdateCheck: Bool = false
    var didScheduleAutoComponentUpdateCheck: Bool = false

    // MARK: - Component Automatic Update State
    @Published var availableComponentUpdates: [ComponentUpdateItem] = []
    @Published var isCheckingComponentUpdates: Bool = false
    @Published var activeUpdatingComponentID: ManagedComponentID? = nil
    @Published var lastComponentUpdateCheckAt: Date? = ComponentUpdatePolicy.lastCheckDate()
    @Published var componentUpdateCheckError: String? = nil
    @Published var skippedComponentVersions: [ManagedComponentID: String] = ComponentUpdatePolicy.skippedVersions()
    @Published var dismissedComponentBannerSignature: String? = nil
    var cachedComponentUpdateDoc: ComponentUpdateCacheDocument = ComponentUpdateCacheDocument()
    var didLoadComponentUpdateCache: Bool = false
    var activeComponentUpdateCheckTask: Task<Void, Never>? = nil
    var activeComponentUpdateCheckForced: Bool = false

    var hasAvailableAppUpdate: Bool {
        if case .updateAvailable = appUpdateStatus {
            return true
        }
        return false
    }

    var engineComponentUpdates: [ComponentUpdateItem] {
        availableComponentUpdates.filter { $0.settingsSection == .engines }
    }

    var layerComponentUpdates: [ComponentUpdateItem] {
        availableComponentUpdates.filter { $0.settingsSection == .layers }
    }

    var totalAvailableUpdateCount: Int {
        (hasAvailableAppUpdate ? 1 : 0) + availableComponentUpdates.count
    }

    var isComponentUpdateBannerDismissed: Bool {
        guard !availableComponentUpdates.isEmpty else { return true }
        let sig = ComponentUpdatePolicy.bannerSignature(for: availableComponentUpdates)
        return dismissedComponentBannerSignature == sig
    }

    func componentUpdate(for id: ManagedComponentID) -> ComponentUpdateItem? {
        availableComponentUpdates.first(where: { $0.componentID == id })
    }

    var isBusy: Bool {
        hasActiveOperation
            || isInstallingApp
            || isDownloadingEngine
            || isInstallingLayer
            || isFetchingReleases
            || isFetchingLayerReleases
            || isSteamBusy
            || isPreparingFSR4
            || appUpdateInstallState.isBusy
    }

    func refreshFSR4Status() async {
        let supportDir = vulmetSupportDir
        let accelDir = installedLayerPath(for: .accelvk)
        let status = await Task.detached(priority: .utility) {
            FSR4RuntimeManager.status(supportDir: supportDir, accelVKDir: accelDir)
        }.value
        self.fsr4StackStatus = status
    }

    func prepareFSR4Runtime(force: Bool = false) async -> Bool {
        guard !isPreparingFSR4 else { return false }
        isPreparingFSR4 = true
        lastError = nil
        let opID = operations.start(
            kind: .graphicsLayer,
            title: "准备 AMD FSR 4.1.2 运行时",
            phase: "下载并校验 OptiScaler / FFX 2.4.0 / amdxc64 垫片…",
            detail: "GPUOpen FFX 2.4.0 + OptiScaler v0.9.5"
        )
        defer { isPreparingFSR4 = false }
        let supportDir = vulmetSupportDir
        let accelDir = installedLayerPath(for: .accelvk)
        let proxyInfo = await resolvePreferredProxyAsync()
        let proxyURL = proxyInfo?.url
        let customPath = globalFSR4Config.customAmdxcffx64Path
        let result: Result<FSR4StackStatus, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let st = try FSR4RuntimeManager.prepare(
                    supportDir: supportDir,
                    accelVKDir: accelDir,
                    proxyURL: proxyURL,
                    customAmdxcffxPath: customPath,
                    force: force
                )
                return .success(st)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let st):
            fsr4StackStatus = st
            completeOperationWithAutoDismiss(id: opID)
            return true
        case .failure(let err):
            let msg = "准备 FSR 4 运行时失败：\(err.localizedDescription)"
            lastError = msg
            operations.fail(id: opID, error: msg)
            return false
        }
    }

    func restoreOptiScaler(gameDir: String, exePath: String? = nil) async -> OptiScalerRestoreReport? {
        let result: Result<OptiScalerRestoreReport, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try OptiScalerDeploymentManager.restore(gameDir: gameDir, exePath: exePath))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let rep):
            return rep
        case .failure(let err):
            lastError = "还原 OptiScaler 失败：\(err.localizedDescription)"
            return nil
        }
    }

    var activeOperation: OperationRecord? {
        operations.active.last
    }

    var sessionProcesses: [UUID: Process] = [:]
    var sessionLogTeeWriters: [UUID: SessionLogTeeWriter] = [:]
    /// Retains cold-started Steam host `Process` instances spawned for Steam game launches
    /// without binding them to `sessionProcesses[gameItemID]` (so stopping a game never kills Steam).
    var detachedSteamHostProcesses: [ObjectIdentifier: Process] = [:]
    var sessionLineDecoders: [UUID: StreamingLineDecoder] = [:]
    var installerProcess: Process?
    var installerOperationID: UUID?
    var installerCancelledByUser: Bool = false
    var lastInstallSnapshotRoot: String?
    var lastInstallBeforeLnks: Set<String> = []
    var lastInstallBeforePF: Set<String> = []
    var lastInstallStartedAt: Date?
    var operationProcesses: [UUID: Process] = [:]
    var operationProcessGroups: [UUID: ProcessGroupHandle] = [:]
    var operationPrefixTargets: [UUID: (prefixPath: String, wineRoot: String)] = [:]
    var cancelledOperationIDs: Set<UUID> = []
    var activeDownloadOperationID: UUID?
    var activeDownloadTask: URLSessionDownloadTask?
    var activeDownloadSession: URLSession?

    var liveLog: String {
        get { sessionLogStore.liveLog }
        set { sessionLogStore.liveLog = newValue }
    }

    var consoleLog: String {
        get { sessionLogStore.consoleLog }
        set { sessionLogStore.consoleLog = newValue }
    }

    var appSessions: [UUID: AppRunSession] {
        get {
            sessionLogStore.appSessions.mapValues { record in
                AppRunSession(
                    id: record.id,
                    title: record.title,
                    isRunning: record.isRunning,
                    startedAt: record.startedAt,
                    endedAt: record.endedAt,
                    exitCode: record.exitCode,
                    log: record.log
                )
            }
        }
        set {
            sessionLogStore.appSessions = newValue.mapValues { session in
                RuntimeSessionRecord(
                    id: session.id,
                    title: session.title,
                    isRunning: session.isRunning,
                    startedAt: session.startedAt,
                    endedAt: session.endedAt,
                    exitCode: session.exitCode,
                    log: session.log
                )
            }
        }
    }

    var sessionOrder: [UUID] {
        get { sessionLogStore.sessionOrder }
        set { sessionLogStore.sessionOrder = newValue }
    }

    var activeLogFilterID: UUID? {
        get { sessionLogStore.activeLogFilterID }
        set { sessionLogStore.activeLogFilterID = newValue }
    }

    var isGameRunning: Bool {
        sessionLogStore.hasRunningSessions
    }

    var runningSessionCount: Int {
        sessionLogStore.runningSessionCount
    }

    var orderedSessions: [AppRunSession] {
        sessionLogStore.orderedSessions.map { record in
            AppRunSession(
                id: record.id,
                title: record.title,
                isRunning: record.isRunning,
                startedAt: record.startedAt,
                endedAt: record.endedAt,
                exitCode: record.exitCode,
                log: record.log
            )
        }
    }

    func isItemRunning(_ id: UUID) -> Bool {
        sessionLogStore.isItemRunning(id)
    }

    var detectedWineEngines: [WineEngineInfo] {
        if let engines = enginesResponse?.wineEngines, !engines.isEmpty {
            return engines
        }
        return doctorResponse?.wineEngines ?? []
    }

    var curatedWineCXReleases: [CuratedWineEngineRelease] {
        WineEngineCatalog.curatedWineCX
    }

    private static func onboardingCandidate(for engine: WineEngineInfo) -> OnboardingEngineCandidate {
        OnboardingEngineCandidate(
            name: engine.name,
            wineRoot: engine.wineRoot,
            runner: engine.runner,
            flavor: engine.engineFlavor,
            isReadOnly: engine.isReadOnly,
            isDefault: engine.isDefault
        )
    }

    var usableStandaloneWineEngines: [WineEngineInfo] {
        detectedWineEngines.filter {
            WineEngineReadiness.isUsableForStandaloneContainerInit(Self.onboardingCandidate(for: $0))
        }
    }

    var preferredStandaloneWineEngine: WineEngineInfo? {
        let candidates = detectedWineEngines.map(Self.onboardingCandidate)
        guard let chosen = WineEngineReadiness.selectPreferredStandaloneEngine(
            from: candidates,
            savedDefault: defaultWineEngineRoot
        ) else {
            return nil
        }
        return detectedWineEngines.first(where: { $0.wineRoot == chosen.wineRoot })
    }

    func validateStandaloneEngineForWinebootInit(
        requestedRoot: String
    ) -> (engine: WineEngineInfo?, preflight: ContainerInitPreflightResult) {
        let trimmed = requestedRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected: WineEngineInfo?
        if !trimmed.isEmpty && trimmed.lowercased() != "auto" {
            selected = resolveWineEngine(forRoot: trimmed)
        } else {
            selected = preferredStandaloneWineEngine
        }
        let availableCandidates = detectedWineEngines.map(Self.onboardingCandidate)
        let preflight = WineEngineReadiness.validateForWinebootInit(
            selectedEngine: selected.map(Self.onboardingCandidate),
            availableEngines: availableCandidates
        )
        switch preflight {
        case .ready:
            return (selected, preflight)
        case .missingEngine, .incompatibleEngine:
            return (nil, preflight)
        }
    }

    func defaultContainerPreparationAction(
        autoDownloadEngineIfMissing: Bool
    ) -> DefaultContainerPreparationAction {
        WineEngineReadiness.planDefaultContainerPreparation(
            availableEngines: detectedWineEngines.map(Self.onboardingCandidate),
            savedDefault: defaultWineEngineRoot,
            autoDownloadEngineIfMissing: autoDownloadEngineIfMissing
        )
    }

    var preferredWineEngine: WineEngineInfo? {
        let engines = detectedWineEngines
        guard !engines.isEmpty else { return nil }
        let tuples = engines.map { (wineRoot: $0.wineRoot, flavor: $0.engineFlavor, isDefault: $0.isDefault) }
        if let chosen = WineEngineCatalog.selectPreferredWineRoot(
            engines: tuples,
            savedDefault: defaultWineEngineRoot
        ), let match = engines.first(where: { $0.wineRoot == chosen }) {
            return match
        }
        return engines.first
    }

    var preferredWineRoot: String {
        preferredWineEngine?.wineRoot ?? ""
    }

    func isInstalledWineCX(_ release: CuratedWineEngineRelease) -> Bool {
        detectedWineEngines.contains { engine in
            engine.engineId == release.id
                || (engine.engineFlavor == .winecx && engine.wineRoot.contains("/\(release.id)/"))
        }
    }

    var coreResourceLoading: Bool {
        enginesState.isLoading || prefixesState.isLoading || steamState.isLoading
    }

    var coreResourceFailure: String? {
        enginesState.error ?? prefixesState.error ?? steamState.error
    }

    var onboardingState: OnboardingState {
        return OnboardingState.deriveForColdStart(
            loading: coreResourceLoading,
            engines: detectedWineEngines.map(Self.onboardingCandidate),
            containerCount: prefixes.count,
            hasCachedSnapshot: hasCachedStartupSnapshot,
            libraryItemCount: 0,
            hasLocalContainersOnDisk: hasLocalContainersOnDisk,
            failure: coreResourceFailure
        )
    }

    func onboardingState(libraryItemCount: Int) -> OnboardingState {
        return OnboardingState.deriveForColdStart(
            loading: coreResourceLoading,
            engines: detectedWineEngines.map(Self.onboardingCandidate),
            containerCount: prefixes.count,
            hasCachedSnapshot: hasCachedStartupSnapshot,
            libraryItemCount: libraryItemCount,
            hasLocalContainersOnDisk: hasLocalContainersOnDisk,
            failure: coreResourceFailure
        )
    }

    func hasManagedContainersOnDisk() -> Bool {
        hasLocalContainersOnDisk
    }

    nonisolated static func checkManagedContainersOnDisk(prefixesRoot: URL) -> Bool {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: prefixesRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        return entries.contains { url in
            fm.fileExists(atPath: url.appendingPathComponent("drive_c").path)
                || fm.fileExists(atPath: url.appendingPathComponent("system.reg").path)
        }
    }

    func refreshHasLocalContainersOnDisk() async {
        let root = defaultPrefixesRoot
        let found = await Task.detached(priority: .utility) {
            Self.checkManagedContainersOnDisk(prefixesRoot: root)
        }.value
        if hasLocalContainersOnDisk != found {
            hasLocalContainersOnDisk = found
        }
    }

    func setHasLocalContainersOnDisk(_ value: Bool) {
        if hasLocalContainersOnDisk != value {
            hasLocalContainersOnDisk = value
        }
    }

    func applyItemHealthUpdate(
        issues: [UUID: LibraryItemIssue],
        checkedKeys: [UUID: String],
        replaceAll: Bool
    ) {
        if replaceAll {
            itemHealthCheckedKeys = checkedKeys
            if itemHealthIssues != issues {
                itemHealthIssues = issues
            }
            return
        }
        var updated = itemHealthIssues
        for (id, key) in checkedKeys {
            itemHealthCheckedKeys[id] = key
            if let issue = issues[id] {
                updated[id] = issue
            } else {
                updated.removeValue(forKey: id)
            }
        }
        if itemHealthIssues != updated {
            itemHealthIssues = updated
        }
    }

    var installedLayerKinds: Set<String> {
        var set = Set(graphicsLayers.filter(\.installed).map(\.kind))
        if !resolvedRuntimePath.isEmpty {
            set.insert("d3dmetal")
        }
        if nvkInspection.isUsableForLaunch {
            set.insert(GraphicsBackendKind.nvidiaNVK.rawValue)
        } else {
            set.remove(GraphicsBackendKind.nvidiaNVK.rawValue)
        }
        return set
    }

    var isAccelVKInstalled: Bool {
        graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })?.installed == true
    }

    var isNVIDIANVKReady: Bool {
        nvkInspection.isUsableForLaunch
    }

    var isAccelVKStackComplete: Bool {
        let required: [ManagedLayerKind] = [.accelvk, .vkd3dProton, .dxvkUpstream]
        return required.allSatisfy { kind in
            graphicsLayers.first(where: { $0.kind == kind.rawValue })?.installed == true
        }
    }

    var isD3DMetalAvailable: Bool {
        if !resolvedRuntimePath.isEmpty { return true }
        return graphicsLayers.first(where: { $0.kind == ManagedLayerKind.d3dmetal.rawValue })?.installed == true
    }

    func recommendedDefaultBackend(isElectron: Bool = false) -> GraphicsBackend {
        let kind = LayerCatalog.defaultGraphicsBackend(
            hasAMDRDNA: rdnaDetection.isAMDRDNA,
            accelVKInstalled: isAccelVKInstalled,
            d3dMetalAvailable: isD3DMetalAvailable,
            isElectron: isElectron,
            hasNVIDIAGPU: nvidiaDetection.hasNVIDIAGPU,
            nvidiaNVKReady: isNVIDIANVKReady,
            preferredDiscreteVendor: preferredDiscreteGPUVendor
        )
        return GraphicsBackend(rawValue: kind.rawValue) ?? .wineNative
    }

    var containerRecords: [ContainerRecord] {
        let defaultBackend = LayerCatalog.defaultGraphicsBackend(
            hasAMDRDNA: rdnaDetection.isAMDRDNA,
            accelVKInstalled: isAccelVKInstalled,
            d3dMetalAvailable: isD3DMetalAvailable,
            isElectron: false,
            hasNVIDIAGPU: nvidiaDetection.hasNVIDIAGPU,
            nvidiaNVKReady: isNVIDIANVKReady,
            preferredDiscreteVendor: preferredDiscreteGPUVendor
        )
        return prefixes.map {
            ContainerRecord(
                id: .wine($0.path),
                name: $0.name,
                path: $0.path,
                kind: .wine,
                ready: $0.initialized,
                backend: $0.preferredGraphicsBackend ?? defaultBackend
            )
        }
    }

    var steamProductItem: LibraryItem? {
        guard steamStatus?.installed == true else { return nil }
        let root = steamStatus?.steamRoot ?? ""
        let container = ContainerID.wine(managedSteamPrefixURL.path).rawValue
        let base = LibraryItem(
            id: Self.steamClientItemID,
            title: "Steam",
            provider: .steam,
            productID: ProductID.steamClient,
            productKind: .launcher,
            containerID: container,
            category: .game,
            exePath: root.isEmpty ? managedSteamPrefixURL.path : root,
            workingDir: root,
            arguments: "",
            iconPath: "",
            wineRoot: "",
            winePrefix: managedSteamPrefixURL.path,
            graphicsBackend: recommendedDefaultBackend(isElectron: false),
            customEnv: [
                "VULMET_CEF_MODE": steamMode.rawValue,
                "VULMET_PROVIDER": ProductProvider.steam.rawValue,
            ]
        )
        return applySteamClientConfig(to: base)
    }

    func backendResolution(for item: LibraryItem) -> BackendResolution {
        BackendCompatibility.resolve(
            containerKind: .wine,
            requested: item.graphicsBackend.rawValue,
            installedLayers: installedLayerKinds,
            d3dMetalAvailable: isD3DMetalAvailable
        )
    }

    func finishOperation(
        id: UUID,
        phase: String? = nil,
        detail: String? = nil,
        dismissImmediately: Bool = false,
        autoDismissDelay: Double = 3.0
    ) {
        cancelledOperationIDs.remove(id)
        operations.complete(id: id, phase: phase, detail: detail)
        autoDismissTasks[id]?.cancel()
        autoDismissTasks.removeValue(forKey: id)
        if dismissImmediately {
            operations.dismiss(id: id)
            return
        }
        autoDismissTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(autoDismissDelay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if let op = self.operations.operations.first(where: { $0.id == id }),
               op.status == .completed {
                self.operations.dismiss(id: id)
            }
            self.autoDismissTasks.removeValue(forKey: id)
        }
    }

    func completeOperationWithAutoDismiss(id: UUID, delaySeconds: Double = 3.0) {
        finishOperation(id: id, autoDismissDelay: delaySeconds)
    }

    var vulmetSupportDir: URL {
        VulmetPaths.supportDirectory()
    }

    var defaultPrefixesRoot: URL {
        vulmetSupportDir.appendingPathComponent("Prefixes", isDirectory: true)
    }

    var defaultEnginesRoot: URL {
        vulmetSupportDir.appendingPathComponent("Engines", isDirectory: true)
    }

    var defaultLayersRoot: URL {
        vulmetSupportDir.appendingPathComponent("Layers", isDirectory: true)
    }

    private static let managedSteamPrefixDefaultsKey = VulmetDefaults.Keys.managedSteamPrefixPath

    var managedSteamPrefixURL: URL {
        if let saved = VulmetDefaults.string(
            forKey: Self.managedSteamPrefixDefaultsKey,
            legacyKey: VulmetDefaults.Keys.legacyManagedSteamPrefixPath
        )?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty,
           !LegacyCrossOverMigration.isProtectedCrossOverPath(saved) {
            return URL(fileURLWithPath: saved, isDirectory: true).standardizedFileURL
        }
        return defaultPrefixesRoot.appendingPathComponent("Steam", isDirectory: true)
    }

    func setManagedSteamPrefixPath(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let std = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.path
        UserDefaults.standard.set(std, forKey: Self.managedSteamPrefixDefaultsKey)
    }

    init() {
        self.prefixesDir = defaultPrefixesRoot.path
        self.layersDir = defaultLayersRoot.path
        operationsActiveCancellable = operations.$operations
            .sink { [weak self] ops in
                guard let self else { return }
                let active = ops.contains(where: { $0.status == .running })
                if self.hasActiveOperation != active {
                    self.hasActiveOperation = active
                }
                self.pruneCancelledOperationIDs(for: ops)
            }
        SteamLifecycleGuard.shared.configureShutdownHandler { [weak self] prefixPath, wineRoot in
            guard let self else { return }
            _ = await self.gracefulShutdownSteam(prefixPath: prefixPath, wineRoot: wineRoot)
        }
        hydrateFromStartupSnapshot()

        let supportDir = vulmetSupportDir
        let prefixesRoot = defaultPrefixesRoot
        let bundleResourceURL = Bundle.main.resourceURL
        let bundleURL = Bundle.main.bundleURL
        let cwdPath = FileManager.default.currentDirectoryPath
        Task { @MainActor [weak self] in
            let startupProbe = await Task.detached(priority: .utility) {
                let discovered = Self.discoverPathsSync(
                    supportDir: supportDir,
                    bundleResourceURL: bundleResourceURL,
                    bundleURL: bundleURL,
                    currentDirectoryPath: cwdPath
                )
                let hasLocal = Self.checkManagedContainersOnDisk(prefixesRoot: prefixesRoot)
                let rdna = HardwareProbe.detectAMDRDNAViaIOKit()
                let hwReport = HardwareProbe.probeSystem()
                let nvidia = hwReport.nvidia
                let preferredVendor = HardwareProbe.preferredDiscreteGPUVendor(
                    gpus: hwReport.gpus,
                    rdna: rdna,
                    nvidia: nvidia
                )
                let managedNVKRoot = supportDir
                    .appendingPathComponent("Layers", isDirectory: true)
                    .appendingPathComponent(NVIDIANVKPaths.managedLayerFolderName, isDirectory: true)
                let nvk = NVIDIANVKProviderInspector.inspect(
                    managedLayerRoot: managedNVKRoot,
                    driverDetection: nvidia
                )
                let hosts = SteamCompat.inspectHostsFile()
                return (discovered, hasLocal, rdna, nvidia, nvk, preferredVendor, hosts)
            }.value
            guard let self else { return }
            if self.resolvedRuntimePath.isEmpty {
                self.resolvedRuntimePath = startupProbe.0.runtimePath
            }
            if self.defaultWineEngineRoot == nil {
                self.defaultWineEngineRoot = startupProbe.0.defaultWineEngineRoot
            }
            self.hasLocalContainersOnDisk = startupProbe.1 || !self.prefixes.isEmpty
            self.rdnaDetection = startupProbe.2
            self.nvidiaDetection = startupProbe.3
            self.nvkInspection = startupProbe.4
            self.preferredDiscreteGPUVendor = startupProbe.5
            self.steamHostsStatus = startupProbe.6
        }
    }

    func navigateToEngines() {
        requestedSettingsSection = .engines
        requestedTab = .settings
    }

    func navigateToPrefixes() {
        requestedTab = .containers
    }

    func navigateToLayers() {
        requestedSettingsSection = .layers
        requestedTab = .settings
    }


    func handleIncomingURLs(_ urls: [URL]) {
        let valid = urls.filter { WineCommandInvocation.isSupportedIncomingURL($0) }
        if !valid.isEmpty {
            pendingIncomingURLs.append(contentsOf: valid)
            presentNextIncomingURLIfIdle()
        }
    }

    func presentNextIncomingURLIfIdle() {
        guard pendingIncomingFileRequest == nil,
              pendingIncomingFolderURL == nil,
              pendingInstallRequest == nil,
              let next = pendingIncomingURLs.first else {
            return
        }
        pendingIncomingURLs.removeFirst()
        routeIncomingURL(next, preselectedPrefixPath: nil)
    }

    func routeIncomingURL(_ url: URL, preselectedPrefixPath: String? = nil) {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            pendingIncomingFolderURL = url
            return
        }
        if let kind = WindowsExecutableKind.classify(path: url.path) {
            pendingIncomingFileRequest = IncomingFileRequest(
                fileURL: url,
                kind: kind,
                preselectedPrefixPath: preselectedPrefixPath
            )
        }
    }

    func presentRunCommand(initialFileURL: URL? = nil, preselectedPrefixPath: String? = nil) {
        pendingRunCommandRequest = RunCommandRequest(
            initialFileURL: initialFileURL,
            preselectedPrefixPath: preselectedPrefixPath
        )
    }

    func presentInstallExecutable(initialURL: URL? = nil, preselectedPrefixPath: String? = nil) {
        pendingInstallRequest = InstallExecutableRequest(
            initialURL: initialURL,
            preselectedPrefixPath: preselectedPrefixPath
        )
    }


    // MARK: - Startup Snapshot (Stale-While-Revalidate) & Concurrent Refresh

    struct VulmetStartupSnapshot: Codable {
        let enginesResponse: WineEnginesResponse?
        let prefixesDir: String
        let prefixes: [PrefixSummary]
        let layersDir: String
        let graphicsLayers: [GraphicsLayerStatus]
        let doctorResponse: DoctorResponse?
        let cacheResponse: CacheStatusResponse?
        let steamStatus: SteamStatus?

        enum CodingKeys: String, CodingKey {
            case enginesResponse
            case bottlesResponse
            case prefixesDir
            case prefixes
            case layersDir
            case graphicsLayers
            case doctorResponse
            case cacheResponse
            case steamStatus
        }

        init(
            enginesResponse: WineEnginesResponse?,
            prefixesDir: String,
            prefixes: [PrefixSummary],
            layersDir: String,
            graphicsLayers: [GraphicsLayerStatus],
            doctorResponse: DoctorResponse?,
            cacheResponse: CacheStatusResponse?,
            steamStatus: SteamStatus?
        ) {
            self.enginesResponse = enginesResponse
            self.prefixesDir = prefixesDir
            self.prefixes = prefixes
            self.layersDir = layersDir
            self.graphicsLayers = graphicsLayers
            self.doctorResponse = doctorResponse
            self.cacheResponse = cacheResponse
            self.steamStatus = steamStatus
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let modern = try c.decodeIfPresent(WineEnginesResponse.self, forKey: .enginesResponse) {
                enginesResponse = modern
            } else {
                // Tolerate legacy `ui-snapshot-v1.json` payloads that stored `bottlesResponse`
                enginesResponse = try c.decodeIfPresent(WineEnginesResponse.self, forKey: .bottlesResponse)
            }
            prefixesDir = try c.decodeIfPresent(String.self, forKey: .prefixesDir) ?? ""
            prefixes = try c.decodeIfPresent([PrefixSummary].self, forKey: .prefixes) ?? []
            layersDir = try c.decodeIfPresent(String.self, forKey: .layersDir) ?? ""
            graphicsLayers = try c.decodeIfPresent([GraphicsLayerStatus].self, forKey: .graphicsLayers) ?? []
            doctorResponse = try c.decodeIfPresent(DoctorResponse.self, forKey: .doctorResponse)
            cacheResponse = try c.decodeIfPresent(CacheStatusResponse.self, forKey: .cacheResponse)
            steamStatus = try c.decodeIfPresent(SteamStatus.self, forKey: .steamStatus)
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeIfPresent(enginesResponse, forKey: .enginesResponse)
            try c.encode(prefixesDir, forKey: .prefixesDir)
            try c.encode(prefixes, forKey: .prefixes)
            try c.encode(layersDir, forKey: .layersDir)
            try c.encode(graphicsLayers, forKey: .graphicsLayers)
            try c.encodeIfPresent(doctorResponse, forKey: .doctorResponse)
            try c.encodeIfPresent(cacheResponse, forKey: .cacheResponse)
            try c.encodeIfPresent(steamStatus, forKey: .steamStatus)
        }
    }

    var startupSnapshotURL: URL {
        vulmetSupportDir.appendingPathComponent("ui-snapshot-v1.json")
    }

    func hydrateFromStartupSnapshot() {
        guard let snap = StartupSnapshotStore.load(VulmetStartupSnapshot.self, from: startupSnapshotURL) else {
            return
        }
        hasCachedStartupSnapshot = true
        if let engines = snap.enginesResponse {
            enginesResponse = engines
            enginesState = .ready(engines)
        }
        if !snap.prefixesDir.isEmpty {
            prefixesDir = snap.prefixesDir
        }
        if !snap.prefixes.isEmpty {
            prefixes = snap.prefixes
            prefixesState = .ready(snap.prefixes)
            hasLocalContainersOnDisk = true
            if selectedPrefixPath.isEmpty, let first = snap.prefixes.first {
                selectedPrefixPath = first.path
            }
        }
        if !snap.layersDir.isEmpty {
            layersDir = snap.layersDir
        }
        if !snap.graphicsLayers.isEmpty {
            graphicsLayers = snap.graphicsLayers
            layersState = .ready(snap.graphicsLayers)
        }
        if let doctor = snap.doctorResponse {
            doctorResponse = doctor
            doctorState = .ready(doctor)
        }
        if let cache = snap.cacheResponse {
            cacheResponse = cache
            cacheState = .ready(cache)
        }
        if let steam = snap.steamStatus {
            steamStatus = steam
            steamState = .ready(steam)
        }
    }

    func saveStartupSnapshot() {
        let snapshot = VulmetStartupSnapshot(
            enginesResponse: enginesResponse,
            prefixesDir: prefixesDir,
            prefixes: prefixes,
            layersDir: layersDir,
            graphicsLayers: graphicsLayers,
            doctorResponse: doctorResponse,
            cacheResponse: cacheResponse,
            steamStatus: steamStatus
        )
        let targetURL = startupSnapshotURL
        Task.detached(priority: .utility) {
            StartupSnapshotStore.save(snapshot, to: targetURL)
        }
    }

    func refreshAll(extraPrefixes: [String] = []) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastError = nil
        await discoverPathsAsync()
        let supportDir = vulmetSupportDir
        let prevLatestNVKTag = nvkInspection.latestUpstreamTag
        let hwProbe = await Task.detached(priority: .utility) {
            let report = HardwareProbe.probeSystem()
            let preferredVendor = HardwareProbe.preferredDiscreteGPUVendor(
                gpus: report.gpus,
                rdna: report.rdna,
                nvidia: report.nvidia
            )
            let managedNVKRoot = supportDir
                .appendingPathComponent("Layers", isDirectory: true)
                .appendingPathComponent(NVIDIANVKPaths.managedLayerFolderName, isDirectory: true)
            let nvk = NVIDIANVKProviderInspector.inspect(
                managedLayerRoot: managedNVKRoot,
                driverDetection: report.nvidia,
                latestUpstreamTag: prevLatestNVKTag
            )
            return (report.rdna, report.nvidia, nvk, preferredVendor)
        }.value
        rdnaDetection = hwProbe.0
        nvidiaDetection = hwProbe.1
        nvkInspection = hwProbe.2
        preferredDiscreteGPUVendor = hwProbe.3
        steamHostsStatus = await Task.detached(priority: .utility) {
            SteamCompat.inspectHostsFile()
        }.value

        if enginesResponse == nil { enginesState = .loading }
        if !prefixesState.isReady { prefixesState = .loading }
        if !layersState.isReady { layersState = .loading }
        if doctorResponse == nil { doctorState = .loading }
        if cacheResponse == nil { cacheState = .loading }
        if steamStatus == nil { steamState = .loading }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.refreshLayers() }
            group.addTask { await self.refreshEngines() }
            group.addTask { await self.refreshPrefixes(extraPrefixes: extraPrefixes) }
            group.addTask { await self.refreshDoctor() }
            group.addTask { await self.refreshCache() }
            group.addTask { await self.refreshSteamStatus() }
            group.addTask { await self.refreshContainerTemplates() }
        }
        saveStartupSnapshot()
    }

    func listSaveDirectoriesAsync(for item: LibraryItem) async -> [ContainerSaveDirectory] {
        let root = item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return [] }
        return await Task.detached(priority: .utility) {
            ContainerSaveDirectoryLocator.listSaveDirectories(forContainerRoot: root)
        }.value
    }

    func openSaveDirectoryAsync(_ kind: ContainerSaveDirectoryKind, for item: LibraryItem) {
        let root = item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return }
        Task { @MainActor in
            let bestPath = await Task.detached(priority: .userInitiated) {
                let dirs = ContainerSaveDirectoryLocator.listSaveDirectories(forContainerRoot: root)
                if let match = dirs.first(where: { $0.kind == kind }) {
                    return ContainerSaveDirectoryLocator.bestOpenablePath(for: match, containerRoot: root)
                }
                return root
            }.value
            NSWorkspace.shared.open(URL(fileURLWithPath: bestPath, isDirectory: true))
        }
    }

    func openSaveDirectoryAsync(_ directory: ContainerSaveDirectory, for item: LibraryItem) {
        let root = item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return }
        Task { @MainActor in
            let bestPath = await Task.detached(priority: .userInitiated) {
                ContainerSaveDirectoryLocator.bestOpenablePath(for: directory, containerRoot: root)
            }.value
            NSWorkspace.shared.open(URL(fileURLWithPath: bestPath, isDirectory: true))
        }
    }
}
