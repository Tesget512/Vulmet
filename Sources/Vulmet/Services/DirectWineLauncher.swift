import AppKit
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import VulmetKit

/// Lightweight one-shot foreground activator for interactive Windows app/game/installer launches.
/// Polls `CGWindowListCopyWindowInfo` at 250 ms intervals for up to 6 seconds matching visible
/// normal-layer windows owned by the container's Wine PID set, activates the first matched process
/// once via `NSRunningApplication.activate(options: [.activateAllWindows])`, and stops immediately.
enum InteractiveWindowActivator {
    static let defaultTimeoutSeconds: TimeInterval = 6.0
    static let pollIntervalNanoseconds: UInt64 = 250_000_000
    static let minWindowWidth: CGFloat = 80
    static let minWindowHeight: CGFloat = 60

    static func snapshotOnScreenWindowNumbers() -> Set<CGWindowID> {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var ids = Set<CGWindowID>()
        for info in list {
            if let num = info[kCGWindowNumber as String] as? NSNumber {
                ids.insert(CGWindowID(num.uint32Value))
            }
        }
        return ids
    }

    private static func findFirstVisibleNormalWindowPID(
        matchingPIDs pids: Set<Int32>,
        excludingWindowNumbers baseline: Set<CGWindowID>
    ) -> Int32? {
        guard !pids.isEmpty else { return nil }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard let ownerNum = info[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let ownerPID = ownerNum.int32Value
            guard ownerPID != selfPID, pids.contains(ownerPID) else { continue }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }
            if let winNum = info[kCGWindowNumber as String] as? NSNumber,
               baseline.contains(CGWindowID(winNum.uint32Value)) {
                continue
            }
            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            if rect.width >= minWindowWidth && rect.height >= minWindowHeight {
                return ownerPID
            }
        }
        return nil
    }

    static func scheduleOneShotActivation(
        prefixPath: String,
        seedPID: Int32? = nil,
        baselineWindowNumbers: Set<CGWindowID> = [],
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds
    ) {
        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty || (seedPID ?? 0) > 0 else { return }
        let maxAttempts = max(1, Int((timeoutSeconds / 0.25).rounded(.up)))
        Task.detached(priority: .utility) {
            for attempt in 0..<maxAttempts {
                if Task.isCancelled { return }
                var candidatePIDs = Set<Int32>()
                if let seedPID, seedPID > 0 {
                    candidatePIDs.insert(seedPID)
                }
                if !trimmedPrefix.isEmpty {
                    for proc in ContainerProcessMonitor.runningProcesses(forPrefix: trimmedPrefix) {
                        candidatePIDs.insert(proc.pid)
                    }
                }
                if let matchedPID = findFirstVisibleNormalWindowPID(
                    matchingPIDs: candidatePIDs,
                    excludingWindowNumbers: baselineWindowNumbers
                ) {
                    await MainActor.run {
                        _ = NSRunningApplication(processIdentifier: matchedPID)?.activate(options: [.activateAllWindows])
                    }
                    return
                }
                if attempt + 1 < maxAttempts {
                    try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
                }
            }
        }
    }
}

private final class NonBlockingPipeReader: @unchecked Sendable {
    private let pipe: Pipe
    private let queue: DispatchQueue
    private var source: DispatchSourceRead?
    private var isClosed = false
    private var isCancelled = false

    init(
        pipe: Pipe,
        queue: DispatchQueue,
        onChunk: @escaping @Sendable (Data) -> Void
    ) {
        self.pipe = pipe
        self.queue = queue
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fd >= 0 else {
            self.isClosed = true
            self.isCancelled = true
            return
        }
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        self.source = readSource
        readSource.setEventHandler { [weak self] in
            guard let self else { return }
            let data = self.drainAvailableOnQueue()
            if !data.isEmpty {
                onChunk(data)
            }
            if self.isClosed && !self.isCancelled {
                self.isCancelled = true
                self.source?.cancel()
                self.source = nil
            }
        }
        readSource.setCancelHandler { [pipe] in
            try? pipe.fileHandleForReading.close()
        }
        readSource.resume()
    }

    private func drainAvailableOnQueue() -> Data {
        guard !isClosed else { return Data() }
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fd >= 0 else {
            isClosed = true
            return Data()
        }
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(fd, base, ptr.count)
            }
            if count > 0 {
                collected.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                isClosed = true
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { break }
                isClosed = true
                break
            }
        }
        return collected
    }

    func drainAndCloseOnQueue() -> Data {
        let trailing = drainAvailableOnQueue()
        isClosed = true
        if !isCancelled {
            isCancelled = true
            source?.cancel()
            source = nil
        }
        return trailing
    }

    func cancel() {
        queue.async {
            _ = self.drainAndCloseOnQueue()
        }
    }
}

/// Event-driven regular log file tailer for Electron/Chromium apps using kqueue (`EVFILT_VNODE`)
/// so neither `stdout` nor `stderr` attaches an anonymous Unix `Pipe()` (which stalls libuv/Chromium
/// under Wine) and no background polling timer wakes up while idle.
private final class RegularFileLogTailer: @unchecked Sendable {
    let fileURL: URL
    private let queue: DispatchQueue
    private var readFD: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var isStopped = false

    init(
        fileURL: URL,
        queue: DispatchQueue,
        onChunk: @escaping @Sendable (Data) -> Void
    ) {
        self.fileURL = fileURL
        self.queue = queue
        let fd = Darwin.open(fileURL.path, O_RDONLY)
        guard fd >= 0 else {
            self.isStopped = true
            return
        }
        self.readFD = fd
        let vnodeSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename],
            queue: queue
        )
        self.source = vnodeSource
        vnodeSource.setEventHandler { [weak self] in
            guard let self else { return }
            let data = self.readNewBytesOnQueue()
            if !data.isEmpty {
                onChunk(data)
            }
        }
        vnodeSource.setCancelHandler {
            Darwin.close(fd)
        }
        vnodeSource.resume()
    }

    private func readNewBytesOnQueue() -> Data {
        guard !isStopped, readFD >= 0 else { return Data() }
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.read(readFD, base, ptr.count)
            }
            if count > 0 {
                collected.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                break
            }
        }
        return collected
    }

    func drainAndStopOnQueue() -> Data {
        let trailing = readNewBytesOnQueue()
        if !isStopped {
            isStopped = true
            readFD = -1
            source?.cancel()
            source = nil
        }
        try? FileManager.default.removeItem(at: fileURL)
        return trailing
    }

    func cancel() {
        queue.async {
            _ = self.drainAndStopOnQueue()
        }
    }
}

// MARK: - Pure Swift Direct Wine Launcher & Isolated AccelVK Runtime Builder

@MainActor
extension BackendService {
    nonisolated static func prepareIsolatedAccelVKRuntimeSync(
        engine: WineEngineInfo,
        accelVKDir: String,
        supportDir: URL
    ) throws -> IsolatedAccelVKRuntimeResult {
        try IsolatedAccelVKRuntimeBuilder.prepare(
            sourceWineRoot: engine.wineRoot,
            sourceRunner: engine.runner,
            sourceFrameworksDir: engine.frameworksDir,
            accelVKDir: accelVKDir,
            cacheBaseDir: supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
        )
    }

    nonisolated static func prepareIsolatedNVKRuntimeSync(
        engine: WineEngineInfo,
        nvkProviderDir: String,
        supportDir: URL
    ) throws -> IsolatedAccelVKRuntimeResult {
        try IsolatedAccelVKRuntimeBuilder.prepareForNVK(
            sourceWineRoot: engine.wineRoot,
            sourceRunner: engine.runner,
            sourceFrameworksDir: engine.frameworksDir,
            nvkProviderDir: nvkProviderDir,
            cacheBaseDir: supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
        )
    }

