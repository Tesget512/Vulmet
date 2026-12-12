import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOKit
import Metal
import VulmetKit
import SwiftUI

private final class SystemMetricsPoller: @unchecked Sendable {
    /// Cached once for the process lifetime — never invoke `MTLCopyAllDevices()` per tick.
    private static let cachedDevices: [MTLDevice] = HardwareProbe.cachedMetalDevices

    private let lock = NSLock()
    private var prevUser: UInt64 = 0
    private var prevSystem: UInt64 = 0
    private var prevIdle: UInt64 = 0
    private var prevNice: UInt64 = 0
    private var hasPrevCPU = false

    func sample(latestFPS: Double?, latestFrameTimeMs: Double?) -> PerformanceTelemetrySample {
        let cpu = sampleCPUUsagePercent()
        let gpu = sampleIOAcceleratorGPU()
        let defaultDevice = Self.cachedDevices.first
        let gpuName = defaultDevice?.name ?? "GPU"
        let vramTotal = gpu.vramTotalBytes > 0
            ? gpu.vramTotalBytes
            : (defaultDevice?.recommendedMaxWorkingSetSize ?? 0)

        return PerformanceTelemetrySample(
            timestamp: Date(),
            gpuName: gpuName,
            gpuUtilizationPercent: gpu.utilizationPercent,
            vramUsedBytes: gpu.vramUsedBytes,
            vramTotalBytes: vramTotal,
            gpuTempCelsius: gpu.tempCelsius,
            gpuClockMHz: gpu.clockMHz,
            gpuPowerWatts: gpu.powerWatts,
            cpuUtilizationPercent: cpu,
            fps: latestFPS,
            frameTimeMs: latestFrameTimeMs
        )
    }

    private func sampleCPUUsagePercent() -> Double {
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        var numCPUs: natural_t = 0
        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            return 0
        }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for i in 0..<Int(numCPUs) {
            let base = i * stride
            user += UInt64(max(0, info[base + Int(CPU_STATE_USER)]))
            system += UInt64(max(0, info[base + Int(CPU_STATE_SYSTEM)]))
            idle += UInt64(max(0, info[base + Int(CPU_STATE_IDLE)]))
            nice += UInt64(max(0, info[base + Int(CPU_STATE_NICE)]))
        }

        lock.lock()
        defer { lock.unlock() }
        if !hasPrevCPU {
            prevUser = user
            prevSystem = system
            prevIdle = idle
            prevNice = nice
            hasPrevCPU = true
            return 0
        }
        let dUser = user >= prevUser ? user - prevUser : 0
        let dSystem = system >= prevSystem ? system - prevSystem : 0
        let dIdle = idle >= prevIdle ? idle - prevIdle : 0
        let dNice = nice >= prevNice ? nice - prevNice : 0
        prevUser = user
        prevSystem = system
        prevIdle = idle
        prevNice = nice

        let total = dUser + dSystem + dIdle + dNice
        guard total > 0 else { return 0 }
        let busy = dUser + dSystem + dNice
        return min(100.0, max(0.0, (Double(busy) / Double(total)) * 100.0))
    }

    private struct GPUPollResult {
        var utilizationPercent: Double = 0
        var vramUsedBytes: UInt64 = 0
        var vramTotalBytes: UInt64 = 0
        var tempCelsius: Double? = nil
        var clockMHz: Int? = nil
        var powerWatts: Double? = nil
    }

    private func sampleIOAcceleratorGPU() -> GPUPollResult {
        var result = GPUPollResult()
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator") else { return result }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(iterator) }

        var bestScore = -1
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let stats = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }

            var nameBuf = [CChar](repeating: 0, count: 256)
            let cls = IOObjectGetClass(service, &nameBuf) == KERN_SUCCESS ? String(cString: nameBuf) : ""
            let score = cls.localizedCaseInsensitiveContains("AMDRadeon") ? 2 : 1
            if score < bestScore { continue }
            bestScore = score

            let util = (stats["GPU Activity(%)"] as? NSNumber)?.doubleValue
                ?? (stats["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? 0
            let inUse = (stats["inUseVidMemoryBytes"] as? NSNumber)?.int64Value ?? 0
            let vramFree = (stats["vramFreeBytes"] as? NSNumber)?.int64Value ?? 0
            let safeInUse = UInt64(max(0, inUse))
            let safeFree = UInt64(max(0, vramFree))
            let total = safeInUse > 0 && safeFree > 0 ? (safeInUse + safeFree) : 0

            let temp = (stats["Temperature(C)"] as? NSNumber)?.doubleValue
            let clock = (stats["Core Clock(MHz)"] as? NSNumber)?.intValue
            let power = (stats["Total Power(W)"] as? NSNumber)?.doubleValue

            result = GPUPollResult(
                utilizationPercent: min(100, max(0, util)),
                vramUsedBytes: safeInUse,
                vramTotalBytes: total,
                tempCelsius: temp,
                clockMHz: clock,
                powerWatts: power
            )
        }
        return result
    }
}

