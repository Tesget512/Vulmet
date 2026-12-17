import AppKit
import Foundation
import VulmetKit

// MARK: - System, Engine, Layer & Cache Domain Service
/// Runtime discovery, hardware/audio doctor probes, Wine engine catalog installs, and shader cache ops.

enum BackendRefreshDomain: Hashable, Sendable {
    case discoverPaths
    case doctor
    case prefixAudioHealth
    case win64Probe
    case cache
    case layers
    case engines
    case prefixes
    case containerTemplates
    case gcenxReleases
}

/// Lightweight per-`BackendService` refresh & single-flight task coordinator stored weakly via
/// `NSMapTable`, keeping generation guards and cancellation out of `BackendService`'s stored layout.
@MainActor
final class BackendRefreshCoordinator {
    private static let registry = NSMapTable<AnyObject, BackendRefreshCoordinator>.weakToStrongObjects()

    private var tracker = AsyncGenerationTracker<BackendRefreshDomain>()
    private var singleFlightTasks: [BackendRefreshDomain: Task<Void, Never>] = [:]

    static func forService(_ service: BackendService) -> BackendRefreshCoordinator {
        if let existing = registry.object(forKey: service) {
            return existing
        }
        let created = BackendRefreshCoordinator()
        registry.setObject(created, forKey: service)
        return created
    }

    @discardableResult
    func begin(_ domain: BackendRefreshDomain) -> UInt64 {
        tracker.begin(domain)
    }

    func isLatest(_ token: UInt64, for domain: BackendRefreshDomain) -> Bool {
        tracker.isLatest(token, for: domain)
    }

    @discardableResult
    func invalidate(_ domain: BackendRefreshDomain) -> UInt64 {
        cancelTask(for: domain)
        return tracker.invalidate(domain)
    }

    func replaceTask(_ task: Task<Void, Never>?, for domain: BackendRefreshDomain) {
        singleFlightTasks[domain]?.cancel()
        singleFlightTasks[domain] = task
    }

    func clearTaskIfLatest(_ token: UInt64, for domain: BackendRefreshDomain) {
        if tracker.isLatest(token, for: domain) {
            singleFlightTasks[domain] = nil
        }
    }

    func cancelTask(for domain: BackendRefreshDomain) {
        singleFlightTasks.removeValue(forKey: domain)?.cancel()
    }
}

@MainActor
extension BackendService {
    var refreshCoordinator: BackendRefreshCoordinator {
        BackendRefreshCoordinator.forService(self)
    }