    func launchDirectWineItem(
        _ item: LibraryItem,
        store: LibraryStore? = nil,
        effectiveBackend: GraphicsBackend,
        steamIPCHandoff: Bool = false
    ) {
        let exe = item.exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exe.isEmpty else {
            lastError = "Executable path is empty."
            return
        }
        guard !item.winePrefix.isEmpty, FileManager.default.fileExists(atPath: item.winePrefix) else {
            lastError = "目标 Wine 容器目录不存在：\(item.winePrefix)"
            return
        }
        let engineLookup = resolveEffectiveEngine(for: item)
        guard let baseEngine = engineLookup.engine else {
            lastError = "未找到可用的 Wine 引擎，请先在「设置 → Wine 引擎」安装或导入 Wine。"
            return
        }

        let accelVKDir = installedLayerPath(for: .accelvk)
        if effectiveBackend == .accelvk && (accelVKDir?.isEmpty ?? true) {
            lastError = "尚未安装 AccelVK，请先在「设置 → 图形转译层」一键安装 AccelVK 三件套。"
            return
        }

        // Snapshot live main-display HiDPI density on MainActor before entering background launch prep
        // so `.auto` Steam UI scaling only applies Retina scaling on true HiDPI displays.
        let hostDisplayIsHiDPI = HostDisplayMetrics.currentMainScreen().isHiDPI
        let itemID = item.id
        let sessionStartedAt = Date()
        lastError = nil
        detectedMissingVerbs = []
        detectedLocaleEmulatorHint = false

        let hudSettings = hudManager.effectiveSettings(for: item.hudOverride)
        let baseFSR4Config = globalFSR4Config

        let sessionTeeWriter: SessionLogTeeWriter? = {
            let debugEnv = ProcessInfo.processInfo.environment
            let explicitFile = debugEnv["VULMET_SESSION_LOG_FILE"]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let targetURL: URL?
            if !explicitFile.isEmpty {
                targetURL = URL(fileURLWithPath: explicitFile)
            } else if let dirRaw = debugEnv["VULMET_SESSION_LOG_DIR"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !dirRaw.isEmpty {
                let sanitizedTitle = item.title
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: " ", with: "_")
                let name = "\(sanitizedTitle.isEmpty ? "session" : sanitizedTitle)-\(itemID.uuidString.prefix(8)).log"
                targetURL = URL(fileURLWithPath: dirRaw, isDirectory: true).appendingPathComponent(name)
            } else {
                targetURL = nil
            }
            guard let targetURL else { return nil }
            do {
                let writer = try SessionLogTeeWriter(fileURL: targetURL)
                writer.append("[Vulmet Direct] Preparing \(effectiveBackend.rawValue) runtime...\n")
                return writer
            } catch {
                fputs("[Vulmet Debug] Failed to open session log tee file \(targetURL.path): \(error.localizedDescription)\n", stderr)
                return nil
            }
        }()
        if let prevTee = sessionLogTeeWriters.removeValue(forKey: itemID) {
            prevTee.close()
        }
        if let sessionTeeWriter {
            sessionLogTeeWriters[itemID] = sessionTeeWriter
        }

        appSessions[itemID] = AppRunSession(
            id: itemID,
            title: item.title,
            isRunning: true,
            startedAt: sessionStartedAt,
            endedAt: nil,
            exitCode: nil,
            log: "[Vulmet Direct] Preparing \(effectiveBackend.rawValue) runtime...\n"
        )
        sessionOrder.removeAll { $0 == itemID }
        sessionOrder.append(itemID)
        activeLogFilterID = itemID
        lastLaunchedItem = item
        store?.markLaunched(id: itemID)

        let standardizedPrefixPath = URL(fileURLWithPath: item.winePrefix, isDirectory: true).standardizedFileURL.path
        let prefixSummary = prefixes.first(where: {
            URL(fileURLWithPath: $0.path, isDirectory: true).standardizedFileURL.path == standardizedPrefixPath
        })
        let fallbackRetina = prefixSummary?.retinaMode ?? false
        let fallbackDPI = prefixSummary?.dpi ?? 96
        var appModesInPrefixAtLaunch: [AppHiDPIMode] = [item.hiDPIMode]
        if let store {
            for entry in store.items where entry.id != item.id {
                let entryPrefix = URL(fileURLWithPath: entry.winePrefix, isDirectory: true).standardizedFileURL.path
                if entryPrefix == standardizedPrefixPath {
                    appModesInPrefixAtLaunch.append(entry.hiDPIMode)
                }
            }
        }
        if let steamCfg = loadSteamClientConfig(),
           ContainerProcessMonitor.normalizePrefixPath(managedSteamPrefixURL.path) == ContainerProcessMonitor.normalizePrefixPath(standardizedPrefixPath) {
            appModesInPrefixAtLaunch.append(steamCfg.hiDPIMode)
        }
        let capturedAppModesInPrefix = appModesInPrefixAtLaunch
        let steamAntiFlickerOn = item.isManagedSteamClient
            ? item.steamAntiFlicker
            : (globalSteamAntiFlicker && item.steamAntiFlicker)
        let steamUIScaleMode = item.steamUIScaleOverride ?? globalSteamUIScale
        let supportDir = vulmetSupportDir
        let bundleResURL = Bundle.main.resourceURL
        let vkd3dDir = installedLayerPath(for: .vkd3dProton)
        let dxvkUpstreamDir = installedLayerPath(for: .dxvkUpstream)
        let accelVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })?.version
        let vkd3dVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.vkd3dProton.rawValue })?.version
        let dxvkVer = graphicsLayers.first(where: { $0.kind == ManagedLayerKind.dxvkUpstream.rawValue })?.version
        let d3dMetalRT = resolvedRuntimePath
        let preCmd = item.preLaunchCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let splitArgs = splitShellArgs(item.arguments)
        let requestedBackendKind = GraphicsBackendKind(rawValue: effectiveBackend.rawValue) ?? .wine
        let steamGameAppID: String? = item.isSteamGame ? item.resolvedSteamAppID : nil
        let isSteamLaunch = SteamCompat.isSteamExecutable(exe)
        let hasAMDRDNA = rdnaDetection.isAMDRDNA
        let hasNVIDIAGPU = nvidiaDetection.hasNVIDIAGPU
        let capturedNVKInspection = nvkInspection
        let capturedPreferredVendor = preferredDiscreteGPUVendor
        let hasD3DMetal = isD3DMetalAvailable
        let hasDXVKMacOS = installedLayerPath(for: .dxvk) != nil
        let hasDXMT = installedLayerPath(for: .dxmt) != nil
        let installedLayerKindSet = installedLayerKinds
        let steamBackendDecision: (effective: GraphicsBackendKind, promotionReason: String?) = isSteamLaunch
            ? SteamCompat.resolveEffectiveSteamBackend(
                requested: requestedBackendKind,
                hasAMDRDNA: hasAMDRDNA,
                accelVKInstalled: accelVKDir != nil,
                dxvkUpstreamInstalled: dxvkUpstreamDir != nil,
                d3dMetalAvailable: hasD3DMetal,
                dxvkInstalled: hasDXVKMacOS,
                dxmtInstalled: hasDXMT,
                hasNVIDIAGPU: hasNVIDIAGPU,
                nvidiaNVKReady: capturedNVKInspection.isUsableForLaunch,
                preferredDiscreteVendor: capturedPreferredVendor
            )
            : (requestedBackendKind, nil)
        let backendKind: GraphicsBackendKind
        let legacyBackendFallbackNote: String?
        if !isSteamLaunch && (steamBackendDecision.effective == .dxvk || steamBackendDecision.effective == .dxmt) {
            let resolved = BackendCompatibility.resolve(
                containerKind: .wine,
                requested: steamBackendDecision.effective.rawValue,
                installedLayers: installedLayerKindSet,
                d3dMetalAvailable: hasD3DMetal
            )
            backendKind = resolved.effective
            legacyBackendFallbackNote = "[Vulmet Graphics] Fallback from retired legacy backend \(steamBackendDecision.effective.rawValue) -> \(backendKind.rawValue)"
        } else {
            backendKind = steamBackendDecision.effective
            legacyBackendFallbackNote = nil
        }
        let steamBackendPromotionNote: String? = steamBackendDecision.promotionReason.map { reason in
            "[Vulmet Steam] Auto-promoted Steam CEF runtime backend: \(requestedBackendKind.rawValue) -> \(backendKind.rawValue) (\(reason))"
        }
        if isSteamLaunch {
            SteamLifecycleGuard.shared.registerSteamPrefix(
                prefixPath: item.winePrefix,
                wineRoot: baseEngine.wineRoot,
                frameworksDir: baseEngine.frameworksDir
            )
        }

        Task<Void, Never>.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var baseEnv = ProcessInfo.processInfo.environment
            SteamCompat.stripInheritedProxyEnvironment(from: &baseEnv)

            var launchWineRoot = baseEngine.wineRoot
            var launchFWDir = baseEngine.frameworksDir
            var launchWineBin = baseEngine.runner
            let baseWineserverPath = URL(fileURLWithPath: baseEngine.wineRoot, isDirectory: true)
                .appendingPathComponent("bin/wineserver").path

            // If the container's effective engine changed since last boot, smoothly run `wineboot -u`
            // before launching so system DLLs match the new engine while preserving all prefix data.
            if !steamIPCHandoff {
                _ = Self.runWinebootUpdateIfNeededSync(
                    prefixPath: item.winePrefix,
                    effectiveEngine: baseEngine,
                    forceRun: false
                ) { logLine in
                    Task { @MainActor [weak self] in
                        self?.appendConsole(logLine)
                        self?.appendSessionLog(itemID: itemID, text: logLine + "\n")
                    }
                }
            }

            if backendKind == .wine, let fwDir = baseEngine.frameworksDir, !fwDir.isEmpty {
                let cacheBase = supportDir.appendingPathComponent("RuntimeCache", isDirectory: true)
                if let cleanFW = try? IsolatedAccelVKRuntimeBuilder.prepareMoltenVKFreeFrameworks(
                    sourceFrameworksDir: fwDir,
                    cacheBaseDir: cacheBase
                ) {
                    launchFWDir = cleanFW
                }
            }

            let existingPrefixProcsBeforeLaunch = ContainerProcessMonitor.runningProcesses(forPrefix: item.winePrefix)
            var prefixHadRunningProcesses = !existingPrefixProcsBeforeLaunch.isEmpty
            var accelVKRestoreNote: String? = nil
            var nvkRestoreNote: String? = nil
            var nvkPreflightLog: String? = nil

            let containerNVKNativeHUD = ContainerNVKPolicy.readNativeHUD(prefixPath: item.winePrefix)
            let containerNVKDLSS = ContainerNVKPolicy.readDLSSEnabled(prefixPath: item.winePrefix)
            let containerNVKMacDrvShim = ContainerNVKPolicy.readMacDrvInputShimEnabled(prefixPath: item.winePrefix)
            let effectiveNVKNativeHUD = item.options.nvkNativeHUD || containerNVKNativeHUD
            let effectiveNVKDLSS = (item.options.nvkDLSSEnabled || containerNVKDLSS) && capturedNVKInspection.supportsDLSS
            let effectiveNVKMacDrvShim = item.options.nvkMacDrvInputShimEnabled && containerNVKMacDrvShim

            // Switching away from NVIDIA NVK: restore NVK DLLs & NGXCore registry before any other backend runs.
            if backendKind != .nvidiaNVK && NVIDIANVKPrefixDeployment.hasActiveDeployment(at: item.winePrefix) {
                if prefixHadRunningProcesses {
                    if backendKind == .accelvk || backendKind == .d3dmetal {
                        let errMsg = "目标容器内仍有正在运行的 NVIDIA NVK 进程，无法在运行中清理 NVK DLL；请先停止该容器内运行中的应用后再切换至 \(backendKind.rawValue)。"
                        await MainActor.run {
                            self.appendSessionLog(itemID: itemID, text: "[Vulmet NVK] ERROR: \(errMsg)\n")
                            self.lastError = errMsg
                            if var s = self.appSessions[itemID] {
                                s.isRunning = false
                                s.exitCode = 1
                                s.endedAt = Date()
                                self.appSessions[itemID] = s
                            }
                        }
                        return
                    }
                    nvkRestoreNote = "[Vulmet NVK] Warning: deferred NVK DLL restore while container has active process(es)."
                } else {
                    do {
                        let restored = try Self.restoreNVKPrefixSync(
                            prefixPath: item.winePrefix,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                        if restored.didChange {
                            nvkRestoreNote = "[Vulmet NVK] Cleaned up NVK prefix DLLs before \(backendKind.rawValue) launch (restored=\(restored.restoredFromBackupCount), removed=\(restored.removedDeployedCount), restoredNGX=\(restored.restoredNGXRegistry))"
                        }
                    } catch {
                        let errMsg = "切换至 \(backendKind.rawValue) 前清理 NVK 残留 DLL 失败：\(error.localizedDescription)"
                        await MainActor.run {
                            self.appendSessionLog(itemID: itemID, text: "[Vulmet NVK] ERROR: \(errMsg)\n")
                            self.lastError = errMsg
                            if var s = self.appSessions[itemID] {
                                s.isRunning = false
                                s.exitCode = 1
                                s.endedAt = Date()
                                self.appSessions[itemID] = s
                            }
                        }
                        return
                    }
                }
            }

            if backendKind == .accelvk, let accelDir = accelVKDir {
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
                    if patchedVKD3D.didUpgrade {
                        let upgradeReason = patchedVKD3D.reason ?? "upgrade"
                        let newVer = patchedVKD3D.version
                        Task { @MainActor [weak self] in
                            self?.appendSessionLog(
                                itemID: itemID,
                                text: "[Vulmet AccelVK] Auto-upgraded vkd3d-proton layer (\(upgradeReason)): \(vkd3dVer ?? "none") -> \(newVer) (allow_fl_without_sparse default; emulate_tiled_resources opt-in)\n"
                            )
                            await self?.refreshLayers()
                        }
                    }
                }
                // Ensure vkd3d-proton / DXVK DLLs are deployed and kept in sync when managed layers update
                let syncCheck = AccelVKDeploymentSyncPolicy.evaluate(
                    prefixPath: item.winePrefix,
                    installedAccelVKVersion: accelVer,
                    installedVKD3DVersion: effectiveVKD3DVer,
                    installedDXVKVersion: dxvkVer,
                    vkd3dDir: effectiveVKD3DDir,
                    dxvkDir: dxvkUpstreamDir,
                    requireManifest: true,
                    verifyRegistryOverrides: true
                )
                if syncCheck.needsRedeploy,
                   (effectiveVKD3DDir != nil || dxvkUpstreamDir != nil) {
                    let reason = syncCheck.reason ?? "sync"
                    let syncedVKD3DVer = effectiveVKD3DVer
                    do {
                        let copiedCount = try Self.deployAccelVKDLLsSync(
                            prefixPath: item.winePrefix,
                            vkd3dDir: effectiveVKD3DDir,
                            dxvkDir: dxvkUpstreamDir,
                            accelvkVersion: accelVer,
                            vkd3dVersion: effectiveVKD3DVer,
                            dxvkVersion: dxvkVer,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                        Task { @MainActor [weak self] in
                            self?.appendSessionLog(
                                itemID: itemID,
                                text: "[Vulmet AccelVK] Auto-synced prefix DLLs (\(reason), \(copiedCount) files): vkd3d=\(syncedVKD3DVer ?? "-") dxvk=\(dxvkVer ?? "-") accelvk=\(accelVer ?? "-")\n"
                            )
                        }
                    } catch {
                        let errMsg = "AccelVK DLL 同步失败（\(reason)）：\(error.localizedDescription)"
                        await MainActor.run {
                            self.appendSessionLog(itemID: itemID, text: "[Vulmet AccelVK] ERROR: \(errMsg)\n")
                            self.lastError = errMsg
                            if var s = self.appSessions[itemID] {
                                s.isRunning = false
                                s.exitCode = 1
                                s.endedAt = Date()
                                self.appSessions[itemID] = s
                            }
                        }
                        return
                    }
                }
                do {
                    let isolated = try Self.prepareIsolatedAccelVKRuntimeSync(
                        engine: baseEngine,
                        accelVKDir: accelDir,
                        supportDir: supportDir
                    )
                    launchWineRoot = isolated.wineRoot
                    launchFWDir = isolated.frameworksDir
                    launchWineBin = isolated.wineBinary
                } catch {
                    await MainActor.run {
                        self.appendSessionLog(itemID: itemID, text: "[Vulmet] ERROR: \(error.localizedDescription)\n")
                        self.lastError = error.localizedDescription
                        if var s = self.appSessions[itemID] {
                            s.isRunning = false
                            s.exitCode = 1
                            s.endedAt = Date()
                            self.appSessions[itemID] = s
                        }
                    }
                    return
                }
            } else if AccelVKPrefixDeployment.hasActiveDeployment(at: item.winePrefix) {
                if prefixHadRunningProcesses {
                    if backendKind == .d3dmetal || backendKind == .nvidiaNVK {
                        let errMsg = "目标容器内仍有正在运行的 AccelVK 进程，无法在运行中还原系统 DLL；请先停止该容器内运行中的应用后再切换至 \(backendKind.rawValue)，或使用独立容器。"
                        await MainActor.run {
                            self.appendSessionLog(itemID: itemID, text: "[Vulmet AccelVK] ERROR: \(errMsg)\n")
                            self.lastError = errMsg
                            if var s = self.appSessions[itemID] {
                                s.isRunning = false
                                s.exitCode = 1
                                s.endedAt = Date()
                                self.appSessions[itemID] = s
                            }
                        }
                        return
                    }
                    accelVKRestoreNote = "[Vulmet AccelVK] Warning: deferred prefix DLL restore while container has active process(es); relying on explicit \(backendKind.rawValue) builtin overrides."
                } else {
                    do {
                        let restored = try Self.restoreAccelVKPrefixSync(
                            prefixPath: item.winePrefix,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                        if restored.didChange {
                            accelVKRestoreNote = "[Vulmet AccelVK] Restored prefix DLLs before \(backendKind.rawValue) launch (restored=\(restored.restoredFromBackupCount), removed=\(restored.removedDeployedCount), clearedOverrides=\(restored.removedOverrides.count))"
                        }
                    } catch {
                        let errMsg = "切换至 \(backendKind.rawValue) 前还原 AccelVK DLL 失败：\(error.localizedDescription)"
                        if backendKind == .d3dmetal || backendKind == .nvidiaNVK {
                            await MainActor.run {
                                self.appendSessionLog(itemID: itemID, text: "[Vulmet AccelVK] ERROR: \(errMsg)\n")
                                self.lastError = errMsg
                                if var s = self.appSessions[itemID] {
                                    s.isRunning = false
                                    s.exitCode = 1
                                    s.endedAt = Date()
                                    self.appSessions[itemID] = s
                                }
                            }
                            return
                        }
                        accelVKRestoreNote = "[Vulmet AccelVK] Warning: \(errMsg)"
                    }
                }
            }

            if backendKind == .nvidiaNVK {
                guard capturedNVKInspection.isUsableForLaunch,
                      let nvkRoot = capturedNVKInspection.rootPath,
                      let nvkRuntimeID = capturedNVKInspection.runtimeID else {
                    let errMsg: String
                    switch capturedNVKInspection.readiness {
                    case .driverNotLoaded:
                        errMsg = "检测到 NVIDIA NVK Provider 文件，但系统未加载 NVAccel/NVRM 驱动内核扩展，无法启动 NVK。"
                    case .providerIncomplete(let missing):
                        errMsg = "NVIDIA NVK Provider 缺少关键文件（\(missing.joined(separator: ", "))），请更新或重新安装上游驱动。"
                    default:
                        errMsg = "未检测到可用的 NVIDIA NVK 运行时（/Library/GPUBundles/nvmtl/wine），请在「设置 → 图形转译层」检查状态。"
                    }
                    await MainActor.run {
                        self.appendSessionLog(itemID: itemID, text: "[Vulmet NVK] ERROR: \(errMsg)\n")
                        self.lastError = errMsg
                        if var s = self.appSessions[itemID] {
                            s.isRunning = false
                            s.exitCode = 1
                            s.endedAt = Date()
                            self.appSessions[itemID] = s
                        }
                    }
                    return
                }

                let syncCheck = NVIDIANVKPrefixDeployment.evaluateSync(
                    prefixPath: item.winePrefix,
                    providerRoot: nvkRoot,
                    runtimeID: nvkRuntimeID,
                    wantD3D12: capturedNVKInspection.supportsD3D12,
                    wantDLSS: effectiveNVKDLSS
                )
                if syncCheck.needsRedeploy {
                    let reason = syncCheck.reason ?? "sync"
                    do {
                        let deployed = try Self.deployNVKDLLsSync(
                            prefixPath: item.winePrefix,
                            providerRoot: nvkRoot,
                            enableD3D12: capturedNVKInspection.supportsD3D12,
                            enableDLSS: effectiveNVKDLSS,
                            wineBinaryPath: baseEngine.runner,
                            wineserverPath: baseWineserverPath,
                            frameworksDir: baseEngine.frameworksDir
                        )
                        Task { @MainActor [weak self] in
                            self?.appendSessionLog(
                                itemID: itemID,
                                text: "[Vulmet NVK] Synced prefix DLLs (\(reason), \(deployed.deployedCount) files, removedStale=\(deployed.removedStaleCount)): runtime=\(nvkRuntimeID) d3d12=\(deployed.manifest.d3d12Deployed) dlss=\(deployed.manifest.dlssDeployed)\n"
                            )
                        }
                    } catch {
                        let errMsg = "NVIDIA NVK DLL 同步失败（\(reason)）：\(error.localizedDescription)"
                        await MainActor.run {
                            self.appendSessionLog(itemID: itemID, text: "[Vulmet NVK] ERROR: \(errMsg)\n")
                            self.lastError = errMsg
                            if var s = self.appSessions[itemID] {
                                s.isRunning = false
                                s.exitCode = 1
                                s.endedAt = Date()
                                self.appSessions[itemID] = s
                            }
                        }
                        return
                    }
                }

                do {
                    let isolatedNVK = try Self.prepareIsolatedNVKRuntimeSync(
                        engine: baseEngine,
                        nvkProviderDir: nvkRoot,
                        supportDir: supportDir
                    )
                    launchWineRoot = isolatedNVK.wineRoot
                    launchFWDir = isolatedNVK.frameworksDir
                    launchWineBin = isolatedNVK.wineBinary
                } catch {
                    await MainActor.run {
                        self.appendSessionLog(itemID: itemID, text: "[Vulmet NVK] ERROR: \(error.localizedDescription)\n")
                        self.lastError = error.localizedDescription
                        if var s = self.appSessions[itemID] {
                            s.isRunning = false
                            s.exitCode = 1
                            s.endedAt = Date()
                            self.appSessions[itemID] = s
                        }
                    }
                    return
                }
            }

            let mesaCache = backendKind == .nvidiaNVK
                ? ShaderCacheManager.defaultNVKMesaCacheRoot()
                : ShaderCacheManager.defaultMesaCacheRoot()
            let vkd3dCache = backendKind == .nvidiaNVK
                ? ShaderCacheManager.defaultNVKVKD3DCacheRoot()
                : ShaderCacheManager.defaultVKD3DCacheRoot()

            var displaySyncNote: String? = nil
            var appHiDPISyncNote: String? = nil
            var audioRepairNote: String? = nil
            var steamInhibitClearedNote: String? = nil
            var steamGPUAccelNote: String? = nil
            var steamWebHelperOverrideNote: String? = nil
            var steamScaleNote: String? = nil
            var steamNativeConflictNote: String? = nil
            var fontLinkHealNote: String? = nil
            var proxySyncNote: String? = nil
            var gpuMetadataNote: String? = nil
            var crashDialogNote: String? = nil
            let systemProxy = Self.resolveSystemProxySync()
            let containerProxyMode = ContainerProxyPolicy.read(prefixPath: item.winePrefix)
            let effectiveProxyMode = ContainerProxyPolicy.effectiveMode(
                itemOverride: item.networkProxyMode,
                containerMode: containerProxyMode
            )
            let hostsStatus = SteamCompat.inspectHostsFile()
            let effectiveAppProxy = systemProxy.resolvedForContainer(
                mode: effectiveProxyMode,
                hostsStatus: hostsStatus,
                userEnv: item.customEnv
            )
            var prefixRetina = fallbackRetina
            var prefixDPI = fallbackDPI
            let isSteamExe = SteamCompat.isSteamExecutable(exe)
            let steamWebViewPolicy = SteamWebViewPolicy.resolve(
                backend: backendKind,
                antiFlickerEnabled: steamAntiFlickerOn
            )
            if isSteamExe && SteamCompat.detectNativeMacOSSteamRunning() {
                steamNativeConflictNote = "[Vulmet Steam] Notice: Native macOS Steam (steam_osx) is currently running; logging into the same Steam account concurrently can trigger 'Session Replaced' disconnects. Consider quitting native Steam first."
            }
            let baselineNonSteamPIDs: Set<Int32>
            let steamGameInstallDirName: String?
            if let steamGameAppID {
                baselineNonSteamPIDs = Set(
                    existingPrefixProcsBeforeLaunch
                        .filter { !$0.isSteamProcess && !$0.isWineService }
                        .map(\.pid)
                )
                if let steamRoot = SteamIsolationManager.findSteamRoot(in: item.winePrefix),
                   let installDir = SteamArtworkResolver.resolveGameInstallDirectory(
                       appID: steamGameAppID,
                       steamRoot: steamRoot,
                       prefixPath: item.winePrefix
                   ) {
                    steamGameInstallDirName = installDir.lastPathComponent
                } else {
                    steamGameInstallDirName = nil
                }
            } else {
                baselineNonSteamPIDs = []
                steamGameInstallDirName = nil
            }

            // Synchronize container-level High Resolution Mode (`RetinaMode="N"` or `"Y"`) into
            // `user.reg` on every non-IPC launch without ever modifying macOS system HiDPI.
            // Always sync Windows registry proxy channels (WinINet, DefaultConnectionSettings,
            // and 64/32-bit WinHTTP) even on Steam IPC handoff so child games spawned by an
            // already-running Steam still observe live macOS system proxy toggles.
            if let didSyncProxy = try? WineRegistryEditor.syncInternetSettingsProxy(
                prefixPath: item.winePrefix,
                proxy: effectiveAppProxy,
                wineBinaryPath: baseEngine.runner,
                wineserverPath: baseWineserverPath,
                frameworksDir: baseEngine.frameworksDir
            ), didSyncProxy {
                proxySyncNote = effectiveAppProxy.isEnabled
                    ? "[Vulmet Proxy] mode=\(effectiveProxyMode.rawValue) Synced WinINet + DefaultConnectionSettings + WinHTTP ProxyEnable=1 ProxyServer=\(effectiveAppProxy.windowsProxyServerValue() ?? "") ProxyOverride=\(effectiveAppProxy.windowsProxyOverrideValue())"
                    : "[Vulmet Proxy] mode=\(effectiveProxyMode.rawValue) Reset WinINet + DefaultConnectionSettings + WinHTTP ProxyEnable=0 (direct networking)"
            }

            if let supplementedGPU = try? WineRegistryEditor.syncDisplayDriverMetadata(
                prefixPath: item.winePrefix,
                isAccelVK: backendKind == .accelvk,
                forceClassResync: steamIPCHandoff,
                wineBinaryPath: baseEngine.runner,
                wineserverPath: baseWineserverPath,
                frameworksDir: baseEngine.frameworksDir
            ), !supplementedGPU.isEmpty {
                gpuMetadataNote = "[Vulmet GPU] Supplemented Display Class registry metadata: \(supplementedGPU.joined(separator: ", "))"
            }

            // IPC-safe idempotent Steam health checks (run even when steamIPCHandoff == true):
            // 1. Keep ShowCrashDialog=0 so helper crashes never block Steam behind a modal dialog.
            // 2. Keep single-source-of-truth SteamWebViewPolicy synced via `wine reg add/delete`.
            if isSteamExe || steamGameAppID != nil {
                if (try? WineRegistryEditor.ensureCrashDialogDisabled(
                    prefixPath: item.winePrefix,
                    wineBinaryPath: baseEngine.runner,
                    wineserverPath: baseWineserverPath,
                    frameworksDir: baseEngine.frameworksDir
                )) == true {
                    crashDialogNote = "[Vulmet Steam] Disabled blocking WineDbg crash dialog (ShowCrashDialog=0) so steamwebhelper can auto-recover without freezing"
                }
                if let applyRes = try? SteamWebViewPolicyApplier.apply(
                    steamWebViewPolicy,
                    prefixPath: item.winePrefix,
                    wineBinaryPath: baseEngine.runner,
                    wineserverPath: baseWineserverPath,
                    frameworksDir: baseEngine.frameworksDir
                ) {
                    let pairsSummary = steamWebViewPolicy.registryDwordPairs
                        .map { "\($0.name)=\($0.value)" }
                        .joined(separator: ", ")
                    steamGPUAccelNote = "[Vulmet Steam] Policy=\(steamWebViewPolicy.mode.rawValue) (\(pairsSummary), regCmd=\(applyRes.usedWineRegistryCommand), modified=\(applyRes.didModifyRegistry))"
                    if !applyRes.clearedStaleBuiltinOverrides.isEmpty {
                        steamWebHelperOverrideNote = "[Vulmet Steam] Cleared conflicting builtin AppDefaults\\steamwebhelper.exe\\DllOverrides (\(applyRes.clearedStaleBuiltinOverrides.joined(separator: ", ")))"
                    }
                }
            }

            if !steamIPCHandoff {
                if let healedFontLinks = try? WineFontManager.healStaleFontLinksIfNeeded(
                    prefixPath: item.winePrefix,
                    wineBinaryPath: baseEngine.runner,
                    wineserverPath: baseWineserverPath,
                    frameworksDir: baseEngine.frameworksDir
                ), healedFontLinks > 0 {
                    fontLinkHealNote = "[Vulmet Fonts] Healed \(healedFontLinks) stale FontLink\\SystemLink entry(ies) to installed pan-CJK font"
                }
                // Only direct-edit `user.reg` for audio repair when the prefix has no active
                // `wineserver`/processes; otherwise live `wineserver` owns the registry in memory.
                if !prefixHadRunningProcesses,
                   let audioRepair = try? PrefixAudioHealthInspector.repair(prefixPath: item.winePrefix),
                   audioRepair.didChange {
                    var parts: [String] = []
                    if !audioRepair.removedOverrides.isEmpty {
                        parts.append("removed \(audioRepair.removedOverrides.count) stale native FAudio/XAudio2 override(s)")
                    }
                    if audioRepair.resetAudioDriverKey {
                        parts.append("reset invalid Wine Audio driver key to CoreAudio default")
                    }
                    audioRepairNote = "[Vulmet Audio] Auto-repaired prefix audio: \(parts.joined(separator: "; "))"
                }
                if let synced = try? ContainerDisplayPolicy.syncRetinaModeOnLaunch(
                    prefixPath: item.winePrefix,
                    fallbackRetinaMode: fallbackRetina,
                    fallbackDPI: fallbackDPI,
                    wineBinaryPath: baseEngine.runner,
                    wineserverPath: baseWineserverPath,
                    frameworksDir: baseEngine.frameworksDir
                ) {
                    prefixRetina = synced.retinaMode
                    prefixDPI = synced.dpi
                    if synced.didSyncRegistry {
                        displaySyncNote = "[Vulmet Display] Synced user.reg [Software\\Wine\\Mac Driver] RetinaMode=\(synced.retinaMode ? "Y" : "N") (DPI \(synced.dpi))"
                    }
                } else if let liveDisplay = SteamCompat.readPrefixDisplaySettings(prefixPath: item.winePrefix) {
                    prefixRetina = liveDisplay.retinaMode
                    prefixDPI = liveDisplay.dpi
                }
            } else if let liveDisplay = SteamCompat.readPrefixDisplaySettings(prefixPath: item.winePrefix) {
                prefixRetina = liveDisplay.retinaMode
                prefixDPI = liveDisplay.dpi
            }

            // Synchronize per-application `AppDefaults\<exe>\Mac Driver\RetinaMode` (even on Steam IPC
            // handoff so an already-running Steam spawns the game with the latest HiDPI override).
            do {
                let targetExeNames = ContainerDisplayPolicy.resolveTargetExecutableNames(
                    exePath: exe,
                    steamAppID: steamGameAppID,
                    prefixPath: item.winePrefix
                )
                let ensureExplorerRetina = ContainerDisplayPolicy.shouldForceExplorerRetina(
                    containerRetinaMode: prefixRetina,
                    appModesInContainer: capturedAppModesInPrefix
                )
                if !targetExeNames.isEmpty {
                    let syncedExes = try WineRegistryEditor.syncAppRetinaMode(
                        prefixPath: item.winePrefix,
                        executableNames: targetExeNames,
                        mode: item.hiDPIMode,
                        ensureExplorerRetina: ensureExplorerRetina,
                        wineBinaryPath: baseEngine.runner,
                        wineserverPath: baseWineserverPath,
                        frameworksDir: baseEngine.frameworksDir
                    )
                    if item.hiDPIMode != .followContainer || ensureExplorerRetina {
                        let val = item.hiDPIMode.registryRetinaValue ?? "follow"
                        appHiDPISyncNote = "[Vulmet Display] Per-app HiDPI (\(item.hiDPIMode.rawValue)): AppDefaults[\(syncedExes.joined(separator: ", "))]\\Mac Driver\\RetinaMode=\(val) (containerRetina=\(prefixRetina ? "Y" : "N"), explorerRetina=\(ensureExplorerRetina))"
                    }
                }
            } catch {
                appHiDPISyncNote = "[Vulmet Display] Warning: per-app RetinaMode sync failed: \(error.localizedDescription)"
            }

            if isSteamExe && !steamIPCHandoff {
                // Only sync container-wide `LogPixels` when the container explicitly enabled
                // High Resolution Mode (`RetinaMode="Y"`). When `RetinaMode="N"`, avoid forcing
                // `LogPixels=144` into the game container (prevents Wine 10/11 DPI awareness
                // conflicts while keeping Steam UI scaling controllable via env/CLI flags).
                if let targetDPI = ContainerDisplayPolicy.resolvedSteamLaunchRegistryDPI(
                    retinaEnabled: prefixRetina,
                    scaleMode: steamUIScaleMode,
                    currentPrefixDPI: prefixDPI
                ) {
                    try? WineRegistryEditor.applyDPI(
                        prefixPath: item.winePrefix,
                        dpi: targetDPI,
                        wineBinaryPath: baseEngine.runner,
                        wineserverPath: baseWineserverPath,
                        frameworksDir: baseEngine.frameworksDir
                    )
                    prefixDPI = targetDPI
                }
                if let steamRoot = SteamIsolationManager.findSteamRoot(in: item.winePrefix),
                   (try? SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRoot)) == true {
                    steamInhibitClearedNote = "[Vulmet Steam] Cleared stale BootStrapperInhibitAll from Steam.cfg because steamui.dll is missing (allowing initial Steam self-update)."
                }
            }

            let rawCwd = item.workingDir.trimmingCharacters(in: .whitespacesAndNewlines)
            let workDir = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
                workingDir: rawCwd.isEmpty ? nil : rawCwd,
                exePath: exe,
                prefixPath: item.winePrefix
            )

            let isElectronApp = ChromiumCompatibility.isElectronOrChromiumApp(
                exePath: exe,
                mode: item.chromiumCompatMode,
                prefixPath: item.winePrefix
            )

            let proxyDiscovery = WineLaunchEnvironment.detectAppLocalProxyDetails(
                exePath: exe,
                prefixPath: item.winePrefix,
                workingDir: workDir
            )

            var gamepadOverrideNote: String? = nil
            if let overrideMode = item.gamepadMode {
                do {
                    try WineRegistryEditor.applyGamepadMode(
                        prefixPath: item.winePrefix,
                        mode: overrideMode,
                        wineBinaryPath: baseEngine.runner,
                        wineserverPath: baseWineserverPath,
                        frameworksDir: baseEngine.frameworksDir
                    )
                    gamepadOverrideNote = "[Vulmet Input] Applied per-game WineBus gamepad mode=\(overrideMode.rawValue)"
                } catch {
                    gamepadOverrideNote = "[Vulmet Input] Note: could not write WineBus gamepad mode (\(error.localizedDescription))"
                }
            }

            var effectiveUserEnv = item.customEnv
            var effectiveUserDLLOverrides = item.dllOverrides
            var fsr4ExtraWineDLLPaths: [String] = []
            if backendKind == .accelvk, !isSteamExe, let accelDir = accelVKDir {
                let effectiveFSR4Config = item.fsr4Config ?? baseFSR4Config
                let gameDirForScan = workDir ?? URL(fileURLWithPath: exe).deletingLastPathComponent().path
                if effectiveFSR4Config.mode == .off {
                    // If user disabled FSR 4 on a game where Vulmet previously deployed OptiScaler, restore cleanly.
                    if OptiScalerDeploymentManager.isDeployed(gameDir: gameDirForScan, exePath: exe) != nil {
                        _ = try? OptiScalerDeploymentManager.restore(gameDir: gameDirForScan, exePath: exe)
                    }
                } else if let fsr4Probe = try? VulkanFSR4CapabilityProbe.probe(accelVKDir: accelDir, allowIGPU: effectiveFSR4Config.allowIGPU),
                          fsr4Probe.tier.isSupported {
                    let upscalerProfile = GameUpscalerScanner.scan(gameDir: gameDirForScan, exePath: exe)
                    let effMode = GameUpscalerScanner.resolveEffectiveMode(
                        config: effectiveFSR4Config,
                        gameProfile: upscalerProfile,
                        probe: fsr4Probe
                    )
                    if effMode != .disabled {
                        // Stage open-source amdxc64.dll into prefix system32 (keep refreshed if bundled shim updated)
                        if let shimPath = FSR4RuntimeManager.resolvedShimDLLPath(supportDir: supportDir) {
                            let sys32Shim = URL(fileURLWithPath: item.winePrefix)
                                .appendingPathComponent("drive_c/windows/system32/amdxc64.dll")
                            try? FileManager.default.removeItem(at: sys32Shim)
                            try? FileManager.default.copyItem(atPath: shimPath, toPath: sys32Shim.path)
                        }
                        if effMode == .optiscaler,
                           FSR4RuntimeManager.resolvedOptiScalerDir(supportDir: supportDir) != nil {
                            _ = try? OptiScalerDeploymentManager.apply(
                                gameDir: gameDirForScan,
                                exePath: exe,
                                supportDir: supportDir,
                                config: effectiveFSR4Config,
                                probe: fsr4Probe
                            )
                        }
                        let providerPath = effectiveFSR4Config.customAmdxcffx64Path
                            ?? FSR4RuntimeManager.resolvedAmdxcffx64Path(supportDir: supportDir)
                        let providerSupports412 = (effectiveFSR4Config.customAmdxcffx64Path != nil)
                            || FSR4RuntimeManager.resolvedAmdxcffx64SupportsRDNA2_412(supportDir: supportDir)
                        let ffx412Dir = FSR4RuntimeManager.resolvedFFX412Dir(supportDir: supportDir)
                        let injection = FSR4EnvironmentBuilder.build(
                            config: effectiveFSR4Config,
                            probe: fsr4Probe,
                            effectiveMode: effMode,
                            providerAmdxcffx64Path: providerPath,
                            providerAmdxcffx64SupportsRDNA2_412: providerSupports412,
                            ffx412Dir: ffx412Dir
                        )
                        for (k, v) in injection.env where effectiveUserEnv[k] == nil {
                            effectiveUserEnv[k] = v
                        }
                        for (k, v) in injection.dllOverrides where effectiveUserDLLOverrides[k] == nil {
                            effectiveUserDLLOverrides[k] = v
                        }
                        fsr4ExtraWineDLLPaths.append(contentsOf: injection.additionalWineDLLPaths)
                    }
                }
            }

            let containerEmulateTiled = ContainerAccelVKPolicy.readEmulateTiledResources(prefixPath: item.winePrefix)
            let effectiveEmulateTiled = item.options.emulateTiledResources || containerEmulateTiled
            let effectiveMetalHUD = item.options.hud
                || ContainerMetalHUDPolicy.readMetalHUDEnabled(prefixPath: item.winePrefix)
            let amdShimDir = backendKind == .accelvk
                ? AMDCompatibilityShim.resolveLayerRoot(supportDir: supportDir)
                : nil
            let macDrvInputShimPath = MacDrvInputShim.resolveDylibPath(supportDir: supportDir)
            let builtLaunch = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
                backend: backendKind,
                wineRoot: launchWineRoot,
                frameworksDir: launchFWDir,
                prefixPath: item.winePrefix,
                accelVKDir: accelVKDir,
                vkd3dCacheDir: vkd3dCache.path,
                mesaShaderCacheDir: mesaCache.path,
                d3dMetalRuntimeDir: d3dMetalRT.isEmpty ? nil : d3dMetalRT,
                locale: item.locale,
                userDLLOverrides: effectiveUserDLLOverrides,
                userEnv: effectiveUserEnv,
                baseEnv: baseEnv,
                hudSettings: backendKind == .accelvk ? hudSettings : nil,
                metalHUDEnabled: backendKind.supportsMetalHUD && effectiveMetalHUD,
                extraWineDLLPaths: fsr4ExtraWineDLLPaths,
                syncMode: item.options.syncMode,
                msync: item.options.msync,
                esync: item.options.esync,
                dxvkDisableMetalArgBuffers: item.dxvkDisableMetalArgBuffers,
                dxvkHud: item.dxvkHud,
                dxvkFrameRate: item.dxvkFrameRate,
                dxmtHud: item.dxmtHud,
                isElectronOrChromium: isElectronApp,
                appLocalProxyOverrides: proxyDiscovery.overrides,
                workingDir: workDir,
                engineCapabilities: baseEngine.resolvedCapabilities,
                gamepadMode: item.gamepadMode,
                sdlGameControllerConfig: item.sdlGameControllerConfig,
                systemProxy: effectiveAppProxy,
                emulateTiledResources: effectiveEmulateTiled,
                amdShimDir: amdShimDir,
                macDrvInputShimPath: macDrvInputShimPath,
                nvkProviderDir: backendKind == .nvidiaNVK ? capturedNVKInspection.rootPath : nil,
                nvkSupportsD3D12: backendKind == .nvidiaNVK && capturedNVKInspection.supportsD3D12,
                nvkSupportsDLSS: backendKind == .nvidiaNVK && capturedNVKInspection.supportsDLSS,
                nvkNativeHUDEnabled: backendKind == .nvidiaNVK && effectiveNVKNativeHUD,
                nvkDLSSEnabled: backendKind == .nvidiaNVK && effectiveNVKDLSS,
                nvkMacDrvInputShimEnabled: effectiveNVKMacDrvShim
            ))
            var env = builtLaunch.env
            let engineAdaptation = builtLaunch.adaptation
            if backendKind == .nvidiaNVK {
                let wineSigning = NVIDIANVKWineSigningSummary.inspect(wineBinaryPath: launchWineBin)
                nvkPreflightLog = NVIDIANVKPreflightDiagnostic.format(
                    inspection: capturedNVKInspection,
                    prefixPath: item.winePrefix,
                    wineSigning: wineSigning,
                    dlssRequested: item.options.nvkDLSSEnabled || containerNVKDLSS,
                    nativeHUDRequested: effectiveNVKNativeHUD,
                    macDrvInputShimEnabled: effectiveNVKMacDrvShim,
                    environment: env
                )
            }
            if let nvkRestoreNote {
                Task { @MainActor [weak self] in
                    self?.appendConsole(nvkRestoreNote)
                    self?.appendSessionLog(itemID: itemID, text: nvkRestoreNote + "\n")
                }
            }
            if let nvkPreflightLog {
                Task { @MainActor [weak self] in
                    self?.appendConsole(nvkPreflightLog)
                    self?.appendSessionLog(itemID: itemID, text: nvkPreflightLog + "\n")
                }
            }
            var effectiveSteamIPCHandoff = steamIPCHandoff
            var steamAutoRestarted = false
            var steamAutoRestartNote: String? = nil

            if effectiveSteamIPCHandoff {
                let liveProcsForHandoff = ContainerProcessMonitor.runningProcesses(forPrefix: item.winePrefix)
                let ipcDecision = SteamHostEnvironmentFingerprint.evaluateIPCHandoff(
                    recordedFingerprint: SteamHostEnvironmentFingerprint.read(prefixPath: item.winePrefix),
                    targetEnvironment: env,
                    runningPrefixProcesses: liveProcsForHandoff
                )
                switch ipcDecision {
                case .directIPC:
                    break
                case .blockedByRunningGames(let runningGames):
                    let names = runningGames.joined(separator: "、")
                    let message = "当前容器中的 Steam 正以旧版图形或浮层环境运行，且容器内仍有其他游戏或程序正在运行（\(names)），无法自动重启 Steam。请先退出正在运行的游戏与 Steam 后再启动。"
                    sessionTeeWriter?.append("[Vulmet Steam] \(message)\n")
                    sessionTeeWriter?.close()
                    await MainActor.run {
                        self.lastError = message
                        self.appendSessionLog(itemID: itemID, text: "[Vulmet Steam] \(message)\n")
                        if var s = self.appSessions[itemID] {
                            s.isRunning = false
                            s.exitCode = 1
                            s.endedAt = Date()
                            self.appSessions[itemID] = s
                        }
                    }
                    return
                case .autoRestartSteam:
                    let restartNotice = "[Vulmet Steam] 检测到当前容器内 Steam 宿主环境与目标游戏不一致，且无其他运行中游戏，正在优雅退出旧 Steam 并以最新环境冷启动…\n"
                    sessionTeeWriter?.append(restartNotice)
                    await MainActor.run {
                        self.appendSessionLog(itemID: itemID, text: restartNotice)
                    }
                    let shutdownSucceeded = await self.gracefulShutdownSteam(
                        prefixPath: item.winePrefix,
                        wineRoot: baseEngine.wineRoot
                    )
                    guard shutdownSucceeded else {
                        let message = "无法自动关闭容器内正在运行的旧 Steam 进程，请先手动退出容器中的 Steam 后再试。"
                        sessionTeeWriter?.append("[Vulmet Steam] \(message)\n")
                        sessionTeeWriter?.close()
                        await MainActor.run {
                            self.lastError = message
                            self.appendSessionLog(itemID: itemID, text: "[Vulmet Steam] \(message)\n")
                            if var s = self.appSessions[itemID] {
                                s.isRunning = false
                                s.exitCode = 1
                                s.endedAt = Date()
                                self.appSessions[itemID] = s
                            }
                        }
                        return
                    }
                    effectiveSteamIPCHandoff = false
                    steamAutoRestarted = true
                    prefixHadRunningProcesses = !ContainerProcessMonitor.runningProcesses(forPrefix: item.winePrefix).isEmpty
                    steamAutoRestartNote = "[Vulmet Steam] 旧 Steam 已优雅退出，正在使用最新图形/兼容层环境冷启动 Steam 并拉起目标游戏。"
                    if isSteamExe {
                        if let targetDPI = ContainerDisplayPolicy.resolvedSteamLaunchRegistryDPI(
                            retinaEnabled: prefixRetina,
                            scaleMode: steamUIScaleMode,
                            currentPrefixDPI: prefixDPI
                        ) {
                            try? WineRegistryEditor.applyDPI(
                                prefixPath: item.winePrefix,
                                dpi: targetDPI,
                                wineBinaryPath: baseEngine.runner,
                                wineserverPath: baseWineserverPath,
                                frameworksDir: baseEngine.frameworksDir
                            )
                            prefixDPI = targetDPI
                        }
                        if let steamRoot = SteamIsolationManager.findSteamRoot(in: item.winePrefix),
                           (try? SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRoot)) == true {
                            steamInhibitClearedNote = "[Vulmet Steam] Cleared stale BootStrapperInhibitAll from Steam.cfg because steamui.dll is missing (allowing initial Steam self-update)."
                        }
                    }
                }
            }

            if backendKind == .accelvk {
                for cacheKey in ["MESA_SHADER_CACHE_DIR", "VKD3D_SHADER_CACHE_PATH"] {
                    if let dirPath = env[cacheKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !dirPath.isEmpty {
                        try? FileManager.default.createDirectory(
                            at: URL(fileURLWithPath: dirPath, isDirectory: true),
                            withIntermediateDirectories: true
                        )
                    }
                }
            }

            var appArgs = ChromiumCompatibility.mergeLaunchArguments(
                mode: item.chromiumCompatMode,
                existingArgs: splitArgs,
                isElectronOrChromium: !isSteamExe && isElectronApp,
                backend: backendKind
            )
            var extraLaunchArgsNote: String? = nil
            if let extraArgsRaw = baseEnv["VULMET_LAUNCH_EXTRA_ARGS"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !extraArgsRaw.isEmpty {
                let extraArgs = Self.splitLaunchDebugArguments(extraArgsRaw)
                if !extraArgs.isEmpty {
                    appArgs.append(contentsOf: extraArgs)
                    extraLaunchArgsNote = "[Vulmet Debug] Appended VULMET_LAUNCH_EXTRA_ARGS: \(extraArgs.joined(separator: " "))"
                }
            }
            let steamDXVKIsolated = isSteamExe
                ? SteamIsolationManager.isDXVKIsolated(prefixPath: item.winePrefix)
                : false
            let effectiveSteamAntiFlicker = SteamCompat.shouldApplyAntiFlicker(
                forBackend: backendKind,
                antiFlickerEnabled: steamAntiFlickerOn,
                dxvkIsolated: steamDXVKIsolated
            )
            if steamAutoRestarted, steamGameAppID != nil,
               !appArgs.contains(where: { $0.lowercased() == "-silent" }) {
                appArgs.insert("-silent", at: 0)
            }
            if isSteamExe && !effectiveSteamIPCHandoff {
                let scaled = SteamCompat.resolveSteamScalingEnvironment(
                    exePath: exe,
                    existingArgs: appArgs,
                    existingEnv: env,
                    scaleMode: steamUIScaleMode,
                    retinaEnabled: prefixRetina,
                    prefixDPI: prefixDPI,
                    hostDisplayIsHiDPI: hostDisplayIsHiDPI
                )
                env = scaled.env
                appArgs = SteamCompat.applyWindowsHighDPIScalingArgs(
                    exePath: exe,
                    args: scaled.args,
                    scaleMode: steamUIScaleMode,
                    resolvedFactor: scaled.resolvedFactor
                )
                let highDPIOff = appArgs.contains(where: { $0.lowercased() == "-disablehighdpi" })
                steamScaleNote = "[Vulmet Steam] UI scale mode=\(steamUIScaleMode.rawValue) retina=\(prefixRetina) dpi=\(prefixDPI) hostHiDPI=\(hostDisplayIsHiDPI) factor=\(scaled.resolvedFactor ?? "unset") disableHighDPI=\(highDPIOff) STEAM_FORCE_DESKTOPUI_SCALING=\(env["STEAM_FORCE_DESKTOPUI_SCALING"] ?? "<unset>")"
                appArgs = SteamCompat.applyWebViewPolicyArgs(
                    exePath: exe,
                    args: appArgs,
                    policy: steamWebViewPolicy
                )
            }
            if effectiveSteamAntiFlicker && !effectiveSteamIPCHandoff {
                appArgs = SteamCompat.mergeSteamLaunchArguments(
                    exePath: exe,
                    existingArgs: appArgs,
                    antiFlickerEnabled: true,
                    retinaEnabled: prefixRetina,
                    prefixDPI: prefixDPI,
                    uiScaleMode: steamUIScaleMode,
                    hostDisplayIsHiDPI: hostDisplayIsHiDPI
                )
            }

            let wineArgs = WineCommandInvocation.buildWineArguments(
                exePath: exe,
                appArguments: appArgs,
                virtualDesktopEnabled: item.virtualDesktopEnabled,
                virtualDesktopResolution: item.virtualDesktopResolution
            )

            let autoProxyNote: String
            if proxyDiscovery.overrides.isEmpty {
                autoProxyNote = ""
            } else {
                let pairs = proxyDiscovery.overrides.keys.sorted().map { "\($0)=\(proxyDiscovery.overrides[$0] ?? "n,b")" }
                let hintSuffix = proxyDiscovery.modHints.isEmpty
                    ? ""
                    : " (mod loaders: \(proxyDiscovery.modHints.joined(separator: ", ")))"
                autoProxyNote = "[Vulmet Direct] App-local proxy DLL overrides: \(pairs.joined(separator: ";"))\(hintSuffix)"
            }

            var summaryParts: [String] = [
                "[Vulmet Direct] backend=\(backendKind.rawValue) wine=\(launchWineBin)",
                "[Vulmet Direct] WINEPREFIX=\(item.winePrefix)",
                workDir.map { "[Vulmet Direct] CWD=\($0)" } ?? "",
                "[Vulmet Direct] WINEDLLOVERRIDES=\(env["WINEDLLOVERRIDES"] ?? "")",
                env["VK_ICD_FILENAMES"].map { "[Vulmet Direct] VK_ICD_FILENAMES=\($0)" } ?? "",
                env["MESA_SHADER_CACHE_DIR"].map { "[Vulmet Direct] MESA_SHADER_CACHE_DIR=\($0) (max=\(env["MESA_SHADER_CACHE_MAX_SIZE"] ?? "default"))" } ?? "",
                env["VKD3D_SHADER_CACHE_PATH"].map { "[Vulmet Direct] VKD3D_SHADER_CACHE_PATH=\($0)" } ?? "",
                env["VKD3D_CONFIG"].map { "[Vulmet Direct] VKD3D_CONFIG=\($0)" } ?? "",
                env["DRIRC_CONFIGDIR"].map { "[Vulmet Direct] DRIRC_CONFIGDIR=\($0)" } ?? "",
                "[Vulmet Direct] DYLD_FALLBACK_LIBRARY_PATH=\(env["DYLD_FALLBACK_LIBRARY_PATH"] ?? "")",
                "[Vulmet Direct] ARGS=\(wineArgs.joined(separator: " "))",
                autoProxyNote,
            ]
            summaryParts.append(contentsOf: [
                legacyBackendFallbackNote ?? "",
                accelVKRestoreNote ?? "",
                displaySyncNote ?? "",
                appHiDPISyncNote ?? "",
                proxySyncNote ?? "",
                gpuMetadataNote ?? "",
                crashDialogNote ?? "",
                steamNativeConflictNote ?? "",
                fontLinkHealNote ?? "",
                audioRepairNote ?? "",
                engineAdaptation.msyncDowngradeLogMessage ?? "",
                engineAdaptation.d3dMetalAdvisoryEN.map { "[Vulmet Engine] Note: \($0)" } ?? "",
                gamepadOverrideNote ?? "",
                steamBackendPromotionNote ?? "",
                steamInhibitClearedNote ?? "",
                steamGPUAccelNote ?? "",
                steamWebHelperOverrideNote ?? "",
                steamScaleNote ?? "",
                steamAutoRestartNote ?? "",
                effectiveSteamIPCHandoff ? "[Vulmet Steam] Steam already running in prefix; forwarding -applaunch \(steamGameAppID ?? "") via IPC" : "",
                isElectronApp ? "[Vulmet Direct] Electron/Chromium mode: stdout -> /dev/null, stderr -> event-driven log file, ELECTRON_NO_ATTACH_CONSOLE=1" : "",
                extraLaunchArgsNote ?? "",
            ])
            let summaryLines = summaryParts.filter { !$0.isEmpty }.joined(separator: "\n") + "\n"
            sessionTeeWriter?.append(summaryLines)

            await MainActor.run {
                self.appendSessionLog(itemID: itemID, text: summaryLines)
            }

            if !preCmd.isEmpty {
                let preRes = Self.runProcessSync(
                    executable: "/bin/sh",
                    arguments: ["-c", preCmd],
                    environment: env,
                    currentDirectory: workDir
                )
                await MainActor.run {
                    self.appendSessionLog(itemID: itemID, text: "[pre-launch] exit \(preRes.exitCode)\n")
                }
            }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: launchWineBin)
            proc.arguments = wineArgs
            proc.environment = env
            if let workDir {
                proc.currentDirectoryURL = URL(fileURLWithPath: workDir)
            }
            proc.standardInput = FileHandle.nullDevice

            // Guards against instant-exit races where `terminationHandler` fires before
            // `await MainActor.run` stores `proc` in `sessionProcesses` / `detachedSteamHostProcesses`.
            final class ProcessLifecycleRaceGuard: @unchecked Sendable {
                private let lock = NSLock()
                private var terminated = false

                func markTerminated() {
                    lock.lock()
                    terminated = true
                    lock.unlock()
                }

                var hasTerminated: Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    return terminated
                }
            }
            let processRaceGuard = ProcessLifecycleRaceGuard()

            // Never attach an anonymous Pipe to stdout OR stderr for Electron/Chromium:
            // anonymous Unix pipes stall libuv / Chromium startup under Wine. Use /dev/null
            // for stdout and a regular temp log file tailed into the session log for stderr.
            let outPipe: Pipe? = isElectronApp ? nil : Pipe()
            let errPipe: Pipe? = isElectronApp ? nil : Pipe()
            var electronErrWriteHandle: FileHandle? = nil
            var electronErrLogURL: URL? = nil
            if isElectronApp {
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("vulmet-electron-\(itemID.uuidString)-\(UUID().uuidString.prefix(8)).log")
                if FileManager.default.createFile(atPath: tempURL.path, contents: nil),
                   let handle = try? FileHandle(forWritingTo: tempURL) {
                    electronErrWriteHandle = handle
                    electronErrLogURL = tempURL
                }
            }
            proc.standardOutput = outPipe ?? FileHandle.nullDevice
            proc.standardError = errPipe ?? electronErrWriteHandle ?? FileHandle.nullDevice
            let lineState = StreamingLineState()
            let drainQueue = DispatchQueue(
                label: "org.vulmet.app.direct-wine.pipe.\(itemID.uuidString)",
                qos: .utility
            )
            final class BatchFlushState: @unchecked Sendable {
                var buffer = CoalescedLogBatchBuffer()
                var flushScheduled = false
            }
            let batchState = BatchFlushState()

            let emitBatchOnQueue: @Sendable () -> Void = { [weak self] in
                batchState.flushScheduled = false
                guard let batch = batchState.buffer.drain(), !batch.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.appendPreFilteredSessionBatch(itemID: itemID, batch: batch)
                }
            }

            let forwardChunk: @Sendable (Data) -> Void = { [weak self] data in
                guard !data.isEmpty else { return }
                sessionTeeWriter?.append(data)
                let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                guard !text.isEmpty else { return }
                let lines = lineState.append(text)
                guard !lines.isEmpty else { return }
                let visible = lines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
                let hudLines = lines.filter { AccelVKWSIStatsParser.parse(line: $0) != nil }
                guard !visible.isEmpty || !hudLines.isEmpty else { return }
                batchState.buffer.append(visibleLines: visible, hudLines: hudLines)
                if batchState.buffer.shouldFlushImmediately {
                    emitBatchOnQueue()
                } else if !batchState.flushScheduled {
                    batchState.flushScheduled = true
                    drainQueue.asyncAfter(deadline: .now() + .milliseconds(120)) {
                        _ = self
                        emitBatchOnQueue()
                    }
                }
            }

            let outReader = outPipe.map {
                NonBlockingPipeReader(pipe: $0, queue: drainQueue, onChunk: forwardChunk)
            }
            let errReader = errPipe.map {
                NonBlockingPipeReader(pipe: $0, queue: drainQueue, onChunk: forwardChunk)
            }
            let errFileTailer = electronErrLogURL.map {
                RegularFileLogTailer(fileURL: $0, queue: drainQueue, onChunk: forwardChunk)
            }

            proc.terminationHandler = { [weak self] p in
                let code = p.terminationStatus
                processRaceGuard.markTerminated()
                drainQueue.async {
                    let remOut = outReader?.drainAndCloseOnQueue() ?? Data()
                    let remErr = errReader?.drainAndCloseOnQueue() ?? errFileTailer?.drainAndStopOnQueue() ?? Data()
                    if !remOut.isEmpty {
                        sessionTeeWriter?.append(remOut)
                    }
                    if !remErr.isEmpty {
                        sessionTeeWriter?.append(remErr)
                    }
                    sessionTeeWriter?.append("\n[Process exited with code \(code)]\n")
                    sessionTeeWriter?.close()
                    var trailingLines: [String] = []
                    if !remOut.isEmpty {
                        let s = String(data: remOut, encoding: .utf8) ?? String(decoding: remOut, as: UTF8.self)
                        if !s.isEmpty {
                            trailingLines.append(contentsOf: lineState.append(s))
                        }
                    }
                    if !remErr.isEmpty {
                        let s = String(data: remErr, encoding: .utf8) ?? String(decoding: remErr, as: UTF8.self)
                        if !s.isEmpty {
                            trailingLines.append(contentsOf: lineState.append(s))
                        }
                    }
                    trailingLines.append(contentsOf: lineState.finish())
                    let visibleTrailing = trailingLines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
                    let trailingHUD = trailingLines.filter { AccelVKWSIStatsParser.parse(line: $0) != nil }
                    batchState.buffer.append(visibleLines: visibleTrailing, hudLines: trailingHUD)
                    let finalBatch = batchState.buffer.drain()
                    batchState.flushScheduled = false
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let finalBatch, !finalBatch.isEmpty {
                            self.appendPreFilteredSessionBatch(itemID: itemID, batch: finalBatch)
                        }
                        self.flushSessionLogDecoder(itemID: itemID)
                        self.appendSessionLog(itemID: itemID, text: "\n[Process exited with code \(code)]\n")
                        if self.sessionProcesses[itemID] === p {
                            self.sessionProcesses.removeValue(forKey: itemID)
                        }
                        self.detachedSteamHostProcesses.removeValue(forKey: ObjectIdentifier(p))

                        if steamGameAppID != nil {
                            // For Steam game launches, `proc` is `Steam.exe` (either a short-lived IPC
                            // forwarder or a cold-started Steam host). The real game lifecycle is owned
                            // by `SteamGameSessionTracker` started at launch time; never fall through to
                            // generic launcher matching against `Steam.exe` / `steamservice.exe`.
                            if SteamGameSessionTracker.shared.isTracking(itemID: itemID) {
                                if code != 0 {
                                    let prefixPath = item.winePrefix
                                    Task { @MainActor [weak self] in
                                        guard let self else { return }
                                        let procs = await Task.detached(priority: .utility) {
                                            ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath)
                                        }.value
                                        let anyLive = procs.contains { $0.isSteamProcess || (!$0.isWineService && !baselineNonSteamPIDs.contains($0.pid)) }
                                        if !anyLive {
                                            await SteamGameSessionTracker.shared.stopTracking(itemID: itemID, terminateProcesses: false)
                                            let endedAt = Date()
                                            if var s = self.appSessions[itemID], s.isRunning {
                                                s.isRunning = false
                                                s.exitCode = code
                                                s.endedAt = endedAt
                                                self.appSessions[itemID] = s
                                                store?.addPlayTime(id: itemID, startedAt: sessionStartedAt, endedAt: endedAt)
                                            }
                                            await LiveProcessSyncService.shared.reconcileNow()
                                        }
                                    }
                                }
                                return
                            }
                            // Tracker already finished (game exited earlier while Steam stayed open):
                            // keep the session finished without re-arming or double-counting playtime.
                            if var s = self.appSessions[itemID], s.isRunning {
                                let endedAt = Date()
                                s.isRunning = false
                                s.exitCode = code
                                s.endedAt = endedAt
                                self.appSessions[itemID] = s
                                store?.addPlayTime(id: itemID, startedAt: sessionStartedAt, endedAt: endedAt)
                            }
                            Task { @MainActor in
                                await LiveProcessSyncService.shared.reconcileNow()
                            }
                            return
                        }

                        if code != 0 {
                            let combinedLog = [
                                self.appSessions[itemID]?.log ?? "",
                                trailingLines.joined(separator: "\n"),
                            ].joined(separator: "\n")
                            let detected = MissingRuntimeDetector.detectOnAbnormalExit(log: combinedLog, exitCode: code)
                            self.mergeDetectedMissingRuntimes(detected)
                        }

                        if !item.winePrefix.isEmpty {
                            let prefixPath = item.winePrefix
                            let matchInput = LibraryItemProcessMatchInput(
                                id: itemID,
                                prefixPath: prefixPath,
                                exePath: exe,
                                workingDir: item.workingDir,
                                isSteamClient: item.isManagedSteamClient || (!item.isSteamGame && isSteamExe),
                                isSteamGame: false
                            )
                            let shouldGracePoll = (code == 0 || isSteamExe)
                            Task { @MainActor [weak self] in
                                guard let self else { return }
                                var matchedProcs: [WineRunningProcess] = []
                                let attempts = shouldGracePoll ? 3 : 1
                                for attempt in 0..<attempts {
                                    let procs = await Task.detached(priority: .utility) {
                                        ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath)
                                    }.value
                                    matchedProcs = LibraryItemProcessMatcher.matchProcesses(
                                        for: matchInput,
                                        in: procs
                                    )
                                    if !matchedProcs.isEmpty { break }
                                    if attempt + 1 < attempts {
                                        try? await Task.sleep(nanoseconds: 450_000_000)
                                    }
                                }
                                if let primary = matchedProcs.first {
                                    self.appendSessionLog(
                                        itemID: itemID,
                                        text: "[Vulmet Lifecycle] Initial launcher exited (code \(code)); continuing to track live process \(primary.windowsExecutableName) (PID \(primary.pid)).\n"
                                    )
                                    LiveProcessSyncService.shared.registerHandoffSession(
                                        item: item,
                                        startedAt: sessionStartedAt,
                                        store: store
                                    )
                                    await LiveProcessSyncService.shared.reconcileNow()
                                    return
                                }
                                let endedAt = Date()
                                if var s = self.appSessions[itemID] {
                                    s.isRunning = false
                                    s.exitCode = code
                                    s.endedAt = endedAt
                                    self.appSessions[itemID] = s
                                }
                                store?.addPlayTime(id: itemID, startedAt: sessionStartedAt, endedAt: endedAt)
                                await LiveProcessSyncService.shared.reconcileNow()
                            }
                            return
                        }

                        let endedAt = Date()
                        if var s = self.appSessions[itemID] {
                            s.isRunning = false
                            s.exitCode = code
                            s.endedAt = endedAt
                            self.appSessions[itemID] = s
                        }
                        store?.addPlayTime(id: itemID, startedAt: sessionStartedAt, endedAt: endedAt)
                    }
                }
            }

            do {
                if !prefixHadRunningProcesses && !item.winePrefix.isEmpty,
                   let readinessEngine = WineRegistryEngineConfig.resolve(
                       wineBinaryPath: launchWineBin,
                       wineserverPath: baseWineserverPath,
                       wineRoot: launchWineRoot,
                       frameworksDir: launchFWDir
                   ) {
                    // Deterministic cold-start readiness: keep `wineserver -p20` alive and trigger
                    // `win32u.so` display initialization through `rundll32.exe user32.dll,LockWorkStation`
                    // under the launch graphics environment, then re-sync supplemental display/PCI
                    // metadata into the live warm `wineserver` before the game process starts.
                    let readiness = WineRegistryCommandRunner.warmUpColdPrefixAndWaitForDisplayReady(
                        prefixPath: item.winePrefix,
                        engine: readinessEngine,
                        launchEnvironment: env
                    )
                    let resynced = (try? WineRegistryEditor.syncDisplayDriverMetadata(
                        prefixPath: item.winePrefix,
                        isAccelVK: backendKind == .accelvk,
                        forceClassResync: true,
                        wineBinaryPath: baseEngine.runner,
                        wineserverPath: baseWineserverPath,
                        frameworksDir: baseEngine.frameworksDir
                    )) ?? []
                    let coldStartSummary = "[Vulmet GPU] Cold-start wineserver/display readiness ready=\(readiness.ready) attempts=\(readiness.attempts) elapsed=\(readiness.elapsedMilliseconds)ms resynced=\(resynced.count)\n"
                    await MainActor.run {
                        self.appendSessionLog(itemID: itemID, text: coldStartSummary)
                    }
                }
                let baselineWindowNumbers = InteractiveWindowActivator.snapshotOnScreenWindowNumbers()
                try proc.run()
                if isSteamExe && !effectiveSteamIPCHandoff {
                    // Save the environment of the Wine Steam host, not the later IPC caller.
                    _ = SteamHostEnvironmentFingerprint.record(environment: env, prefixPath: item.winePrefix)
                }
                try? outPipe?.fileHandleForWriting.close()
                try? errPipe?.fileHandleForWriting.close()
                try? electronErrWriteHandle?.close()
                let pid = proc.processIdentifier
                InteractiveWindowActivator.scheduleOneShotActivation(
                    prefixPath: item.winePrefix,
                    seedPID: pid,
                    baselineWindowNumbers: baselineWindowNumbers
                )
                if !prefixHadRunningProcesses && !item.winePrefix.isEmpty {
                    // Deterministic post-launch verification: if a first GUI window triggers a late
                    // `win32u.so` display class refresh after `proc.run()`, poll live registry
                    // readiness and re-sync immediately instead of using blind 3s/7s sleeps.
                    let resyncPrefix = item.winePrefix
                    let resyncIsAccelVK = (backendKind == .accelvk)
                    let resyncRunner = baseEngine.runner
                    let resyncWineserver = baseWineserverPath
                    let resyncFW = baseEngine.frameworksDir
                    Task.detached(priority: .utility) {
                        guard let engine = WineRegistryEngineConfig.resolve(
                            wineBinaryPath: resyncRunner,
                            wineserverPath: resyncWineserver,
                            frameworksDir: resyncFW
                        ) else {
                            return
                        }
                        _ = WineRegistryCommandRunner.ensureLiveDisplayMetadataPresent(
                            prefixPath: resyncPrefix,
                            engine: engine,
                            timeoutSeconds: 5.0,
                            pollIntervalSeconds: 0.25,
                            isPrefixActive: {
                                !ContainerProcessMonitor.runningProcesses(forPrefix: resyncPrefix).isEmpty
                            },
                            resync: {
                                _ = try? WineRegistryEditor.syncDisplayDriverMetadata(
                                    prefixPath: resyncPrefix,
                                    isAccelVK: resyncIsAccelVK,
                                    forceClassResync: true,
                                    wineBinaryPath: resyncRunner,
                                    wineserverPath: resyncWineserver,
                                    frameworksDir: resyncFW
                                )
                            }
                        )
                    }
                }
                let finalSteamIPCHandoff = effectiveSteamIPCHandoff
                await MainActor.run {
                    if let steamGameAppID {
                        if !processRaceGuard.hasTerminated && proc.isRunning {
                            self.detachedSteamHostProcesses[ObjectIdentifier(proc)] = proc
                        }
                        // Do NOT store the Steam host process in `sessionProcesses[itemID]`;
                        // otherwise clicking Stop on a game card launched from cold-start Steam
                        // would terminate Steam.exe. Track only real game processes via
                        // `SteamGameSessionTracker`, so game exit immediately updates Home state
                        // and playtime even while Steam remains open.
                        let prefixPath = item.winePrefix
                        self.appendSessionLog(
                            itemID: itemID,
                            text: finalSteamIPCHandoff
                                ? "[Vulmet Steam] Sent -applaunch \(steamGameAppID) via Steam IPC; tracking game process...\n"
                                : "[Vulmet Steam] Cold-started Steam for AppID \(steamGameAppID); tracking game process independently of Steam host...\n"
                        )
                        SteamGameSessionTracker.shared.startTracking(
                            itemID: itemID,
                            appID: steamGameAppID,
                            prefixPath: prefixPath,
                            installDirName: steamGameInstallDirName,
                            baselineNonSteamPIDs: baselineNonSteamPIDs,
                            startupTimeoutSeconds: finalSteamIPCHandoff ? 60.0 : 120.0,
                            knownExecutablePath: exe,
                            onLog: { [weak self] msg in
                                self?.appendSessionLog(itemID: itemID, text: msg)
                            },
                            onDetectedGameProcess: { _, _ in
                                Task { @MainActor in
                                    await LiveProcessSyncService.shared.reconcileNow()
                                }
                            },
                            onFinished: { [weak self] finalCode in
                                guard let self else { return }
                                let endedAt = Date()
                                if var s = self.appSessions[itemID], s.isRunning {
                                    s.isRunning = false
                                    s.exitCode = finalCode
                                    s.endedAt = endedAt
                                    self.appSessions[itemID] = s
                                    store?.addPlayTime(id: itemID, startedAt: sessionStartedAt, endedAt: endedAt)
                                }
                                self.sessionLogStore.clearLiveRunningItemID(itemID)
                                Task { @MainActor in
                                    await LiveProcessSyncService.shared.reconcileNow()
                                }
                            }
                        )
                    } else {
                        if !processRaceGuard.hasTerminated && proc.isRunning {
                            self.sessionProcesses[itemID] = proc
                        }
                    }
                }
            } catch {
                outReader?.cancel()
                errReader?.cancel()
                errFileTailer?.cancel()
                sessionTeeWriter?.append("[launch error] \(error.localizedDescription)\n")
                sessionTeeWriter?.close()
                try? outPipe?.fileHandleForWriting.close()
                try? errPipe?.fileHandleForWriting.close()
                try? electronErrWriteHandle?.close()
                await MainActor.run {
                    self.lastError = "启动失败：\(error.localizedDescription)"
                    self.appendSessionLog(itemID: itemID, text: "[launch error] \(error.localizedDescription)\n")
                    if var s = self.appSessions[itemID] {
                        s.isRunning = false
                        s.exitCode = 1
                        s.endedAt = Date()
                        self.appSessions[itemID] = s
                    }
                }
            }
        }
    }

    func restartSteamForNetworkChange(prefixPath: String? = nil, store: LibraryStore) async {
        let targetPrefix = prefixPath ?? managedSteamPrefixURL.path
        let opID = operations.start(
            kind: .steamLaunch,
            title: "重启 Steam（应用网络/hosts）",
            phase: "正在结束容器中的 Steam 进程…",
            cancellable: false
        )
        steamHostsStatus = await Task.detached(priority: .utility) {
            SteamCompat.inspectHostsFile()
        }.value
        _ = await stopPrefixNative(prefixPath: targetPrefix)
        try? await Task.sleep(nanoseconds: 700_000_000)

        // Find Steam item or build direct launch item for steam.exe
        let steamExe = URL(fileURLWithPath: targetPrefix)
            .appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe").path
        let steamExists = await Task.detached(priority: .userInitiated) {
            FileManager.default.fileExists(atPath: steamExe)
        }.value
        if steamExists {
            let stdTargetPrefix = URL(fileURLWithPath: targetPrefix, isDirectory: true).standardizedFileURL.path
            let item = store.items.first(where: {
                $0.isManagedSteamClient
                    && URL(fileURLWithPath: $0.winePrefix, isDirectory: true).standardizedFileURL.path == stdTargetPrefix
            })
                ?? applySteamClientConfig(to: LibraryItem(
                    id: BackendService.steamClientItemID,
                    title: "Steam",
                    provider: .steam,
                    productID: ProductID.steamClient,
                    productKind: .launcher,
                    containerID: ContainerID.wine(targetPrefix).rawValue,
                    category: .game,
                    exePath: steamExe,
                    workingDir: URL(fileURLWithPath: steamExe).deletingLastPathComponent().path,
                    wineRoot: "",
                    winePrefix: targetPrefix,
                    graphicsBackend: recommendedDefaultBackend(isElectron: false),
                    steamAntiFlicker: globalSteamAntiFlicker
                ))
            launchLibraryItem(item, store: store)
            completeOperationWithAutoDismiss(id: opID)
        } else {
            operations.fail(id: opID, error: "容器内未找到 steam.exe：\(steamExe)")
            lastError = "容器内未找到 steam.exe。"
        }
    }

    nonisolated static func splitLaunchDebugArguments(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaping = false
        for ch in raw {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaping = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if !current.isEmpty {
                    result.append(current)
                    current.removeAll()
                }
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }
}