private struct SessionTarget: Sendable {
    let key: HUDSessionTargetKey
    let pid: pid_t
    let prefixPath: String?
    let normalizedPrefixes: Set<String>
    let executableName: String?
}

private struct WindowTrackingSnapshot: Sendable {
    let window: HUDWindowCandidate?
    let isForeground: Bool
}

private final class HUDNegativeProcessCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cache = ProcessPIDNegativeCache()

    func contains(_ key: ProcessIncarnationKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cache.contains(key)
    }

    func insert(_ key: ProcessIncarnationKey) {
        lock.lock()
        defer { lock.unlock() }
        cache.insert(key)
    }

    func prune(retaining livePIDs: Set<Int32>) {
        lock.lock()
        defer { lock.unlock() }
        cache.prune(retaining: livePIDs)
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
    }
}

private final class HUDRuntimeResources: @unchecked Sendable {
    private let lock = NSLock()
    private var pollTimer: DispatchSourceTimer?
    private var trackingTimer: DispatchSourceTimer?
    private var workspaceObservers: [NSObjectProtocol] = []
    let negativeProcessCache = HUDNegativeProcessCache()

    var hasPollTimer: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pollTimer != nil
    }

    func setPollTimer(_ timer: DispatchSourceTimer?) {
        lock.lock()
        let old = pollTimer
        pollTimer = timer
        lock.unlock()
        old?.cancel()
    }

    var hasTrackingTimer: Bool {
        lock.lock()
        defer { lock.unlock() }
        return trackingTimer != nil
    }

    func setTrackingTimer(_ timer: DispatchSourceTimer?) {
        lock.lock()
        let old = trackingTimer
        trackingTimer = timer
        lock.unlock()
        old?.cancel()
    }

    var hasWorkspaceObservers: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !workspaceObservers.isEmpty
    }

    func setWorkspaceObservers(_ observers: [NSObjectProtocol]) {
        lock.lock()
        let old = workspaceObservers
        workspaceObservers = observers
        lock.unlock()
        let center = NSWorkspace.shared.notificationCenter
        for observer in old {
            center.removeObserver(observer)
        }
    }

    func removeWorkspaceObservers() {
        setWorkspaceObservers([])
    }

    func clearNegativeProcessCache() {
        negativeProcessCache.removeAll()
    }

    deinit {
        pollTimer?.cancel()
        trackingTimer?.cancel()
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            center.removeObserver(observer)
        }
    }
}

private enum GameWindowTracker {
    private struct ProcessSnapshot {
        let childrenByParent: [Int32: [Int32]]
        let commByPID: [Int32: String]
        let incarnationByPID: [Int32: ProcessIncarnationKey]
        let livePIDs: Set<Int32>
    }

    private enum WinePrefixProbeResult {
        case prefix(String)
        case noWinePrefix
        case transientFailure
    }

    static func normalizePathString(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    static func probe(
        targets: [SessionTarget],
        frontmostAppPID: pid_t?,
        ownPID: pid_t,
        negativeCache: HUDNegativeProcessCache
    ) -> WindowTrackingSnapshot {
        guard !targets.isEmpty else {
            return WindowTrackingSnapshot(window: nil, isForeground: false)
        }
        let candidates = fetchOnScreenWindows()
        guard !candidates.isEmpty else {
            return WindowTrackingSnapshot(window: nil, isForeground: false)
        }

        let processSnapshot = fetchProcessSnapshot()
        negativeCache.prune(retaining: processSnapshot.livePIDs)
        let eligibleWindowOwnerPIDs = Set(
            candidates.compactMap { candidate -> Int32? in
                guard candidate.layer == 0,
                      candidate.alpha > 0.01,
                      candidate.isOnScreen,
                      candidate.ownerPID != ownPID,
                      candidate.boundsCG.width >= 120,
                      candidate.boundsCG.height >= 80 else {
                    return nil
                }
                return candidate.ownerPID
            }
        )

        var winePrefixCacheForTick: [Int32: String?] = [:]
        var fallbackMatch: HUDWindowCandidate?
        for target in targets {
            let matchingPIDs = collectMatchingPIDs(
                for: target,
                processSnapshot: processSnapshot,
                windowOwnerPIDs: eligibleWindowOwnerPIDs,
                ownPID: ownPID,
                negativeCache: negativeCache,
                winePrefixCacheForTick: &winePrefixCacheForTick
            )
            guard let window = HUDWindowAnchorCalculator.selectBestGameWindow(
                from: candidates,
                matchingPIDs: matchingPIDs,
                executableHint: target.executableName,
                ownPID: ownPID
            ) else {
                continue
            }

            let isForeground = HUDWindowAnchorCalculator.isTargetWindowForeground(
                target: window,
                allCandidates: candidates,
                frontmostAppPID: frontmostAppPID,
                matchingPIDs: matchingPIDs,
                ownPID: ownPID
            )
            if isForeground {
                return WindowTrackingSnapshot(window: window, isForeground: true)
            }
            if fallbackMatch == nil {
                fallbackMatch = window
            }
        }

        return WindowTrackingSnapshot(window: fallbackMatch, isForeground: false)
    }

    private static func fetchOnScreenWindows() -> [HUDWindowCandidate] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var candidates: [HUDWindowCandidate] = []
        candidates.reserveCapacity(list.count)
        for (index, info) in list.enumerated() {
            guard let windowNumber = (info[kCGWindowNumber as String] as? NSNumber)?.intValue,
                  let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            candidates.append(HUDWindowCandidate(
                windowNumber: windowNumber,
                ownerPID: ownerPID,
                ownerName: ownerName,
                title: title,
                boundsCG: bounds,
                layer: layer,
                alpha: alpha,
                isOnScreen: isOnScreen,
                zOrderIndex: index
            ))
        }
        return candidates
    }