    func isLayerInstalled(_ backend: GraphicsBackend) -> Bool {
        switch backend {
        case .wineNative:
            return true
        case .accelvk:
            return graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })?.installed == true
        case .nvidiaNVK:
            return isNVIDIANVKReady
        case .d3dmetal:
            if let entry = graphicsLayers.first(where: { $0.kind == "d3dmetal" }) {
                return entry.installed
            }
            return !resolvedRuntimePath.isEmpty
        case .dxvk, .dxmt:
            return graphicsLayers.first(where: { $0.kind == backend.rawValue })?.installed ?? false
        }
    }

    func isValidRuntimeDir(_ path: String) -> Bool {
        Self.isValidRuntimeDirSync(path)
    }

    nonisolated static func isValidRuntimeDirSync(_ path: String) -> Bool {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: path)
        return fm.fileExists(atPath: dir.appendingPathComponent("x86_64-windows/d3d12.dll").path)
            && fm.fileExists(atPath: dir.appendingPathComponent("x86_64-unix/winemetal.so").path)
    }

    nonisolated static func discoverPathsSync(
        supportDir: URL,
        bundleResourceURL: URL?,
        bundleURL: URL,
        currentDirectoryPath: String
    ) -> (runtimePath: String, defaultWineEngineRoot: String?) {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        var runtimeCandidates: [String] = []

        // Legacy compatibility: `VULMET_RUNTIME_DIR` takes precedence; `PORT86_RUNTIME_DIR` and
        // `GPTK_X86_RUNTIME_DIR` remain read-only fallbacks for existing user shells and external `gptk-x86` setups.
        if let envRT = env["VULMET_RUNTIME_DIR"] ?? env["PORT86_RUNTIME_DIR"] ?? env["GPTK_X86_RUNTIME_DIR"], !envRT.isEmpty {
            runtimeCandidates.append(envRT)
        }

        if let resURL = bundleResourceURL {
            runtimeCandidates.append(resURL.appendingPathComponent("runtime").path)
            runtimeCandidates.append(resURL.appendingPathComponent("lib").path)
        }

        if let appSupport {
            // Legacy compatibility: also check historical `Port86` and `GPTK-x86` Application Support runtime folders.
            for folder in ["Vulmet", "Port86", "GPTK-x86"] {
                let base = appSupport.appendingPathComponent(folder)
                runtimeCandidates.append(base.appendingPathComponent("runtime").path)
                runtimeCandidates.append(base.appendingPathComponent("lib").path)
            }
        }

        var rootsToWalk = [URL(fileURLWithPath: currentDirectoryPath)]
        let bundleParent = bundleURL.deletingLastPathComponent()
        if bundleParent.path != currentDirectoryPath {
            rootsToWalk.append(bundleParent)
        }
        rootsToWalk.append(bundleParent.appendingPathComponent("../GPTK_For_x86").standardizedFileURL)
        rootsToWalk.append(URL(fileURLWithPath: currentDirectoryPath).appendingPathComponent("../GPTK_For_x86").standardizedFileURL)

        for startRoot in rootsToWalk {
            var cursor = startRoot
            for _ in 0..<8 {
                runtimeCandidates.append(cursor.appendingPathComponent("build/runtime").path)
                runtimeCandidates.append(cursor.appendingPathComponent("build/dist/D3DMetal-x86-latest/lib").path)
                runtimeCandidates.append(cursor.appendingPathComponent("build/install-x86").path)
                let sibling = cursor.appendingPathComponent("GPTK_For_x86", isDirectory: true)
                runtimeCandidates.append(sibling.appendingPathComponent("build/runtime").path)
                runtimeCandidates.append(sibling.appendingPathComponent("build/dist/D3DMetal-x86-latest/lib").path)
                runtimeCandidates.append(sibling.appendingPathComponent("build/install-x86").path)
                cursor.deleteLastPathComponent()
            }
        }

        let foundRuntime = runtimeCandidates.first(where: { isValidRuntimeDirSync($0) }) ?? ""
        let savedDefault = DefaultEngineConfigStore.readDefaultWineRoot(supportDir: supportDir)
        return (foundRuntime, savedDefault)
    }

    func discoverPaths() {
        refreshCoordinator.invalidate(.discoverPaths)
        let discovered = Self.discoverPathsSync(
            supportDir: vulmetSupportDir,
            bundleResourceURL: Bundle.main.resourceURL,
            bundleURL: Bundle.main.bundleURL,
            currentDirectoryPath: FileManager.default.currentDirectoryPath
        )
        resolvedRuntimePath = discovered.runtimePath
        defaultWineEngineRoot = discovered.defaultWineEngineRoot
    }

    func discoverPathsAsync() async {
        let generation = refreshCoordinator.begin(.discoverPaths)
        let supportDir = vulmetSupportDir
        let bundleResourceURL = Bundle.main.resourceURL
        let bundleURL = Bundle.main.bundleURL
        let cwdPath = FileManager.default.currentDirectoryPath
        let discovered = await Task.detached(priority: .utility) {
            Self.discoverPathsSync(
                supportDir: supportDir,
                bundleResourceURL: bundleResourceURL,
                bundleURL: bundleURL,
                currentDirectoryPath: cwdPath
            )
        }.value
        guard refreshCoordinator.isLatest(generation, for: .discoverPaths) else { return }
        resolvedRuntimePath = discovered.runtimePath
        defaultWineEngineRoot = discovered.defaultWineEngineRoot
    }


    func refreshDoctor() async {
        let generation = refreshCoordinator.begin(.doctor)
        let supportDir = vulmetSupportDir
        let runtimePath = resolvedRuntimePath
        let report = await Task.detached(priority: .utility) {
            let engines = Self.scanWineEnginesNative(supportDir: supportDir)
            let layers = Self.scanGraphicsLayersNative(supportDir: supportDir, resolvedRuntimePath: runtimePath)
            let doc = Self.buildDoctorResponseNative(
                supportDir: supportDir,
                resolvedRuntimePath: runtimePath,
                layers: layers,
                engines: engines
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let raw = (try? encoder.encode(doc)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return (doc, raw)
        }.value
        guard refreshCoordinator.isLatest(generation, for: .doctor) else { return }
        doctorResponse = report.0
        rawDoctorJSON = report.1
        doctorState = .ready(report.0)
        if win64ProbePrefixPath.isEmpty {
            win64ProbePrefixPath = selectedPrefixPath.isEmpty ? (prefixes.first?.path ?? "") : selectedPrefixPath
        }
        if !win64ProbePrefixPath.isEmpty {
            refreshPrefixAudioHealth(prefixPath: win64ProbePrefixPath)
        }
    }

    func refreshPrefixAudioHealth(prefixPath: String) {
        let coordinator = refreshCoordinator
        let target = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            coordinator.invalidate(.prefixAudioHealth)
            _ = PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &prefixAudioHealth, next: nil)
            return
        }
        let generation = coordinator.begin(.prefixAudioHealth)
        let task = Task { @MainActor [weak self] in
            let health = await Task.detached(priority: .utility) {
                PrefixAudioHealthInspector.inspect(prefixPath: target)
            }.value
            guard let self, !Task.isCancelled else { return }
            guard self.refreshCoordinator.isLatest(generation, for: .prefixAudioHealth) else { return }
            _ = PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &self.prefixAudioHealth, next: health)
            self.refreshCoordinator.clearTaskIfLatest(generation, for: .prefixAudioHealth)
        }
        coordinator.replaceTask(task, for: .prefixAudioHealth)
    }

    func repairPrefixAudio(prefixPath: String) async {
        let target = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        let audioGeneration = refreshCoordinator.invalidate(.prefixAudioHealth)
        audioRepairStatusMessage = nil
        let result: Result<(PrefixAudioRepairResult, PrefixAudioHealth), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let repaired = try PrefixAudioHealthInspector.repair(prefixPath: target)
                let updated = PrefixAudioHealthInspector.inspect(prefixPath: target)
                return .success((repaired, updated))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let (repaired, updated)):
            if refreshCoordinator.isLatest(audioGeneration, for: .prefixAudioHealth) {
                _ = PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &prefixAudioHealth, next: updated)
            }
            if repaired.didChange {
                audioRepairStatusMessage = "已清理 \(repaired.removedOverrides.count) 条异常 FAudio/XAudio2 原生覆写\(repaired.resetAudioDriverKey ? "并恢复 CoreAudio 音频驱动" : "")，Wine 内置 XAudio2/CoreAudio 已恢复。"
            } else {
                audioRepairStatusMessage = "容器音频注册表正常，无需修改。"
            }
        case .failure(let err):
            audioRepairStatusMessage = "修复失败：\(err.localizedDescription)"
        }
    }

    func runWin64GraphicsProbe(prefixPath: String? = nil, backend: GraphicsBackend? = nil) async {
        guard !isRunningWin64Probe else { return }
        let targetPrefix = (prefixPath ?? win64ProbePrefixPath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetPrefix.isEmpty, FileManager.default.fileExists(atPath: targetPrefix) else {
            win64ProbeError = "请先选择一个有效的 Wine 容器目录。"
            return
        }
        let chosenBackend = backend ?? win64ProbeBackend
        win64ProbePrefixPath = targetPrefix
        win64ProbeBackend = chosenBackend
        isRunningWin64Probe = true
        win64ProbeError = nil
        audioRepairStatusMessage = nil

        let engineLookup: (resolution: EngineResolution, engine: WineEngineInfo?)
        if let prefix = prefixSummary(forPath: targetPrefix) {
            engineLookup = resolveEffectiveEngine(for: prefix)
        } else {
            let fallbackRoot = preferredWineRoot
            engineLookup = (
                EngineResolution(wineRoot: fallbackRoot, source: .globalDefault),
                resolveWineEngine(forRoot: fallbackRoot)
            )
        }
        guard let baseEngine = engineLookup.engine else {
            isRunningWin64Probe = false
            win64ProbeError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return
        }

        let backendKind = GraphicsBackendKind(rawValue: chosenBackend.rawValue) ?? .wine
        let accelVKDir = installedLayerPath(for: .accelvk)
        let capturedNVKInspection = nvkInspection
        if backendKind == .accelvk && (accelVKDir?.isEmpty ?? true) {
            isRunningWin64Probe = false
            win64ProbeError = "尚未安装 AccelVK，请先在「设置 → 图形转译层」安装 AccelVK。"
            return
        }
        if backendKind == .nvidiaNVK && !capturedNVKInspection.isUsableForLaunch {
            isRunningWin64Probe = false
            win64ProbeError = "NVIDIA NVK 尚未就绪（需要有效 Provider 且已加载 NVAccel/NVRM 驱动）。"
            return
        }
        let probeGeneration = refreshCoordinator.begin(.win64Probe)
        let audioGeneration = refreshCoordinator.invalidate(.prefixAudioHealth)

        let supportDir = vulmetSupportDir
        let bundleResURL = Bundle.main.resourceURL
        let vkd3dDir = installedLayerPath(for: .vkd3dProton)
        let dxvkUpstreamDir = installedLayerPath(for: .dxvkUpstream)
        let accelVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })?.version
        let vkd3dVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.vkd3dProton.rawValue })?.version
        let dxvkVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.dxvkUpstream.rawValue })?.version
        let d3dMetalRT = resolvedRuntimePath

        let outcome: Result<(Win64GraphicsProbeParsedOutput, PrefixAudioHealth), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let probeExePath = try GraphicsProbeLocator.locate(
                    supportDir: supportDir,
                    bundleResourceURL: bundleResURL
                )
                let baseWineserverPath = URL(fileURLWithPath: baseEngine.wineRoot, isDirectory: true)
                    .appendingPathComponent("bin/wineserver").path

                var launchWineRoot = baseEngine.wineRoot
                var launchFWDir = baseEngine.frameworksDir
                var launchWineBin = baseEngine.runner

                if backendKind == .wine, let fwDir = baseEngine.frameworksDir, !fwDir.isEmpty {
                    let cacheBase = supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
                    if let cleanFW = try? IsolatedAccelVKRuntimeBuilder.prepareMoltenVKFreeFrameworks(
                        sourceFrameworksDir: fwDir,
                        cacheBaseDir: cacheBase
                    ) {
                        launchFWDir = cleanFW
                    }
                }

                if backendKind == .accelvk, let accelDir = accelVKDir {
                    if NVIDIANVKPrefixDeployment.hasActiveDeployment(at: targetPrefix) {
                        _ = try Self.restoreNVKPrefixSync(
                            prefixPath: targetPrefix,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                    }
                    var effectiveVKD3DDir = vkd3dDir
                    var effectiveVKD3DVer = vkd3dVer
                    if let patchedVKD3D = Self.ensurePatchedVKD3DProtonLayerSync(
                        supportDir: supportDir,
                        bundleResourceURL: bundleResURL,
                        currentDir: vkd3dDir,
                        currentVersion: vkd3dVer
                    ) {
                        effectiveVKD3DDir = patchedVKD3D.path
                        effectiveVKD3DVer = patchedVKD3D.version
                    }
                    let syncCheck = AccelVKDeploymentSyncPolicy.evaluate(
                        prefixPath: targetPrefix,
                        installedAccelVKVersion: accelVer,
                        installedVKD3DVersion: effectiveVKD3DVer,
                        installedDXVKVersion: dxvkVer,
                        vkd3dDir: effectiveVKD3DDir,
                        dxvkDir: dxvkUpstreamDir,
                        requireManifest: true,
                        verifyRegistryOverrides: true
                    )
                    if syncCheck.needsRedeploy, (effectiveVKD3DDir != nil || dxvkUpstreamDir != nil) {
                        _ = try Self.deployAccelVKDLLsSync(
                            prefixPath: targetPrefix,
                            vkd3dDir: effectiveVKD3DDir,
                            dxvkDir: dxvkUpstreamDir,
                            accelvkVersion: accelVer,
                            vkd3dVersion: effectiveVKD3DVer,
                            dxvkVersion: dxvkVer,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                    }
                    let isolated = try Self.prepareIsolatedAccelVKRuntimeSync(
                        engine: baseEngine,
                        accelVKDir: accelDir,
                        supportDir: supportDir
                    )
                    launchWineRoot = isolated.wineRoot
                    launchFWDir = isolated.frameworksDir
                    launchWineBin = isolated.wineBinary
                } else if AccelVKPrefixDeployment.hasActiveDeployment(at: targetPrefix) {
                    if WineRegistryCommandRunner.isPrefixOnline(targetPrefix) {
                        if backendKind == .d3dmetal || backendKind == .nvidiaNVK {
                            throw NSError(
                                domain: "VulmetProbe",
                                code: 2,
                                userInfo: [
                                    NSLocalizedDescriptionKey: "目标容器存在活跃 AccelVK 进程，请先停止后再运行 \(backendKind.rawValue) 探针。"
                                ]
                            )
                        }
                    } else {
                        _ = try Self.restoreAccelVKPrefixSync(
                            prefixPath: targetPrefix,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                    }
                }

                if backendKind == .nvidiaNVK, let nvkRoot = capturedNVKInspection.rootPath {
                    _ = try Self.deployNVKDLLsSync(
                        prefixPath: targetPrefix,
                        providerRoot: nvkRoot,
                        enableD3D12: capturedNVKInspection.supportsD3D12,
                        enableDLSS: false,
                        wineBinaryPath: baseEngine.runner,
                        wineserverPath: baseWineserverPath,
                        frameworksDir: baseEngine.frameworksDir
                    )
                    let isolatedNVK = try Self.prepareIsolatedNVKRuntimeSync(
                        engine: baseEngine,
                        nvkProviderDir: nvkRoot,
                        supportDir: supportDir
                    )
                    launchWineRoot = isolatedNVK.wineRoot
                    launchFWDir = isolatedNVK.frameworksDir
                    launchWineBin = isolatedNVK.wineBinary
                } else if backendKind != .nvidiaNVK && NVIDIANVKPrefixDeployment.hasActiveDeployment(at: targetPrefix) {
                    if !WineRegistryCommandRunner.isPrefixOnline(targetPrefix) {
                        _ = try Self.restoreNVKPrefixSync(
                            prefixPath: targetPrefix,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                    }
                }

                let mesaCache = backendKind == .nvidiaNVK
                    ? ShaderCacheManager.defaultNVKMesaCacheRoot()
                    : ShaderCacheManager.defaultMesaCacheRoot()
                let vkd3dCache = backendKind == .nvidiaNVK
                    ? ShaderCacheManager.defaultNVKVKD3DCacheRoot()
                    : ShaderCacheManager.defaultVKD3DCacheRoot()
                let built = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
                    backend: backendKind,
                    wineRoot: launchWineRoot,
                    frameworksDir: launchFWDir,
                    prefixPath: targetPrefix,
                    accelVKDir: accelVKDir,
                    vkd3dCacheDir: vkd3dCache.path,
                    mesaShaderCacheDir: mesaCache.path,
                    d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
                    locale: "zh_CN.UTF-8",
                    userEnv: ["WINEDEBUG": "-all"],
                    baseEnv: ProcessInfo.processInfo.environment,
                    hudEnabled: false,
                    syncMode: .auto,
                    nvkProviderDir: backendKind == .nvidiaNVK ? capturedNVKInspection.rootPath : nil,
                    nvkSupportsD3D12: backendKind == .nvidiaNVK && capturedNVKInspection.supportsD3D12,
                    nvkSupportsDLSS: false,
                    nvkNativeHUDEnabled: false,
                    nvkDLSSEnabled: false,
                    nvkMacDrvInputShimEnabled: false
                ))

                let res = Self.runProcessSync(
                    executable: launchWineBin,
                    arguments: [probeExePath],
                    environment: built.env,
                    currentDirectory: URL(fileURLWithPath: probeExePath).deletingLastPathComponent().path
                )
                let parsed = try GraphicsProbeLocator.parseOutput(res.stdout)
                let audioHealth = PrefixAudioHealthInspector.inspect(prefixPath: targetPrefix)
                return .success((parsed, audioHealth))
            } catch {
                return .failure(error)
            }
        }.value

        guard refreshCoordinator.isLatest(probeGeneration, for: .win64Probe) else { return }
        isRunningWin64Probe = false
        switch outcome {
        case .success(let (parsed, audioHealth)):
            win64ProbeReport = parsed.report
            win64ProbeRawJSON = parsed.rawJSON
            win64ProbeSummary = parsed.summaryText
            if refreshCoordinator.isLatest(audioGeneration, for: .prefixAudioHealth) {
                _ = PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &prefixAudioHealth, next: audioHealth)
            }
            win64ProbeError = nil
        case .failure(let err):
            win64ProbeError = err.localizedDescription
            if refreshCoordinator.isLatest(audioGeneration, for: .prefixAudioHealth) {
                refreshPrefixAudioHealth(prefixPath: targetPrefix)
            }
        }
    }

    func refreshCache() async {
        let generation = refreshCoordinator.begin(.cache)
        let supportDir = vulmetSupportDir
        let knownPrefixes = prefixes.map(\.path)
        let native = await Task.detached(priority: .utility) {
            Self.scanShaderCacheNative(supportDir: supportDir, extraPrefixPaths: knownPrefixes)
        }.value
        guard refreshCoordinator.isLatest(generation, for: .cache) else { return }
        cacheResponse = native
        cacheState = .ready(native)
    }


    func fetchGcenxReleases() async {
        let generation = refreshCoordinator.begin(.gcenxReleases)
        isFetchingReleases = true
        defer {
            if refreshCoordinator.isLatest(generation, for: .gcenxReleases) {
                isFetchingReleases = false
            }
        }
        lastError = nil
        guard let url = URL(string: "https://api.github.com/repos/Gcenx/macOS_Wine_builds/releases?per_page=20") else { return }
        do {
            let preferredProxy = await resolvePreferredProxyAsync()
            let data = try await fetchDataWithProxyFallback(
                url: url,
                preferredProxy: preferredProxy,
                allowMetadataMirrorFallback: true
            )
            let decoded = try JSONDecoder().decode([GcenxRelease].self, from: data)
            guard refreshCoordinator.isLatest(generation, for: .gcenxReleases) else { return }
            gcenxReleases = decoded.map { rel in
                let filtered = rel.assets.filter { a in
                    WineEngineCapabilities.matchesGcenxAssetName(a.name)
                }
                return GcenxRelease(tagName: rel.tagName, name: rel.name, prerelease: rel.prerelease, publishedAt: rel.publishedAt, assets: filtered)
            }.filter { !$0.assets.isEmpty }
        } catch {
            guard refreshCoordinator.isLatest(generation, for: .gcenxReleases) else { return }
            lastError = "获取 Gcenx 发行版列表失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func downloadRecommendedWineEngine() async -> Bool {
        await downloadAndInstallWineCX(WineEngineCatalog.recommendedWineCX, setAsDefault: true)
    }

    @discardableResult
    func setDefaultWineEngine(_ engine: WineEngineInfo) async -> Bool {
        lastError = nil
        let supportDir = vulmetSupportDir
        let targetRoot = engine.wineRoot
        let writeResult: Result<String?, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let saved = try DefaultEngineConfigStore.writeDefaultWineRoot(
                    targetRoot,
                    supportDir: supportDir
                )
                return .success(saved)
            } catch {
                return .failure(error)
            }
        }.value
        switch writeResult {
        case .success(let saved):
            defaultWineEngineRoot = saved ?? targetRoot
            appendConsole("[engine] default Wine engine set to \(engine.name) (\(defaultWineEngineRoot ?? targetRoot))")
            await refreshEngines()
            await refreshDoctor()
            return true
        case .failure(let err):
            lastError = "Failed to set default engine: \(err.localizedDescription)"
            return false
        }
    }

    /// Computes which managed containers and library items still have legacy hardcoded `wineRoot`
    /// bindings so the user can unify them to follow the global default engine in one click.
    func buildEngineMigrationPlan(store: LibraryStore) -> EngineMigrationPlanner.MigrationPlan {
        let containerRecords = prefixes.map { prefix in
            EngineMigrationPlanner.ContainerRecord(
                path: prefix.path,
                name: prefix.name,
                followGlobalEngine: prefix.followGlobalEngine,
                wineRoot: prefix.wineRoot,
                lastBootedWineRoot: prefix.lastBootedWineRoot
            )
        }
        let itemRecords = store.items.map { item in
            EngineMigrationPlanner.ItemRecord(
                id: item.id,
                title: item.title,
                wineRoot: item.wineRoot,
                winePrefix: item.winePrefix
            )
        }
        return EngineMigrationPlanner.plan(containers: containerRecords, items: itemRecords)
    }

    /// Applies a planned migration: sets managed containers to `follow_global_engine = true`
    /// (preserving `last_booted_wine_root` so next launch runs `wineboot -u` seamlessly) and
    /// normalizes managed library items to `wineRoot = ""` (follow container).
    @discardableResult
    func applyEngineMigrationPlan(
        _ plan: EngineMigrationPlanner.MigrationPlan,
        store: LibraryStore,
        clearSteamClientOverride: Bool = true
    ) async -> (containersUpdated: Int, itemsUpdated: Int) {
        let containers = plan.containersToFollowGlobal
        let updatedContainers = await Task.detached(priority: .userInitiated) { () -> Int in
            var count = 0
            for container in containers {
                let rootURL = URL(fileURLWithPath: container.path, isDirectory: true)
                let prevMeta = WineFontManager.readPrefixMetadata(root: rootURL)
                let prevSlot = ContainerEngineSlotConfig.parse(metadata: prevMeta)
                let fields = ContainerEnginePolicy.metadataFields(
                    followGlobal: true,
                    pinnedWineRoot: nil,
                    lastBootedWineRoot: prevSlot.lastBootedWineRoot ?? container.lastBootedWineRoot ?? container.wineRoot
                )
                WineFontManager.updatePrefixMetadata(root: rootURL, fields: fields)
                count += 1
            }
            return count
        }.value

        let targetItemIDs = Set(plan.itemsToInheritContainer.map(\.id))
        var updatedItems = 0
        if !targetItemIDs.isEmpty {
            for idx in store.items.indices where targetItemIDs.contains(store.items[idx].id) {
                store.items[idx].wineRoot = ""
                updatedItems += 1
            }
            if updatedItems > 0 {
                store.save()
            }
        }

        if clearSteamClientOverride,
           let steamCfg = loadSteamClientConfig(),
           !steamCfg.wineRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var updatedCfg = steamCfg
            updatedCfg.wineRoot = ""
            if (try? SteamClientConfigStore.save(updatedCfg, to: steamClientConfigURL)) != nil {
                cachedSteamClientConfig = updatedCfg
                steamClientConfigCacheLoaded = true
            }
        }

        appendConsole("[engine] Unified \(updatedContainers) container(s) to follow global default and \(updatedItems) item(s) to inherit container engine.")
        await refreshPrefixes()
        return (updatedContainers, updatedItems)
    }

    @discardableResult
    func removeWineEngine(_ engine: WineEngineInfo) async -> Bool {
        lastError = nil
        guard WineEngineCatalog.canDeleteEngine(
            source: engine.source,
            wineRoot: engine.wineRoot,
            isReadOnly: engine.isReadOnly
        ) else {
            lastError = "只读引擎（如系统应用包）受保护，禁止移除。"
            appendConsole("[engine] blocked removal of read-only engine: \(engine.name) (\(engine.wineRoot))")
            return false
        }

        let enginesRoot = defaultEnginesRoot.standardizedFileURL
        let wineRootURL = URL(fileURLWithPath: engine.wineRoot).standardizedFileURL
        let rootPrefix = enginesRoot.path.hasSuffix("/") ? enginesRoot.path : enginesRoot.path + "/"
        guard wineRootURL.path.hasPrefix(rootPrefix) else {
            lastError = "仅允许移除 Vulmet 托管目录中的 Wine 引擎。"
            appendConsole("[engine] blocked removal outside Engines directory: \(engine.wineRoot)")
            return false
        }

        let relPath = String(wineRootURL.path.dropFirst(rootPrefix.count))
        guard let topFolder = relPath.split(separator: "/").first, !topFolder.isEmpty else {
            lastError = "无法解析引擎目录路径。"
            return false
        }
        let targetDir = enginesRoot.appendingPathComponent(String(topFolder), isDirectory: true).standardizedFileURL
        guard targetDir.deletingLastPathComponent().path == enginesRoot.path else {
            lastError = "引擎目录校验失败，已取消移除。"
            return false
        }

        let operationID = operations.start(
            kind: .engineInstall,
            title: "移除 Wine 引擎",
            phase: "正在移除 \(engine.name)…",
            detail: targetDir.lastPathComponent,
            cancellable: false
        )
        let removeResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: targetDir.path) {
                    try fm.removeItem(at: targetDir)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch removeResult {
        case .success:
            if defaultWineEngineRoot == engine.wineRoot {
                let supportDir = vulmetSupportDir
                _ = await Task.detached(priority: .userInitiated) {
                    try? DefaultEngineConfigStore.writeDefaultWineRoot(nil, supportDir: supportDir)
                }.value
                defaultWineEngineRoot = nil
            }
            appendConsole("[engine] removed managed Wine engine \(engine.name) (\(targetDir.path))")
            completeOperationWithAutoDismiss(id: operationID)
            await refreshEngines()
            await refreshDoctor()
            return true
        case .failure(let err):
            lastError = "移除引擎失败：\(err.localizedDescription)"
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    @discardableResult
    func downloadAndInstallWineCX(
        _ release: CuratedWineEngineRelease = WineEngineCatalog.recommendedWineCX,
        setAsDefault: Bool = true
    ) async -> Bool {
        guard let engineURL = URL(string: release.archiveUrl) else {
            lastError = "Invalid WineCX archive URL."
            return false
        }

        isDownloadingEngine = true
        lastError = nil
        let operationID = operations.start(
            kind: .engineInstall,
            title: "安装 \(release.name)",
            phase: "下载",
            detail: release.id,
            cancellable: true
        )
        activeDownloadOperationID = operationID
        downloadPhase = "downloading"
        downloadProgress = 0.0
        downloadedBytes = 0
        expectedBytes = Int64(release.totalDownloadSize)
        downloadStatusText = "准备下载 \(release.name)…"
        let preferredProxy = await resolvePreferredProxyAsync()
        appendConsole("[engine] installing open-source WineCX \(release.id) (proxy: \(preferredProxy?.url ?? "direct"))")

        let tmpDir = FileManager.default.temporaryDirectory
        let tmpEngine = tmpDir.appendingPathComponent("vulmet-\(UUID().uuidString)-\(release.id).tar.gz")
        let tmpFrameworks = tmpDir.appendingPathComponent("vulmet-\(UUID().uuidString)-\(release.id)-frameworks.tar.xz")
        let stagingDir = defaultEnginesRoot.appendingPathComponent(".staging-\(release.id)-\(UUID().uuidString)", isDirectory: true)
        defer {
            Task.detached(priority: .utility) {
                let bgFM = FileManager.default
                try? bgFM.removeItem(at: tmpEngine)
                try? bgFM.removeItem(at: tmpFrameworks)
                try? bgFM.removeItem(at: stagingDir)
            }
        }

        func failInstall(_ message: String) -> Bool {
            lastError = message
            operations.fail(id: operationID, error: message)
            activeDownloadOperationID = nil
            isDownloadingEngine = false
            downloadPhase = ""
            downloadStatusText = ""
            return false
        }

        let hasFrameworks = release.frameworksUrl != nil && release.frameworksSha256 != nil
        let engineSha: String
        do {
            engineSha = try await downloadArchiveWithFallback(
                url: engineURL,
                to: tmpEngine,
                expectedHint: Int64(release.archiveSize),
                preferredProxy: preferredProxy,
                progressBase: 0.0,
                progressSpan: hasFrameworks ? 0.68 : 0.85,
                label: release.name,
                operationID: operationID,
                expectedSha256: release.archiveSha256,
                requireSha256: true
            )
        } catch {
            return failInstall("WineCX 下载失败：\(error.localizedDescription)")
        }

        downloadPhase = "verifying"
        downloadStatusText = "正在校验 WineCX SHA-256…"
        operations.update(id: operationID, phase: "校验 SHA-256", detail: release.id, progress: hasFrameworks ? 0.70 : 0.88)

        var verifiedFrameworksSha: String? = nil
        if hasFrameworks,
           let fwUrlString = release.frameworksUrl,
           let fwURL = URL(string: fwUrlString),
           let expectedFwSha = release.frameworksSha256 {
            downloadPhase = "downloading"
            do {
                let gotFwSha = try await downloadArchiveWithFallback(
                    url: fwURL,
                    to: tmpFrameworks,
                    expectedHint: Int64(release.frameworksSize),
                    preferredProxy: preferredProxy,
                    progressBase: 0.70,
                    progressSpan: 0.18,
                    label: "WineCX 运行库 Frameworks",
                    operationID: operationID,
                    expectedSha256: expectedFwSha,
                    requireSha256: true
                )
                verifiedFrameworksSha = gotFwSha
            } catch {
                return failInstall("WineCX Frameworks 下载失败：\(error.localizedDescription)")
            }
            downloadPhase = "verifying"
            downloadStatusText = "正在校验 Frameworks SHA-256…"
            operations.update(id: operationID, phase: "校验 SHA-256", detail: "Frameworks", progress: 0.90)
        }

        downloadPhase = "extracting"
        downloadProgress = 0.92
        downloadStatusText = "正在解压安装 \(release.name)…"
        operations.update(id: operationID, phase: "解压与部署", detail: release.name, progress: 0.93)
        let enginesRoot = defaultEnginesRoot
        let createDirsResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let bgFM = FileManager.default
                try bgFM.createDirectory(at: enginesRoot, withIntermediateDirectories: true)
                WineEngineBundleNormalizer.ensureEnginesNoIndexMarker(enginesRoot: enginesRoot)
                try bgFM.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = createDirsResult {
            return failInstall("无法创建引擎目录：\(error.localizedDescription)")
        }

        let tarRes = await runExecutableDirect(path: "/usr/bin/tar", arguments: ["-xf", tmpEngine.path, "-C", stagingDir.path])
        guard tarRes.exitCode == 0 else {
            return failInstall("WineCX 解压失败：\(tarRes.stderr)")
        }

        let engineRootStage = stagingDir.appendingPathComponent("engine", isDirectory: true)
        let hasValidEngine = await Task.detached(priority: .userInitiated) {
            Self.containsValidWineBinarySync(in: engineRootStage)
        }.value
        guard hasValidEngine else {
            return failInstall("解压后的 WineCX 缺少有效 engine/bin/wine 可执行文件。")
        }

        if verifiedFrameworksSha != nil {
            let fwDest = stagingDir.appendingPathComponent("frameworks", isDirectory: true)
            await Task.detached(priority: .userInitiated) {
                try? FileManager.default.createDirectory(at: fwDest, withIntermediateDirectories: true)
            }.value
            var fwArgs = ["-xf", tmpFrameworks.path, "-C", fwDest.path]
            if release.frameworksStripComponents > 0 {
                fwArgs.append("--strip-components=\(release.frameworksStripComponents)")
            }
            if let subpath = release.frameworksSubpath, !subpath.isEmpty {
                fwArgs.append(subpath)
            }
            let fwTarRes = await runExecutableDirect(path: "/usr/bin/tar", arguments: fwArgs)
            guard fwTarRes.exitCode == 0 else {
                return failInstall("Frameworks 解压失败：\(fwTarRes.stderr)")
            }
        }

        let meta: [String: Any] = [
            "flavor": "winecx",
            "id": release.id,
            "display_name": release.name,
            "version": release.version,
            "tag": release.tagName,
            "license": release.license,
            "source_url": release.archiveUrl,
            "sha256": engineSha,
            "frameworks_url": verifiedFrameworksSha != nil ? (release.frameworksUrl ?? "") : "",
            "frameworks_sha256": verifiedFrameworksSha ?? "",
            "wine_subdir": "engine",
            "frameworks_subdir": verifiedFrameworksSha != nil ? "frameworks" : "",
            "installed_at": Int(Date().timeIntervalSince1970),
        ]
        let metaData = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        if let metaData {
            await Task.detached(priority: .userInitiated) {
                try? metaData.write(to: stagingDir.appendingPathComponent("vulmet-engine.json"), options: .atomic)
            }.value
        }
        await stripQuarantineAttribute(at: stagingDir)

        let destDir = defaultEnginesRoot.appendingPathComponent(release.id, isDirectory: true)
        let deployResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let bgFM = FileManager.default
                if bgFM.fileExists(atPath: destDir.path) {
                    try bgFM.removeItem(at: destDir)
                }
                try bgFM.moveItem(at: stagingDir, to: destDir)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = deployResult {
            return failInstall("部署 WineCX 到 Engines 目录失败：\(error.localizedDescription)")
        }

        let installedWineRoot = destDir.appendingPathComponent("engine", isDirectory: true).path
        if setAsDefault || defaultWineEngineRoot == nil {
            let supportDir = vulmetSupportDir
            let saved = await Task.detached(priority: .userInitiated) {
                try? DefaultEngineConfigStore.writeDefaultWineRoot(installedWineRoot, supportDir: supportDir)
            }.value
            defaultWineEngineRoot = saved ?? installedWineRoot
        }

        isDownloadingEngine = false
        activeDownloadOperationID = nil
        downloadPhase = ""
        downloadStatusText = ""
        downloadProgress = 1.0
        finishOperation(
            id: operationID,
            phase: "安装完成",
            detail: release.name,
            autoDismissDelay: 2.0
        )
        await refreshEngines()
        await refreshDoctor()
        return true
    }

    @discardableResult
    func downloadAndInstallGcenxAsset(
        _ asset: GcenxReleaseAsset,
        tagName: String,
        setAsDefault: Bool = false,
        expectedSha256: String? = nil
    ) async -> Bool {
        guard let url = URL(string: asset.browserDownloadUrl) else {
            lastError = "Invalid download URL."
            return false
        }

        isDownloadingEngine = true
        lastError = nil
        let operationID = operations.start(
            kind: .engineInstall,
            title: "安装 Gcenx Wine (\(tagName))",
            phase: "下载",
            detail: asset.name,
            cancellable: true
        )
        activeDownloadOperationID = operationID
        downloadPhase = "downloading"
        downloadProgress = 0.0
        downloadedBytes = 0
        expectedBytes = Int64(asset.size)
        downloadStatusText = "0% · 0 B / \(formatByteCount(asset.size))"
        let preferredProxy = await resolvePreferredProxyAsync()
        appendConsole("[engine] downloading \(asset.browserDownloadUrl) (proxy: \(preferredProxy?.url ?? "direct"))")

        let tmpArchive = FileManager.default.temporaryDirectory.appendingPathComponent("vulmet-\(UUID().uuidString)-\(asset.name)")
        defer {
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: tmpArchive)
            }
        }

        func failGcenx(_ message: String) -> Bool {
            lastError = message
            operations.fail(id: operationID, error: message)
            activeDownloadOperationID = nil
            isDownloadingEngine = false
            downloadPhase = ""
            downloadStatusText = ""
            return false
        }

        let resolvedExpectedSha: String?
        if let expectedSha256, !expectedSha256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedExpectedSha = expectedSha256
        } else if let sidecarURL = URL(string: asset.browserDownloadUrl + ".sha256"),
                  let sidecarData = try? await fetchDataWithProxyFallback(
                      url: sidecarURL,
                      preferredProxy: preferredProxy,
                      allowThirdPartyMirrors: false
                  ),
                  let sidecarText = String(data: sidecarData, encoding: .utf8) {
            resolvedExpectedSha = LayerCatalog.parseSha256(from: sidecarText, expectedFilename: asset.name)
        } else {
            resolvedExpectedSha = nil
        }

        do {
            _ = try await downloadArchiveWithFallback(
                url: url,
                to: tmpArchive,
                expectedHint: Int64(asset.size),
                preferredProxy: preferredProxy,
                progressBase: 0.0,
                progressSpan: 0.85,
                label: asset.name,
                operationID: operationID,
                expectedSha256: resolvedExpectedSha
            )
        } catch {
            return failGcenx("Gcenx Wine 下载失败：\(error.localizedDescription)")
        }

        downloadPhase = "verifying"
        operations.update(id: operationID, phase: "校验 SHA-256", detail: asset.name, progress: 0.87)
        if resolvedExpectedSha == nil {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try DownloadSourceResolver.computeFileSHA256(at: tmpArchive)
                }.value
            } catch {
                return failGcenx("无法读取下载的 Gcenx 归档：\(error.localizedDescription)")
            }
        }

        downloadPhase = "extracting"
        operations.update(
            id: operationID,
            phase: "解压与校验",
            detail: asset.name,
            progress: 0.9
        )
        downloadProgress = 1.0
        downloadStatusText = "Extracting & verifying \(asset.name)..."
        let safeTag = tagName.replacingOccurrences(of: "/", with: "_")
        let destDir = defaultEnginesRoot.appendingPathComponent(safeTag, isDirectory: true)
        let enginesRoot = defaultEnginesRoot
        await Task.detached(priority: .userInitiated) {
            WineEngineBundleNormalizer.ensureEnginesNoIndexMarker(enginesRoot: enginesRoot)
            try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        }.value

        let tarRes = await extractWineArchive(archiveURL: tmpArchive, to: destDir)
        var normalizeFailure: String?
        if tarRes.exitCode == 0 {
            let normResult: Result<WineEngineBundleNormalizer.NormalizationResult?, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let res = try WineEngineBundleNormalizer.normalizeExtractedEngineDirectory(
                        at: destDir,
                        enginesRoot: enginesRoot
                    )
                    return .success(res)
                } catch {
                    return .failure(error)
                }
            }.value
            if case .failure(let error) = normResult {
                normalizeFailure = error.localizedDescription
            }
        }
        if tarRes.exitCode == 0, normalizeFailure == nil {
            await stripQuarantineAttribute(at: destDir)
            await writeEngineMetadataIfNeeded(
                in: destDir,
                fallbackDisplayName: asset.name,
                fallbackTag: tagName,
                sourceURL: asset.browserDownloadUrl,
                explicitFlavor: WineEngineFlavor.gcenx.rawValue
            )
            if setAsDefault || defaultWineEngineRoot == nil {
                let supportDir = vulmetSupportDir
                let scannedRoot = await Task.detached(priority: .userInitiated) { () -> String? in
                    let engines = Self.scanWineEnginesNative(supportDir: supportDir)
                    return engines.first(where: { $0.wineRoot.contains("/\(safeTag)/") || $0.wineRoot.hasSuffix("/\(safeTag)") })?.wineRoot
                }.value
                if let scannedRoot {
                    let saved = await Task.detached(priority: .userInitiated) {
                        try? DefaultEngineConfigStore.writeDefaultWineRoot(scannedRoot, supportDir: supportDir)
                    }.value
                    defaultWineEngineRoot = saved ?? scannedRoot
                }
            }
        }
        isDownloadingEngine = false
        activeDownloadOperationID = nil
        downloadPhase = ""
        downloadStatusText = ""
        if tarRes.exitCode != 0 {
            lastError = "Extraction failed: \(tarRes.stderr)"
            operations.fail(id: operationID, error: lastError ?? "Extraction failed.")
            return false
        }
        if let normalizeFailure {
            lastError = "Wine bundle normalization failed: \(normalizeFailure)"
            operations.fail(id: operationID, error: lastError ?? "Wine bundle normalization failed.")
            return false
        }
        finishOperation(
            id: operationID,
            phase: "安装完成",
            detail: asset.name,
            autoDismissDelay: 2.0
        )
        await refreshEngines()
        await refreshDoctor()
        return true
    }


    func containsValidWineBinary(in root: URL) -> Bool {
        Self.containsValidWineBinarySync(in: root)
    }

    nonisolated static func containsValidWineBinarySync(in root: URL) -> Bool {
        let fm = FileManager.default
        let names = ["wine", "wine64", "wineloader"]
        let directBins = [
            root.appendingPathComponent("bin"),
            root.appendingPathComponent("engine/bin"),
            root.appendingPathComponent("wswine.bundle/bin"),
            root.appendingPathComponent("Contents/Resources/wine/bin"),
            root.appendingPathComponent("Contents/SharedSupport/wine/bin"),
        ]
        for binDir in directBins {
            for name in names {
                let p = binDir.appendingPathComponent(name).path
                if fm.isExecutableFile(atPath: p) {
                    return true
                }
            }
        }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        for case let fileURL as URL in enumerator {
            let relComponents = fileURL.pathComponents.dropFirst(root.pathComponents.count)
            if relComponents.count > 6 {
                enumerator.skipDescendants()
                continue
            }
            let last = fileURL.lastPathComponent
            if names.contains(last) && fileURL.deletingLastPathComponent().lastPathComponent == "bin" && fm.isExecutableFile(atPath: fileURL.path) {
                return true
            }
        }
        return false
    }

    func extractWineArchive(archiveURL: URL, to destDir: URL) async -> ProcessResult {
        let low = archiveURL.lastPathComponent.lowercased()
        if low.hasSuffix(".tar.zst") || low.hasSuffix(".tzst") {
            let zstdCandidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
            if let zstdPath = zstdCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                return await runExecutableDirect(
                    path: "/usr/bin/tar",
                    arguments: ["--use-compress-program=\(zstdPath)", "-xf", archiveURL.path, "-C", destDir.path]
                )
            }
            return ProcessResult(
                exitCode: 1,
                stdout: "",
                stderr: "未找到 zstd 解压工具，无法解压 \(archiveURL.lastPathComponent)。"
            )
        }
        return await runExecutableDirect(
            path: "/usr/bin/tar",
            arguments: ["-xf", archiveURL.path, "-C", destDir.path]
        )
    }

    private nonisolated static func locateWineRootSync(in baseDir: URL) -> (wineRoot: URL, runner: URL, frameworksDir: URL?)? {
        let fm = FileManager.default
        let binNames = ["wine", "wine64", "wineloader"]
        func runnerIn(_ root: URL) -> URL? {
            for name in binNames {
                let candidate = root.appendingPathComponent("bin/\(name)")
                if fm.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
            return nil
        }

        let directCandidates: [(URL, URL?)] = [
            (baseDir.appendingPathComponent("engine", isDirectory: true), baseDir.appendingPathComponent("frameworks", isDirectory: true)),
            (baseDir.appendingPathComponent("Contents/Resources/wine", isDirectory: true), baseDir.appendingPathComponent("Contents/Frameworks", isDirectory: true)),
            (baseDir.appendingPathComponent("Contents/SharedSupport/wine", isDirectory: true), nil),
            (baseDir.appendingPathComponent("wswine.bundle", isDirectory: true), nil),
            (baseDir, nil),
        ]
        for (candRoot, fwCand) in directCandidates {
            if let runner = runnerIn(candRoot) {
                let fw = fwCand.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
                return (candRoot, runner, fw)
            }
        }
        if let subItems = try? fm.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for sub in subItems.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let nestedCandidates: [(URL, URL?)] = [
                    (sub.appendingPathComponent("Contents/Resources/wine", isDirectory: true), sub.appendingPathComponent("Contents/Frameworks", isDirectory: true)),
                    (sub.appendingPathComponent("engine", isDirectory: true), sub.appendingPathComponent("frameworks", isDirectory: true)),
                    (sub, nil),
                ]
                for (candRoot, fwCand) in nestedCandidates {
                    if let runner = runnerIn(candRoot) {
                        let fw = fwCand.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
                        return (candRoot, runner, fw)
                    }
                }
            }
        }
        return nil
    }

    private func writeEngineMetadataIfNeeded(
        in destDir: URL,
        fallbackDisplayName: String,
        fallbackTag: String? = nil,
        sourceURL: String? = nil,
        explicitFlavor: String? = nil
    ) async {
        let metaURL = destDir.appendingPathComponent("vulmet-engine.json")
        let located = await Task.detached(priority: .userInitiated) {
            Self.locateWineRootSync(in: destDir)
        }.value
        guard let located else { return }

        var probedVersion = ""
        let versionRes = await runExecutableDirect(
            path: located.runner.path,
            arguments: ["--version"]
        )
        if versionRes.exitCode == 0 {
            let firstLine = versionRes.stdout
                .split(whereSeparator: \.isNewline)
                .first
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            if !firstLine.isEmpty {
                let parsed = WineEngineCapabilities.parseVersion(from: [firstLine])
                probedVersion = parsed.isEmpty ? firstLine : parsed
            }
        }

        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var meta: [String: Any] = [:]
            if let existingData = try? Data(contentsOf: metaURL),
               let existingJSON = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
                meta = existingJSON
            }

            let stdDest = destDir.standardizedFileURL.path
            let stdWineRoot = located.wineRoot.standardizedFileURL.path
            let relWineSubdir: String
            if stdWineRoot == stdDest {
                relWineSubdir = "."
            } else if stdWineRoot.hasPrefix(stdDest + "/") {
                relWineSubdir = String(stdWineRoot.dropFirst(stdDest.count + 1))
            } else {
                relWineSubdir = "engine"
            }

            let existingVersion = (meta["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let finalVersion: String
            if !probedVersion.isEmpty {
                finalVersion = probedVersion
            } else if !existingVersion.isEmpty {
                finalVersion = existingVersion
            } else {
                let parsedFallback = WineEngineCapabilities.parseVersion(from: [fallbackTag ?? "", fallbackDisplayName, destDir.lastPathComponent])
                finalVersion = parsedFallback.isEmpty ? destDir.lastPathComponent : parsedFallback
            }

            let existingDisplay = (meta["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cleanedDisplay = existingDisplay.isEmpty ? fallbackDisplayName : existingDisplay
            let inferredFlavor = WineEngineCatalog.classifyFlavor(
                explicit: (meta["flavor"] as? String) ?? explicitFlavor,
                name: cleanedDisplay,
                wineRoot: stdWineRoot,
                appPath: destDir.pathExtension.lowercased() == "app" ? destDir.path : nil
            )
            let caps = WineEngineCapabilities.detect(
                name: cleanedDisplay,
                version: finalVersion,
                tagName: fallbackTag,
                wineRoot: stdWineRoot,
                frameworksDir: located.frameworksDir?.path,
                appPath: destDir.pathExtension.lowercased() == "app" ? destDir.path : nil,
                explicitFlavor: inferredFlavor.rawValue
            )

            if meta["id"] == nil { meta["id"] = destDir.lastPathComponent }
            if meta["display_name"] == nil { meta["display_name"] = cleanedDisplay }
            if meta["flavor"] == nil { meta["flavor"] = inferredFlavor.rawValue }
            meta["version"] = finalVersion
            meta["channel"] = (meta["channel"] as? String) ?? caps.channel.rawValue
            if meta["wine_subdir"] == nil { meta["wine_subdir"] = relWineSubdir }
            if let fw = located.frameworksDir {
                let stdFW = fw.standardizedFileURL.path
                if meta["frameworks_subdir"] == nil && stdFW.hasPrefix(stdDest + "/") {
                    meta["frameworks_subdir"] = String(stdFW.dropFirst(stdDest.count + 1))
                }
            }
            if meta["supports_msync"] == nil { meta["supports_msync"] = caps.supportsMsync }
            if meta["supports_d3dmetal_abi"] == nil { meta["supports_d3dmetal_abi"] = caps.supportsD3DMetalABI }
            if meta["has_gstreamer"] == nil { meta["has_gstreamer"] = caps.hasGStreamer }
            if let fallbackTag, !fallbackTag.isEmpty, meta["tag"] == nil { meta["tag"] = fallbackTag }
            if let sourceURL, !sourceURL.isEmpty, meta["source_url"] == nil { meta["source_url"] = sourceURL }
            if meta["installed_at"] == nil { meta["installed_at"] = Int(Date().timeIntervalSince1970) }

            if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: metaURL, options: .atomic)
            }
            _ = fm
        }.value
    }

    func importLocalWineEngine(url: URL) async -> Bool {
        isDownloadingEngine = true
        let operationID = operations.start(
            kind: .engineInstall,
            title: "导入 Wine 引擎",
            phase: "校验",
            detail: url.lastPathComponent,
            cancellable: false
        )
        activeDownloadOperationID = operationID
        downloadPhase = "extracting"
        lastError = nil
        let enginesRoot = defaultEnginesRoot
        await Task.detached(priority: .userInitiated) {
            WineEngineBundleNormalizer.ensureEnginesNoIndexMarker(enginesRoot: enginesRoot)
            try? FileManager.default.createDirectory(at: enginesRoot, withIntermediateDirectories: true)
        }.value

        let low = url.lastPathComponent.lowercased()
        var importedDestDir: URL?
        var importedDisplayName = url.deletingPathExtension().lastPathComponent
        if url.pathExtension.lowercased() == "app" {
            let validApp = await Task.detached(priority: .userInitiated) {
                Self.containsValidWineBinarySync(in: url)
            }.value
            guard validApp else {
                lastError = "所选 .app 中未包含有效的 Wine 可执行文件 (bin/wine, wine64 或 wineloader)。"
                operations.fail(id: operationID, error: lastError ?? "Invalid Wine engine.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                return false
            }
            let copyResult: Result<WineEngineBundleNormalizer.NormalizationResult, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let normalized = try WineEngineBundleNormalizer.importAppBundleAsPlainDirectory(
                        sourceAppURL: url,
                        enginesRoot: enginesRoot
                    )
                    return .success(normalized)
                } catch {
                    return .failure(error)
                }
            }.value
            switch copyResult {
            case .success(let normalized):
                await stripQuarantineAttribute(at: normalized.destinationDir)
                importedDestDir = normalized.destinationDir
                importedDisplayName = url.deletingPathExtension().lastPathComponent
            case .failure(let error):
                lastError = error.localizedDescription
                operations.fail(id: operationID, error: lastError ?? "Wine import failed.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                return false
            }
        } else if low.hasSuffix(".tar.xz")
            || low.hasSuffix(".tar.gz")
            || low.hasSuffix(".tar.zst")
            || low.hasSuffix(".tgz")
            || low.hasSuffix(".txz")
            || low.hasSuffix(".tzst") {
            let stem: String
            if low.hasSuffix(".tar.xz") || low.hasSuffix(".tar.gz") || low.hasSuffix(".tar.zst") {
                stem = url.deletingPathExtension().deletingPathExtension().lastPathComponent
            } else {
                stem = url.deletingPathExtension().lastPathComponent
            }
            let dest = defaultEnginesRoot.appendingPathComponent(stem.isEmpty ? "ImportedWine" : stem, isDirectory: true)
            let existedBefore = await Task.detached(priority: .userInitiated) { () -> Bool in
                let bgFM = FileManager.default
                let existed = bgFM.fileExists(atPath: dest.path)
                try? bgFM.createDirectory(at: dest, withIntermediateDirectories: true)
                return existed
            }.value
            downloadStatusText = "Extracting \(url.lastPathComponent)..."
            let res = await extractWineArchive(archiveURL: url, to: dest)
            if res.exitCode != 0 {
                if !existedBefore {
                    await Task.detached(priority: .utility) {
                        try? FileManager.default.removeItem(at: dest)
                    }.value
                }
                lastError = "Extraction failed: \(res.stderr)"
                operations.fail(id: operationID, error: lastError ?? "Extraction failed.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                downloadStatusText = ""
                return false
            }
            let normResult: Result<WineEngineBundleNormalizer.NormalizationResult?, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let normalized = try WineEngineBundleNormalizer.normalizeExtractedEngineDirectory(
                        at: dest,
                        enginesRoot: enginesRoot
                    )
                    return .success(normalized)
                } catch {
                    return .failure(error)
                }
            }.value
            if case .failure(let error) = normResult {
                if !existedBefore {
                    await Task.detached(priority: .utility) {
                        try? FileManager.default.removeItem(at: dest)
                    }.value
                }
                lastError = "Wine bundle normalization failed: \(error.localizedDescription)"
                operations.fail(id: operationID, error: lastError ?? "Wine bundle normalization failed.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                downloadStatusText = ""
                return false
            }
            let hasBinary = await Task.detached(priority: .userInitiated) {
                Self.containsValidWineBinarySync(in: dest)
            }.value
            guard hasBinary else {
                if !existedBefore {
                    await Task.detached(priority: .utility) {
                        try? FileManager.default.removeItem(at: dest)
                    }.value
                }
                lastError = "压缩包中未检测到有效的 Wine 可执行文件 (bin/wine, wine64 或 wineloader)。"
                operations.fail(id: operationID, error: lastError ?? "Invalid Wine engine.")
                activeDownloadOperationID = nil
                isDownloadingEngine = false
                downloadPhase = ""
                downloadStatusText = ""
                return false
            }
            await stripQuarantineAttribute(at: dest)
            importedDestDir = dest
            importedDisplayName = stem.isEmpty ? "ImportedWine" : stem
        } else {
            lastError = "Select a Wine *.app bundle or .tar.xz/.tar.gz/.tar.zst archive."
            operations.fail(id: operationID, error: lastError ?? "Unsupported Wine bundle.")
            activeDownloadOperationID = nil
            isDownloadingEngine = false
            downloadPhase = ""
            return false
        }

        if let importedDestDir {
            await writeEngineMetadataIfNeeded(
                in: importedDestDir,
                fallbackDisplayName: importedDisplayName
            )
        }

        isDownloadingEngine = false
        activeDownloadOperationID = nil
        downloadPhase = ""
        downloadStatusText = ""
        await refreshEngines()
        await refreshDoctor()
        completeOperationWithAutoDismiss(id: operationID)
        return true
    }

    // MARK: - Graphics Translation Layers (D3DMetal-x86 / DXVK-macOS / DXMT)

    func refreshLayers() async {
        let generation = refreshCoordinator.begin(.layers)
        let supportDir = vulmetSupportDir
        let runtimePath = resolvedRuntimePath
        let scanned = await Task.detached(priority: .utility) {
            Self.scanGraphicsLayersNative(supportDir: supportDir, resolvedRuntimePath: runtimePath)
        }.value
        guard refreshCoordinator.isLatest(generation, for: .layers) else { return }
        graphicsLayers = scanned
        layersDir = defaultLayersRoot.path
        layersState = .ready(scanned)
        await refreshNVIDIANVKStatus()
        recomputeComponentUpdatesFromCache()
    }

    func fetchLayerReleases(kind: String) async {
        guard let managed = ManagedLayerKind(rawValue: kind) else { return }
        await fetchManagedLayerReleases(kind: managed)
    }

    func downloadAndInstallLayer(kind: String, asset: GcenxReleaseAsset, tagName: String) async -> Bool {
        guard let managed = ManagedLayerKind(rawValue: kind) else { return false }
        let release = GcenxRelease(tagName: tagName, name: tagName, prerelease: false, publishedAt: nil, assets: [asset])
        return await installManagedLayer(kind: managed, release: release)
    }

    func importLocalLayer(kind: String, url: URL) async -> Bool {
        guard let managed = ManagedLayerKind(rawValue: kind) else { return false }
        isInstallingLayer = true
        activeLayerKind = kind
        lastError = nil
        let operationID = operations.start(
            kind: .graphicsLayer,
            title: "导入 \(managed.displayLabel)",
            phase: "校验本地层",
            detail: url.lastPathComponent,
            cancellable: false
        )
        activeDownloadOperationID = operationID
        layerDownloadPhase = "extracting"
        layerDownloadProgress = 0.5
        layerDownloadStatusText = url.lastPathComponent

        let supportDir = vulmetSupportDir
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                var isDir: ObjCBool = false
                let fm = FileManager.default
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    let kindRoot = supportDir.appendingPathComponent("Layers/\(managed.storageFolderName)", isDirectory: true)
                    try fm.createDirectory(at: kindRoot, withIntermediateDirectories: true)
                    let dest = kindRoot.appendingPathComponent(url.lastPathComponent, isDirectory: true)
                    try? fm.removeItem(at: dest)
                    try fm.copyItem(at: url, to: dest)
                    let meta = LayerCurrentMetadata(
                        kind: managed.rawValue,
                        version: url.lastPathComponent,
                        path: dest.path,
                        sha256: nil,
                        sourceUrl: url.path,
                        installedAt: Int(Date().timeIntervalSince1970)
                    )
                    let enc = JSONEncoder()
                    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try enc.encode(meta).write(to: kindRoot.appendingPathComponent("current.json"), options: .atomic)
                    return .success(dest.path)
                } else {
                    let sha = (try? Self.computeFileSHA256(at: url)) ?? ""
                    let installed = try Self.extractAndInstallLayerSync(
                        kind: managed,
                        archiveURL: url,
                        version: url.deletingPathExtension().lastPathComponent,
                        sha256: sha,
                        sourceURL: url.path,
                        supportDir: supportDir
                    )
                    return .success(installed)
                }
            } catch {
                return .failure(error)
            }
        }.value

        isInstallingLayer = false
        activeLayerKind = ""
        activeDownloadOperationID = nil
        layerDownloadPhase = ""
        layerDownloadStatusText = ""

        switch result {
        case .success:
            if managed == .d3dmetal { await discoverPathsAsync() }
            await refreshLayers()
            completeOperationWithAutoDismiss(id: operationID)
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }

    func removeLayer(kind: String) async -> Bool {
        await removeLayerNative(kind: kind)
    }


    func cleanCacheItem(_ item: ShaderCacheItem) async {
        lastError = nil
        let supportDir = vulmetSupportDir
        let knownPrefixes = prefixes.map(\.path)
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "清理着色器缓存",
            phase: "清理 \(item.name)…",
            detail: item.category.titleZH,
            cancellable: false
        )
        let result: Result<ShaderCacheCleanResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let config = Self.makeShaderCacheScanConfig(supportDir: supportDir, extraPrefixPaths: knownPrefixes)
                let res = try ShaderCacheManager.cleanEntry(item, config: config)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Cleaned entry '\(item.name)' (\(res.removedCount) file(s), freed \(formatByteCount(res.freedBytes)))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "清理完成", detail: "释放 \(formatByteCount(res.freedBytes))", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshCache()
    }

    func cleanCacheCategory(_ category: ShaderCacheCategory) async {
        lastError = nil
        let supportDir = vulmetSupportDir
        let knownPrefixes = prefixes.map(\.path)
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "清理 \(category.titleZH)",
            phase: "正在清理该类别全部着色器缓存…",
            detail: category.engineBadge,
            cancellable: false
        )
        let result: Result<ShaderCacheCleanResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let config = Self.makeShaderCacheScanConfig(supportDir: supportDir, extraPrefixPaths: knownPrefixes)
                let res = try ShaderCacheManager.cleanCategory(category, config: config)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Cleaned category \(category.rawValue) (\(res.removedCount) file(s), freed \(formatByteCount(res.freedBytes)))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "清理完成", detail: "释放 \(formatByteCount(res.freedBytes))", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshCache()
    }

    func cleanAllCaches() async {
        lastError = nil
        let supportDir = vulmetSupportDir
        let knownPrefixes = prefixes.map(\.path)
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "清理全部着色器缓存",
            phase: "正在清理所有图形后端着色器缓存…",
            detail: "Mesa RADV / vkd3d-proton / DXVK / D3DMetal",
            cancellable: false
        )
        let result: Result<ShaderCacheCleanResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let config = Self.makeShaderCacheScanConfig(supportDir: supportDir, extraPrefixPaths: knownPrefixes)
                let res = try ShaderCacheManager.cleanAll(config: config)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Cleaned all shader caches (\(res.removedCount) file(s), freed \(formatByteCount(res.freedBytes)))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "全部清理完成", detail: "释放 \(formatByteCount(res.freedBytes))", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshCache()
    }

    func exportCache(exe: String, destinationURL: URL) async {
        lastError = nil
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "导出着色器缓存",
            phase: "正在归档 \(exe) 着色器缓存…",
            detail: destinationURL.lastPathComponent,
            cancellable: false
        )
        let result: Result<ShaderCacheExportResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let res = try ShaderCacheManager.exportCache(exe: exe, destinationURL: destinationURL)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Exported \(res.exportedFiles.count) file(s) -> \(res.destinationPath) (\(formatByteCount(res.archiveBytes)))"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "导出完成", detail: "\(res.exportedFiles.count) 个文件", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
    }

    func importCache(archiveURL: URL, exe: String) async {
        lastError = nil
        let operationID = operations.start(
            kind: .cacheMaintenance,
            title: "导入着色器缓存",
            phase: "正在校验并解包 \(archiveURL.lastPathComponent)…",
            detail: exe,
            cancellable: false
        )
        let result: Result<ShaderCacheImportResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let res = try ShaderCacheManager.importCache(archiveURL: archiveURL, exe: exe)
                return .success(res)
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let res):
            let msg = "[cache] Imported \(res.importedFiles.count) file(s) into \(res.targetDirectory)"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(id: operationID, phase: "导入完成", detail: "\(res.importedFiles.count) 个文件", progress: 1.0)
            completeOperationWithAutoDismiss(id: operationID)
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
        }
        await refreshCache()
    }

}