    private static func fetchProcessSnapshot() -> ProcessSnapshot {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs: [kinfo_proc] = []
        var actualSize: Int = 0
        var succeeded = false

        for attempt in 0..<3 {
            var size: Int = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
                return ProcessSnapshot(childrenByParent: [:], commByPID: [:], incarnationByPID: [:], livePIDs: [])
            }

            let extraSlots = 32 * (1 << attempt)
            let capacity = max(1, (size / stride) + extraSlots)
            var buffer = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            var bufferBytes = capacity * stride
            if sysctl(&mib, u_int(mib.count), &buffer, &bufferBytes, nil, 0) == 0 {
                procs = buffer
                actualSize = min(bufferBytes, capacity * stride)
                succeeded = actualSize > 0
                break
            }
            if errno != ENOMEM {
                return ProcessSnapshot(childrenByParent: [:], commByPID: [:], incarnationByPID: [:], livePIDs: [])
            }
        }

        guard succeeded else {
            return ProcessSnapshot(childrenByParent: [:], commByPID: [:], incarnationByPID: [:], livePIDs: [])
        }

        let count = min(procs.count, actualSize / stride)
        var childrenByParent: [Int32: [Int32]] = [:]
        var commByPID: [Int32: String] = [:]
        var incarnationByPID: [Int32: ProcessIncarnationKey] = [:]
        var livePIDs = Set<Int32>()
        commByPID.reserveCapacity(count)
        incarnationByPID.reserveCapacity(count)
        livePIDs.reserveCapacity(count)

        for i in 0..<count {
            let proc = procs[i]
            let pid = proc.kp_proc.p_pid
            let ppid = proc.kp_eproc.e_ppid
            guard pid > 0 else { continue }
            childrenByParent[ppid, default: []].append(pid)
            let comm = withUnsafeBytes(of: proc.kp_proc.p_comm) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            commByPID[pid] = comm
            livePIDs.insert(pid)
            let start = proc.kp_proc.p_un.__p_starttime
            incarnationByPID[pid] = ProcessIncarnationKey(
                pid: pid,
                startTimeSec: Int64(start.tv_sec),
                startTimeUsec: Int32(start.tv_usec),
                comm: comm
            )
        }
        return ProcessSnapshot(
            childrenByParent: childrenByParent,
            commByPID: commByPID,
            incarnationByPID: incarnationByPID,
            livePIDs: livePIDs
        )
    }

    private static func collectMatchingPIDs(
        for target: SessionTarget,
        processSnapshot: ProcessSnapshot,
        windowOwnerPIDs: Set<Int32>,
        ownPID: pid_t,
        negativeCache: HUDNegativeProcessCache,
        winePrefixCacheForTick: inout [Int32: String?]
    ) -> Set<Int32> {
        var matching: Set<Int32> = []
        if target.pid > 0 && target.pid != ownPID {
            addProcessTree(
                rootPID: target.pid,
                childrenByParent: processSnapshot.childrenByParent,
                ownPID: ownPID,
                into: &matching
            )
        }

        if !target.normalizedPrefixes.isEmpty {
            var inspectPIDs: Set<Int32> = []
            for pid in windowOwnerPIDs where pid > 0 && pid != ownPID && !matching.contains(pid) {
                inspectPIDs.insert(pid)
            }
            for (pid, comm) in processSnapshot.commByPID {
                guard pid > 0, pid != ownPID, !matching.contains(pid) else { continue }
                if isWineFamilyProcessName(comm) || matchesExecutableComm(comm, executableName: target.executableName) {
                    inspectPIDs.insert(pid)
                }
            }

            for pid in inspectPIDs {
                let detectedPrefix: String?
                if let cachedForTick = winePrefixCacheForTick[pid] {
                    detectedPrefix = cachedForTick
                } else if let incarnation = processSnapshot.incarnationByPID[pid],
                          negativeCache.contains(incarnation) {
                    winePrefixCacheForTick[pid] = .some(nil)
                    detectedPrefix = nil
                } else {
                    switch inspectWinePrefix(pid: pid) {
                    case .prefix(let normalizedPrefix):
                        winePrefixCacheForTick[pid] = normalizedPrefix
                        detectedPrefix = normalizedPrefix
                    case .noWinePrefix:
                        if let incarnation = processSnapshot.incarnationByPID[pid] {
                            negativeCache.insert(incarnation)
                        }
                        winePrefixCacheForTick[pid] = .some(nil)
                        detectedPrefix = nil
                    case .transientFailure:
                        detectedPrefix = nil
                    }
                }
                if let detectedPrefix, target.normalizedPrefixes.contains(detectedPrefix) {
                    addProcessTree(
                        rootPID: pid,
                        childrenByParent: processSnapshot.childrenByParent,
                        ownPID: ownPID,
                        into: &matching
                    )
                }
            }
        }

        return matching
    }

    private static func addProcessTree(
        rootPID: Int32,
        childrenByParent: [Int32: [Int32]],
        ownPID: pid_t,
        into matching: inout Set<Int32>
    ) {
        var queue: [Int32] = [rootPID]
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            guard current > 0, current != ownPID else { continue }
            if matching.insert(current).inserted, let children = childrenByParent[current] {
                queue.append(contentsOf: children)
            }
        }
    }

    private static func isWineFamilyProcessName(_ comm: String) -> Bool {
        let lower = comm.lowercased()
        return lower.contains("wine") || lower.contains("crossover")
    }

    private static func matchesExecutableComm(_ comm: String, executableName: String?) -> Bool {
        guard let raw = executableName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let lastComponent = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? raw
        var base = lastComponent.lowercased()
        if base.hasSuffix(".exe") {
            base.removeLast(4)
        }
        guard base.count >= 2 else { return false }
        let lowerComm = comm.lowercased()
        // BSD p_comm truncates process names to 15 chars (MAXCOMLEN).
        let prefix = String(base.prefix(15))
        return lowerComm == prefix || lowerComm.hasPrefix(prefix) || prefix.hasPrefix(lowerComm) && lowerComm.count >= 4
    }

    private static func inspectWinePrefix(pid: pid_t) -> WinePrefixProbeResult {
        guard pid > 0 else { return .transientFailure }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        if sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) != 0 {
            let err = errno
            if err == EPERM || err == EACCES {
                return .noWinePrefix
            }
            return .transientFailure
        }
        guard size > MemoryLayout<Int32>.size else {
            return .noWinePrefix
        }

        var buffer = [UInt8](repeating: 0, count: size)
        if sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) != 0 {
            let err = errno
            if err == EPERM || err == EACCES {
                return .noWinePrefix
            }
            return .transientFailure
        }
        let validSize = min(size, buffer.count)
        guard validSize > MemoryLayout<Int32>.size else {
            return .noWinePrefix
        }

        let argc: Int32 = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc >= 0 else { return .transientFailure }

        var idx = MemoryLayout<Int32>.size
        // Skip saved exec_path string.
        while idx < validSize && buffer[idx] != 0 {
            idx += 1
        }
        // Skip NUL alignment padding between exec_path and argv[0].
        while idx < validSize && buffer[idx] == 0 {
            idx += 1
        }
        // Skip argc argument strings (each terminated by a single NUL byte).
        var remainingArgs = Int(argc)
        while remainingArgs > 0 && idx < validSize {
            while idx < validSize && buffer[idx] != 0 {
                idx += 1
            }
            if idx < validSize {
                idx += 1
            }
            remainingArgs -= 1
        }

        // Scan envp entries for WINEPREFIX=<path>.
        let prefixKey = Array("WINEPREFIX=".utf8)
        while idx < validSize {
            while idx < validSize && buffer[idx] == 0 {
                idx += 1
            }
            guard idx < validSize else { break }
            let start = idx
            while idx < validSize && buffer[idx] != 0 {
                idx += 1
            }
            let end = idx
            idx += 1
            let length = end - start
            if length > prefixKey.count,
               buffer[start..<(start + prefixKey.count)].elementsEqual(prefixKey) {
                let value = String(decoding: buffer[(start + prefixKey.count)..<end], as: UTF8.self)
                let normalized = normalizePathString(value)
                if !normalized.isEmpty {
                    return .prefix(normalized)
                }
            }
        }
        return .noWinePrefix
    }
}

@MainActor
final class PerformanceHUDManager: ObservableObject {
    private enum Keys {
        static let mode = VulmetDefaults.Keys.hudGlobalMode
        static let legacyMode = VulmetDefaults.Keys.legacyHUDGlobalMode
        static let corner = VulmetDefaults.Keys.hudCorner
        static let legacyCorner = VulmetDefaults.Keys.legacyHUDCorner
    }

    @Published var globalMode: HUDDisplayMode {
        didSet {
            UserDefaults.standard.set(globalMode.rawValue, forKey: Keys.mode)
            reconcileVisibility()
        }
    }

    @Published var corner: HUDCorner {
        didSet {
            UserDefaults.standard.set(corner.rawValue, forKey: Keys.corner)
            repositionPanel()
            if !activeSessionOrder.isEmpty && effectiveMode != .off {
                requestWindowTrackingSync()
            }
        }
    }

    @Published var isPreviewEnabled: Bool = false {
        didSet {
            reconcileVisibility()
        }
    }

    @Published private(set) var currentSample = PerformanceTelemetrySample()
    @Published private(set) var frameTimeHistory: [Double] = []
    @Published private(set) var effectiveMode: HUDDisplayMode = .off

    private var activeSessionOverrides: [UUID: HUDOverride] = [:]
    private var activeSessionOrder: [UUID] = []
    private var sessionTargets: [UUID: SessionTarget] = [:]
    private var panel: NSPanel?
    private let resources = HUDRuntimeResources()
    private let poller = SystemMetricsPoller()
    private let metricsQueue = DispatchQueue(label: "org.vulmet.app.hud.metrics", qos: .utility)

    private var anchoredWindowBoundsCG: CGRect?
    private var isAnchoredTargetForeground = false
    private var trackingInFlight = false
    private var trackingNeedsResync = false
    private var trackingGeneration: UInt64 = 0

    private var latestFPS: Double?
    private var latestFrameTimeMs: Double?
    private var lastWSIUpdateAt: Date?

    init() {
        let savedMode = VulmetDefaults.string(forKey: Keys.mode, legacyKey: Keys.legacyMode)
            .flatMap(HUDDisplayMode.init(rawValue:)) ?? .off
        let savedCorner = VulmetDefaults.string(forKey: Keys.corner, legacyKey: Keys.legacyCorner)
            .flatMap(HUDCorner.init(rawValue:)) ?? .topLeft
        self.globalMode = savedMode
        self.corner = savedCorner
    }

    func effectiveMode(for override: HUDOverride) -> HUDDisplayMode {
        override.resolved(global: globalMode)
    }

    func cycleMode() {
        globalMode = globalMode.nextMode
    }

    func cycleCorner() {
        corner = corner.nextCorner
    }

    func sessionStarted(id: UUID, override: HUDOverride) {
        activeSessionOverrides[id] = override
        activeSessionOrder.removeAll { $0 == id }
        activeSessionOrder.append(id)
        LiveProcessSyncService.shared.notifyActivity()
        reconcileVisibility()
    }

    func updateSessionTarget(
        id: UUID,
        pid: pid_t,
        prefixPath: String?,
        executableName: String?
    ) {
        let incomingKey = HUDSessionTargetKey(
            pid: pid,
            prefixPath: prefixPath,
            executableName: executableName
        )
        if sessionTargets[id]?.key == incomingKey {
            return
        }

        var normalizedPrefixes: Set<String> = []
        let trimmedPrefix = prefixPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw = trimmedPrefix, !raw.isEmpty {
            normalizedPrefixes.insert(GameWindowTracker.normalizePathString(raw))
            let url = URL(fileURLWithPath: raw)
            normalizedPrefixes.insert(GameWindowTracker.normalizePathString(url.standardizedFileURL.path))
            normalizedPrefixes.insert(GameWindowTracker.normalizePathString(url.resolvingSymlinksInPath().path))
        }
        sessionTargets[id] = SessionTarget(
            key: incomingKey,
            pid: pid,
            prefixPath: trimmedPrefix,
            normalizedPrefixes: normalizedPrefixes,
            executableName: executableName
        )
        if HUDTrackingPolicy.shouldRunWindowTracking(
            activeSessionCount: activeSessionOrder.count,
            effectiveMode: effectiveMode
        ) {
            requestWindowTrackingSync()
        }
    }

    func sessionEnded(id: UUID) {
        activeSessionOverrides.removeValue(forKey: id)
        activeSessionOrder.removeAll { $0 == id }
        sessionTargets.removeValue(forKey: id)
        if activeSessionOverrides.isEmpty {
            latestFPS = nil
            latestFrameTimeMs = nil
            lastWSIUpdateAt = nil
            frameTimeHistory.removeAll()
            anchoredWindowBoundsCG = nil
            isAnchoredTargetForeground = false
        }
        reconcileVisibility()
    }

    func ingestLogLine(_ line: String) {
        guard let parsed = AccelVKWSIStatsParser.parse(line: line) else { return }
        latestFPS = parsed.fps
        latestFrameTimeMs = parsed.frameTimeMs
        lastWSIUpdateAt = Date()
        currentSample.fps = parsed.fps
        currentSample.frameTimeMs = parsed.frameTimeMs
        frameTimeHistory.append(parsed.frameTimeMs)
        if frameTimeHistory.count > 60 {
            frameTimeHistory.removeFirst(frameTimeHistory.count - 60)
        }
    }

    private func computeEffectiveMode() -> HUDDisplayMode {
        if let latestID = activeSessionOrder.last,
           let ov = activeSessionOverrides[latestID] {
            return ov.resolved(global: globalMode)
        }
        if isPreviewEnabled && globalMode != .off {
            return globalMode
        }
        return .off
    }

    private func reconcileVisibility() {
        let target = computeEffectiveMode()
        effectiveMode = target
        if target == .off {
            trackingGeneration &+= 1
            anchoredWindowBoundsCG = nil
            isAnchoredTargetForeground = false
            stopWindowTracking()
            stopPolling()
            panel?.orderOut(nil)
            return
        }

        if HUDTrackingPolicy.shouldRunWindowTracking(
            activeSessionCount: activeSessionOrder.count,
            effectiveMode: target
        ) {
            startPolling()
            startWindowTracking()
            if isAnchoredTargetForeground, let boundsCG = anchoredWindowBoundsCG {
                applyAnchoredBoundsCG(boundsCG, ensureVisible: true)
            } else {
                panel?.orderOut(nil)
            }
            requestWindowTrackingSync()
            return
        }

        // Desktop live preview fallback when no game session is active.
        trackingGeneration &+= 1
        anchoredWindowBoundsCG = nil
        isAnchoredTargetForeground = false
        stopWindowTracking()
        ensurePanel()
        repositionPreviewPanel()
        panel?.orderFrontRegardless()
        startPolling()
    }

    private func ensurePanel() {
        if panel != nil { return }
        let initialSize = panelSize(for: effectiveMode)
        let p = NSPanel(
            contentRect: NSRect(origin: CGPoint(x: 24, y: 24), size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: PerformanceHUDOverlayView(manager: self))
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: initialSize)
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        p.contentView = hosting
        panel = p
    }

    fileprivate func panelSize(for mode: HUDDisplayMode) -> NSSize {
        switch mode {
        case .off: return NSSize(width: 1, height: 1)
        case .minimalFPS: return NSSize(width: 128, height: 34)
        case .topBar: return NSSize(width: 560, height: 32)
        case .fullCard: return NSSize(width: 268, height: 158)
        }
    }

    private func repositionPanel() {
        guard effectiveMode != .off else { return }
        if !activeSessionOrder.isEmpty {
            if isAnchoredTargetForeground, let boundsCG = anchoredWindowBoundsCG {
                applyAnchoredBoundsCG(boundsCG, ensureVisible: true)
            }
            return
        }
        if isPreviewEnabled && globalMode != .off {
            repositionPreviewPanel()
        }
    }

    private func repositionPreviewPanel() {
        guard let panel, effectiveMode != .off else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let targetFrame = HUDWindowAnchorCalculator.screenPreviewPanelFrame(
            visibleScreenFrame: visibleFrame,
            panelSize: panelSize(for: effectiveMode),
            corner: corner,
            inset: 14
        )
        applyPanelFrameIfNeeded(targetFrame, on: panel)
    }

    private func applyAnchoredBoundsCG(_ boundsCG: CGRect, ensureVisible: Bool) {
        guard effectiveMode != .off else { return }
        let metrics = HUDWindowAnchorMetrics()
        let size = panelSize(for: effectiveMode)
        guard HUDWindowAnchorCalculator.shouldDisplayHUD(
            forWindowBounds: boundsCG,
            panelSize: size,
            metrics: metrics
        ) else {
            isAnchoredTargetForeground = false
            panel?.orderOut(nil)
            return
        }

        ensurePanel()
        guard let panel else { return }

        let screens = NSScreen.screens
        let primaryScreen = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
        let primaryMaxY = primaryScreen?.frame.maxY ?? 900
        let windowFrameAppKit = HUDWindowAnchorCalculator.convertCGWindowBoundsToAppKit(
            boundsCG,
            primaryScreenMaxY: primaryMaxY
        )

        let windowCenter = CGPoint(x: windowFrameAppKit.midX, y: windowFrameAppKit.midY)
        let containingScreen = screens.first(where: { $0.frame.contains(windowCenter) })
            ?? screens.max(by: { lhs, rhs in
                let lRect = lhs.frame.intersection(windowFrameAppKit)
                let rRect = rhs.frame.intersection(windowFrameAppKit)
                let lArea = lRect.isNull ? 0 : lRect.width * lRect.height
                let rArea = rRect.isNull ? 0 : rRect.width * rRect.height
                return lArea < rArea
            })
            ?? NSScreen.main
            ?? primaryScreen

        let screenFrame = containingScreen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let isFullscreen = HUDWindowAnchorCalculator.isWindowFullscreen(
            windowFrameAppKit,
            screenFrameAppKit: screenFrame,
            tolerance: metrics.fullscreenTolerance
        )
        let targetFrame = HUDWindowAnchorCalculator.panelFrame(
            forWindowFrame: windowFrameAppKit,
            isFullscreen: isFullscreen,
            panelSize: size,
            corner: corner,
            metrics: metrics,
            clampBounds: screenFrame
        )

        applyPanelFrameIfNeeded(targetFrame, on: panel)
        if ensureVisible {
            panel.orderFrontRegardless()
        }
    }

    private func applyPanelFrameIfNeeded(_ targetFrame: CGRect, on panel: NSPanel) {
        guard targetFrame.origin.x.isFinite,
              targetFrame.origin.y.isFinite,
              targetFrame.width.isFinite,
              targetFrame.height.isFinite,
              targetFrame.width > 0,
              targetFrame.height > 0 else {
            return
        }
        let current = panel.frame
        let unchanged = abs(current.origin.x - targetFrame.origin.x) <= 0.5
            && abs(current.origin.y - targetFrame.origin.y) <= 0.5
            && abs(current.size.width - targetFrame.size.width) <= 0.5
            && abs(current.size.height - targetFrame.size.height) <= 0.5
        if !unchanged {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func activeTrackingTargets() -> [SessionTarget] {
        var targets: [SessionTarget] = []
        for sessionID in activeSessionOrder.reversed() {
            guard let override = activeSessionOverrides[sessionID],
                  override.resolved(global: globalMode) != .off,
                  let target = sessionTargets[sessionID] else {
                continue
            }
            targets.append(target)
        }
        return targets
    }

    private func requestWindowTrackingSync() {
        guard HUDTrackingPolicy.shouldRunWindowTracking(
            activeSessionCount: activeSessionOrder.count,
            effectiveMode: effectiveMode
        ) else {
            return
        }
        if trackingInFlight {
            trackingNeedsResync = true
            return
        }

        let targets = activeTrackingTargets()
        guard !targets.isEmpty else {
            anchoredWindowBoundsCG = nil
            isAnchoredTargetForeground = false
            panel?.orderOut(nil)
            return
        }

        trackingInFlight = true
        trackingNeedsResync = false
        let generation = trackingGeneration
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let negativeCache = resources.negativeProcessCache

        metricsQueue.async { [weak self] in
            let snapshot = GameWindowTracker.probe(
                targets: targets,
                frontmostAppPID: frontmostPID,
                ownPID: ownPID,
                negativeCache: negativeCache
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.trackingInFlight = false
                if self.trackingGeneration == generation {
                    self.applyTrackingSnapshot(snapshot)
                }
                if self.trackingNeedsResync {
                    self.trackingNeedsResync = false
                    self.requestWindowTrackingSync()
                }
            }
        }
    }

    private func applyTrackingSnapshot(_ snapshot: WindowTrackingSnapshot) {
        guard !activeSessionOrder.isEmpty, effectiveMode != .off else {
            anchoredWindowBoundsCG = nil
            isAnchoredTargetForeground = false
            panel?.orderOut(nil)
            return
        }

        guard snapshot.isForeground, let targetWindow = snapshot.window else {
            anchoredWindowBoundsCG = nil
            isAnchoredTargetForeground = false
            panel?.orderOut(nil)
            return
        }

        let metrics = HUDWindowAnchorMetrics()
        let size = panelSize(for: effectiveMode)
        guard HUDWindowAnchorCalculator.shouldDisplayHUD(
            forWindowBounds: targetWindow.boundsCG,
            panelSize: size,
            metrics: metrics
        ) else {
            anchoredWindowBoundsCG = nil
            isAnchoredTargetForeground = false
            panel?.orderOut(nil)
            return
        }

        anchoredWindowBoundsCG = targetWindow.boundsCG
        isAnchoredTargetForeground = true
        applyAnchoredBoundsCG(targetWindow.boundsCG, ensureVisible: true)
    }

    private func registerWorkspaceObserversIfNeeded() {
        guard !resources.hasWorkspaceObservers else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification
        ]
        let observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard !self.activeSessionOrder.isEmpty, self.effectiveMode != .off else { return }
                    self.requestWindowTrackingSync()
                }
            }
        }
        resources.setWorkspaceObservers(observers)
    }

    private func startWindowTracking() {
        guard HUDTrackingPolicy.shouldRunWindowTracking(
            activeSessionCount: activeSessionOrder.count,
            effectiveMode: effectiveMode
        ) else {
            return
        }
        registerWorkspaceObserversIfNeeded()
        guard !resources.hasTrackingTimer else { return }
        let timer = DispatchSource.makeTimerSource(queue: metricsQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(160),
            repeating: .milliseconds(160),
            leeway: .milliseconds(50)
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard HUDTrackingPolicy.shouldRunWindowTracking(
                    activeSessionCount: self.activeSessionOrder.count,
                    effectiveMode: self.effectiveMode
                ) else {
                    self.stopWindowTracking()
                    return
                }
                self.requestWindowTrackingSync()
            }
        }
        resources.setTrackingTimer(timer)
        timer.resume()
    }

    private func stopWindowTracking() {
        resources.setTrackingTimer(nil)
        resources.removeWorkspaceObservers()
        resources.clearNegativeProcessCache()
        trackingNeedsResync = false
    }

    private func startPolling() {
        if resources.hasPollTimer { return }
        let timer = DispatchSource.makeTimerSource(queue: metricsQueue)
        timer.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.panel?.isVisible == true else { return }
                // Expire stale WSI FPS after 4 seconds of silence.
                if let last = self.lastWSIUpdateAt, Date().timeIntervalSince(last) > 4.0 {
                    self.latestFPS = nil
                    self.latestFrameTimeMs = nil
                }
                let fps = self.latestFPS
                let dt = self.latestFrameTimeMs
                let poller = self.poller
                let sample = await Task.detached(priority: .utility) {
                    poller.sample(latestFPS: fps, latestFrameTimeMs: dt)
                }.value
                guard self.panel?.isVisible == true else { return }
                self.currentSample = sample
            }
        }
        resources.setPollTimer(timer)
        timer.resume()
    }

    private func stopPolling() {
        resources.setPollTimer(nil)
    }
}

private struct PerformanceHUDOverlayView: View {
    @ObservedObject var manager: PerformanceHUDManager

    var body: some View {
        let size = manager.panelSize(for: manager.effectiveMode)
        Group {
            switch manager.effectiveMode {
            case .off:
                EmptyView()
            case .minimalFPS:
                minimalView
            case .topBar:
                topBarView
            case .fullCard:
                fullCardView
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private var fpsText: String {
        if let fps = manager.currentSample.fps {
            return String(format: "%.0f FPS", fps)
        }
        return String(format: "GPU %.0f%%", manager.currentSample.gpuUtilizationPercent)
    }

    private var vramGBText: String {
        let used = Double(manager.currentSample.vramUsedBytes) / 1_073_741_824.0
        let total = Double(manager.currentSample.vramTotalBytes) / 1_073_741_824.0
        if total > 0.1 {
            return String(format: "%.1f/%.0fG", used, total)
        }
        return String(format: "%.1fG", used)
    }

    private var minimalView: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.green)
                .frame(width: 6, height: 6)
            Text(fpsText)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.75))
    }

    private var topBarView: some View {
        HStack(spacing: 12) {
            if let fps = manager.currentSample.fps {
                metricTag("FPS", String(format: "%.0f", fps), color: .green)
                if let dt = manager.currentSample.frameTimeMs {
                    metricTag("FT", String(format: "%.1fms", dt), color: .mint)
                }
            }
            metricTag("GPU", String(format: "%.0f%%", manager.currentSample.gpuUtilizationPercent), color: .cyan)
            metricTag("VRAM", vramGBText, color: .blue)
            if let temp = manager.currentSample.gpuTempCelsius {
                metricTag("TEMP", String(format: "%.0f°C", temp), color: temp >= 80 ? .orange : .yellow)
            }
            if let watts = manager.currentSample.gpuPowerWatts {
                metricTag("PWR", String(format: "%.0fW", watts), color: .orange)
            }
            metricTag("CPU", String(format: "%.0f%%", manager.currentSample.cpuUtilizationPercent), color: .white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.80), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.75))
    }

    private var fullCardView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(manager.currentSample.gpuName.isEmpty ? "Vulmet HUD" : manager.currentSample.gpuName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                if let fps = manager.currentSample.fps {
                    Text(String(format: "%.1f FPS", fps))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 10) {
                metricTag("GPU", String(format: "%.0f%%", manager.currentSample.gpuUtilizationPercent), color: .cyan)
                metricTag("VRAM", vramGBText, color: .blue)
                metricTag("CPU", String(format: "%.0f%%", manager.currentSample.cpuUtilizationPercent), color: .white)
            }

            HStack(spacing: 10) {
                if let clk = manager.currentSample.gpuClockMHz {
                    metricTag("CLK", "\(clk)MHz", color: .teal)
                }
                if let temp = manager.currentSample.gpuTempCelsius {
                    metricTag("TEMP", String(format: "%.0f°C", temp), color: temp >= 80 ? .orange : .yellow)
                }
                if let pwr = manager.currentSample.gpuPowerWatts {
                    metricTag("PWR", String(format: "%.0fW", pwr), color: .orange)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("FRAMETIME")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    if let dt = manager.currentSample.frameTimeMs {
                        Text(String(format: "%.2f ms", dt))
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.mint)
                    } else {
                        Text("-- ms")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                FrameTimeSparkline(samples: manager.frameTimeHistory)
                    .frame(height: 36)
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.75))
    }

    private func metricTag(_ label: String, _ value: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
    }
}

private struct FrameTimeSparkline: View {
    let samples: [Double]

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let bgRect = CGRect(origin: .zero, size: size)
            let bgPath = Path(roundedRect: bgRect, cornerRadius: 4, style: .continuous)
            context.fill(bgPath, with: .color(Color.white.opacity(0.06)))

            guard samples.count >= 2 else { return }
            let maxVal = max(33.3, samples.max() ?? 33.3)
            let usableHeight = max(0, size.height - 4)
            var linePath = Path()
            let stepX = size.width / CGFloat(max(1, samples.count - 1))
            for (idx, val) in samples.enumerated() {
                let x = CGFloat(idx) * stepX
                let clamped = min(maxVal, max(0, val))
                let y = size.height - (CGFloat(clamped / maxVal) * usableHeight) - 2
                if idx == 0 {
                    linePath.move(to: CGPoint(x: x, y: y))
                } else {
                    linePath.addLine(to: CGPoint(x: x, y: y))
                }
            }
            context.stroke(linePath, with: .color(.mint), lineWidth: 1.5)
        }
    }
}
