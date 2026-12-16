import Darwin
import Foundation

public struct RawProcessRecord: Equatable, Sendable {
    public let pid: Int32
    public let executablePath: String
    public let arguments: [String]
    public let environment: [String: String]
    public let startTime: Date?

    public init(
        pid: Int32,
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        startTime: Date? = nil
    ) {
        self.pid = pid
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.startTime = startTime
    }
}

public struct WineRunningProcess: Identifiable, Equatable, Sendable {
    public let pid: Int32
    public let windowsExecutableName: String
    public let commandSummary: String
    public let fullCommandLine: String
    public let winePrefix: String
    public let elapsedSeconds: TimeInterval
    public let isWineService: Bool
    public let isSteamProcess: Bool

    public var id: Int32 { pid }

    public init(
        pid: Int32,
        windowsExecutableName: String,
        commandSummary: String,
        fullCommandLine: String,
        winePrefix: String,
        elapsedSeconds: TimeInterval,
        isWineService: Bool,
        isSteamProcess: Bool
    ) {
        self.pid = pid
        self.windowsExecutableName = windowsExecutableName
        self.commandSummary = commandSummary
        self.fullCommandLine = fullCommandLine
        self.winePrefix = winePrefix
        self.elapsedSeconds = elapsedSeconds
        self.isWineService = isWineService
        self.isSteamProcess = isSteamProcess
    }
}

public enum ProcessTerminationResult: Equatable, Sendable {
    case terminatedGracefully
    case forceKilled
    case alreadyExited
    case prefixMismatch
    case failed(errnoCode: Int32)
}

/// Result of inspecting a single candidate process incarnation for Wine/Windows membership.
public enum ProcessInspectionOutcome: Equatable, Sendable {
    case record(RawProcessRecord)
    case inaccessible
    case transientFailure
}

private final class LockedProcessPIDNegativeCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: ProcessPIDNegativeCache

    init(maxEntries: Int = 2048) {
        self.cache = ProcessPIDNegativeCache(maxEntries: maxEntries)
    }

    func pruneAndFilterMisses(_ incarnations: [ProcessIncarnationKey]) -> [ProcessIncarnationKey] {
        let livePIDs = Set(incarnations.map(\.pid))
        lock.lock()
        defer { lock.unlock() }
        cache.prune(retaining: livePIDs)
        return incarnations.filter { !cache.contains($0) }
    }

    func insertAll(_ keys: [ProcessIncarnationKey]) {
        guard !keys.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            cache.insert(key)
        }
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
    }
}

public enum ContainerProcessMonitor {
    private static let nonWineNegativeCache = LockedProcessPIDNegativeCache()

    private static let wineSystemServiceNames: Set<String> = [
        "wineserver",
        "services.exe",
        "winedevice.exe",
        "plugplay.exe",
        "svchost.exe",
        "rpcss.exe",
        "explorer.exe",
        "conhost.exe",
        "tabtip.exe",
        "start.exe",
        "wineboot.exe",
        "winemenubuilder.exe",
        "rundll32.exe",
        "crss.exe",
        "winedbg.exe",
    ]

    private static let steamProcessNames: Set<String> = [
        "steam.exe",
        "steamwebhelper.exe",
        "steamservice.exe",
        "steamerrorreporter.exe",
        "steamerrorreporter64.exe",
        "gameoverlayui.exe",
        "gameoverlayui64.exe",
        "steammonitor.exe",
        "steamsysinfo.exe",
        "hardwareupdater.exe",
        "fossilize_replay.exe",
        "steamcmd.exe",
        "gldriverquery.exe",
        "vulkandriverquery.exe",
        "streaming_client.exe",
        "write_mini_dmp.exe",
    ]

    private static let ignoredHostProcessNames: Set<String> = [
        "vulmet",
        // Legacy compatibility: ignore any older Port86 host launcher process name during scans.
        "port86",
        "zsh",
        "bash",
        "sh",
        "dash",
        "fish",
        "osascript",
        "terminal",
        "iterm2",
        "ps",
        "pgrep",
        "winetricks",
        "curl",
        "tar",
        "python",
        "python3",
        "git",
        "swift",
        "finder",
        "mdworker",
        "mdworker_shared",
        "spotlight",
        "tail",
        "cat",
        "grep",
        "rg",
    ]

    public static func normalizePrefixPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var standardized = URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    /// Parses a macOS `KERN_PROCARGS2` raw buffer into `(executablePath, arguments, environment)`.
    public static func parseKernProcArgs2(_ data: Data) -> (executablePath: String, arguments: [String], environment: [String: String])? {
        guard data.count >= MemoryLayout<Int32>.size else { return nil }
        let argc: Int32 = data.withUnsafeBytes { raw in
            raw.loadUnaligned(as: Int32.self)
        }
        guard argc >= 0 && argc < 4096 else { return nil }

        let bytes = [UInt8](data)
        var idx = MemoryLayout<Int32>.size

        func readCString() -> String? {
            guard idx < bytes.count else { return nil }
            let start = idx
            while idx < bytes.count && bytes[idx] != 0 {
                idx += 1
            }
            let str = String(decoding: bytes[start..<idx], as: UTF8.self)
            if idx < bytes.count && bytes[idx] == 0 {
                idx += 1
            }
            return str
        }

        guard let execPath = readCString() else { return nil }

        // Skip null alignment padding between exec_path and argv[0].
        while idx < bytes.count && bytes[idx] == 0 {
            idx += 1
        }

        var arguments: [String] = []
        arguments.reserveCapacity(Int(argc))
        for _ in 0..<Int(argc) {
            guard let arg = readCString() else { break }
            arguments.append(arg)
        }

        var environment: [String: String] = [:]
        while idx < bytes.count {
            if bytes[idx] == 0 {
                idx += 1
                continue
            }
            guard let entry = readCString(), !entry.isEmpty else { break }
            if let eqIdx = entry.firstIndex(of: "=") {
                let key = String(entry[..<eqIdx])
                let value = String(entry[entry.index(after: eqIdx)...])
                if !key.isEmpty {
                    environment[key] = value
                }
            }
        }

        return (execPath, arguments, environment)
    }

    /// Extracts the Windows executable display name (e.g. `game.exe`, `steam.exe`, `wineserver`)
    /// from a Wine process's executable path and argument list.
    public static func extractWindowsExecutableName(executablePath: String, arguments: [String]) -> String {
        let execBase = URL(fileURLWithPath: executablePath).lastPathComponent
        if execBase.lowercased() == "wineserver" {
            return "wineserver"
        }

        // Scan arguments for the primary Windows binary (.exe / .msi / .bat / .cmd).
        // If explorer /desktop=... wraps another executable, prefer the wrapped executable.
        var exeCandidates: [String] = []
        for token in arguments {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("/") && !trimmed.lowercased().hasSuffix(".exe")
                && !trimmed.lowercased().hasSuffix(".msi")
                && !trimmed.lowercased().hasSuffix(".bat")
                && !trimmed.lowercased().hasSuffix(".cmd") {
                continue
            }
            let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
            let last = URL(fileURLWithPath: normalized).lastPathComponent
            let lower = last.lowercased()
            if lower.hasSuffix(".exe") || lower.hasSuffix(".msi") || lower.hasSuffix(".bat") || lower.hasSuffix(".cmd") {
                exeCandidates.append(last)
            }
        }

        if let nonWrapper = exeCandidates.first(where: {
            let lower = $0.lowercased()
            return lower != "explorer.exe" && lower != "start.exe" && lower != "cmd.exe" && lower != "msiexec.exe"
        }) {
            return nonWrapper
        }
        if let firstExe = exeCandidates.first {
            return firstExe
        }

        // Fallback: check argv[0] for Wine-style windows command names like "C:\windows\system32\services.exe"
        if let arg0 = arguments.first, !arg0.isEmpty {
            let normalized = arg0.replacingOccurrences(of: "\\", with: "/")
            let last = URL(fileURLWithPath: normalized).lastPathComponent
            if !last.isEmpty && !isWineLoaderBinary(last) {
                return last
            }
        }

        return execBase.isEmpty ? "wine" : execBase
    }

    private static func isWineLoaderBinary(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "wine"
            || lower == "wine64"
            || lower == "wine-preloader"
            || lower == "wine64-preloader"
            || lower == "wine-loader"
            || lower == "wineloader"
            || lower == "wineloader64"
    }

    public static func isWineOrWindowsProcess(_ record: RawProcessRecord) -> Bool {
        let execBase = URL(fileURLWithPath: record.executablePath).lastPathComponent.lowercased()
        if ignoredHostProcessNames.contains(execBase) {
            return false
        }
        if execBase == "wineserver" || isWineLoaderBinary(execBase) || execBase.hasPrefix("wine") {
            return true
        }
        if let arg0 = record.arguments.first {
            let normalized = arg0.replacingOccurrences(of: "\\", with: "/")
            let base = URL(fileURLWithPath: normalized).lastPathComponent.lowercased()
            if base.hasSuffix(".exe") || base == "wineserver" || isWineLoaderBinary(base) {
                return true
            }
            if arg0.count >= 3 {
                let second = arg0[arg0.index(after: arg0.startIndex)]
                let third = arg0[arg0.index(arg0.startIndex, offsetBy: 2)]
                if second == ":" && (third == "\\" || third == "/") {
                    return true
                }
            }
        }
        return false
    }

    /// Returns `true` when `record` has a non-empty `WINEPREFIX` environment variable and
    /// identifies as a Wine or Windows process (so it must never be placed in the non-Wine negative cache).
    public static func isTrackedWineCandidate(_ record: RawProcessRecord) -> Bool {
        guard let rawPrefix = record.environment["WINEPREFIX"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPrefix.isEmpty else {
            return false
        }
        return isWineOrWindowsProcess(record)
    }

    /// Pure-Swift cached process scan pipeline used by `listOwnProcessRecords()` and unit tests.
    /// Prunes exited PIDs, skips `inspect` for incarnations present in `cache`, never negative-caches
    /// Wine/Windows prefix candidates or transient failures, and negative-caches confirmed non-Wine
    /// host processes keyed by `(pid, startTimeSec, startTimeUsec, comm)`.
    public static func scanProcessIncarnations(
        _ incarnations: [ProcessIncarnationKey],
        cache: inout ProcessPIDNegativeCache,
        inspect: (ProcessIncarnationKey) -> ProcessInspectionOutcome
    ) -> [RawProcessRecord] {
        let livePIDs = Set(incarnations.map(\.pid))
        cache.prune(retaining: livePIDs)

        var records: [RawProcessRecord] = []
        for incarnation in incarnations {
            if cache.contains(incarnation) {
                continue
            }
            switch inspect(incarnation) {
            case .record(let record):
                if isTrackedWineCandidate(record) {
                    records.append(record)
                } else {
                    cache.insert(incarnation)
                }
            case .inaccessible:
                cache.insert(incarnation)
            case .transientFailure:
                break
            }
        }
        return records
    }

    /// Clears the shared non-Wine process negative cache.
    public static func resetNonWineNegativeCache() {
        nonWineNegativeCache.removeAll()
    }

    public static func summarizeCommand(executablePath: String, arguments: [String]) -> String {
        let filtered = arguments.filter { token in
            let base = URL(fileURLWithPath: token).lastPathComponent.lowercased()
            return !isWineLoaderBinary(base)
        }
        let raw = filtered.isEmpty
            ? (arguments.isEmpty ? executablePath : arguments.joined(separator: " "))
            : filtered.joined(separator: " ")
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 140 {
            return trimmed
        }
        let prefix = trimmed.prefix(137)
        return "\(prefix)..."
    }

    /// Pure-Swift filter that selects only Wine/Windows processes belonging to `prefixPath`.
    public static func filterProcesses(
        from records: [RawProcessRecord],
        prefixPath: String,
        now: Date = Date()
    ) -> [WineRunningProcess] {
        let targetPrefix = normalizePrefixPath(prefixPath)
        guard !targetPrefix.isEmpty else { return [] }

        var results: [WineRunningProcess] = []
        for record in records {
            guard let rawPrefix = record.environment["WINEPREFIX"], !rawPrefix.isEmpty else {
                continue
            }
            guard normalizePrefixPath(rawPrefix) == targetPrefix else {
                continue
            }
            guard isWineOrWindowsProcess(record) else {
                continue
            }

            let winName = extractWindowsExecutableName(
                executablePath: record.executablePath,
                arguments: record.arguments
            )
            let lowerName = winName.lowercased()
            let isService = wineSystemServiceNames.contains(lowerName)
            let elapsed = record.startTime.map { max(0, now.timeIntervalSince($0)) } ?? 0
            let fullCmd = record.arguments.isEmpty
                ? record.executablePath
                : record.arguments.joined(separator: " ")
            let lowerCmd = fullCmd.replacingOccurrences(of: "\\", with: "/").lowercased()
            let isSteamBinHelper = lowerCmd.contains("/steam/bin/") && !lowerCmd.contains("/steamapps/")
            let isSteam = steamProcessNames.contains(lowerName) || isSteamBinHelper
            let summary = summarizeCommand(
                executablePath: record.executablePath,
                arguments: record.arguments
            )

            results.append(WineRunningProcess(
                pid: record.pid,
                windowsExecutableName: winName,
                commandSummary: summary,
                fullCommandLine: fullCmd,
                winePrefix: targetPrefix,
                elapsedSeconds: elapsed,
                isWineService: isService,
                isSteamProcess: isSteam
            ))
        }

        return results.sorted { lhs, rhs in
            if lhs.isWineService != rhs.isWineService {
                return !lhs.isWineService
            }
            let nameOrder = lhs.windowsExecutableName.localizedCaseInsensitiveCompare(rhs.windowsExecutableName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.pid < rhs.pid
        }
    }

    public static func formatElapsedDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%dh %02dm", hours, minutes)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// Returns `true` iff `proc` is the main `steamwebhelper.exe` browser process (owns the visible
    /// Steam windows and macOS Dock/menu bar app) rather than a child `--type=gpu-process`/`renderer`/`utility`.
    public static func isMainSteamWebHelperProcess(_ proc: WineRunningProcess) -> Bool {
        guard proc.windowsExecutableName.lowercased() == "steamwebhelper.exe" else {
            return false
        }
        let lower = proc.fullCommandLine.lowercased()
        if lower.contains("--type=") {
            return false
        }
        return lower.contains("-steampid=") || lower.contains("-nocrashdialog")
    }

    /// Parses `-startcount=<N>` from a main `steamwebhelper.exe` command line, if present.
    public static func steamWebHelperStartCount(_ proc: WineRunningProcess) -> Int? {
        let lower = proc.fullCommandLine.lowercased()
        guard let range = lower.range(of: "-startcount=") else { return nil }
        let tail = lower[range.upperBound...]
        let digits = tail.prefix(while: { $0.isNumber })
        return digits.isEmpty ? nil : Int(digits)
    }

    // MARK: - Live macOS Process Inspection (Read-Only)

    public static func inspectProcess(pid: Int32) -> RawProcessRecord? {
        guard pid > 0 else { return nil }

        var bsdInfo = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let gotInfo = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
        guard gotInfo == bsdSize else { return nil }
        guard bsdInfo.pbi_uid == getuid() else { return nil }

        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = Data(count: size)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress else { return false }
            return sysctl(&mib, UInt32(mib.count), ptr, &size, nil, 0) == 0
        }
        guard ok else { return nil }
        if size < buffer.count {
            buffer = buffer.prefix(size)
        }
        guard let parsed = parseKernProcArgs2(buffer) else { return nil }

        let startSeconds = TimeInterval(bsdInfo.pbi_start_tvsec)
            + TimeInterval(bsdInfo.pbi_start_tvusec) / 1_000_000.0
        let startDate = startSeconds > 0 ? Date(timeIntervalSince1970: startSeconds) : nil

        return RawProcessRecord(
            pid: pid,
            executablePath: parsed.executablePath,
            arguments: parsed.arguments,
            environment: parsed.environment,
            startTime: startDate
        )
    }

    /// Collects all system PIDs using a `proc_listallpids`-compatible callback.
    ///
    /// macOS `proc_listallpids(buffer, buffersize)` takes `buffersize` in bytes and returns
    /// the **number of PIDs** written (not bytes). When the buffer fills to capacity
    /// (`returnedCount >= capacity`), this retries with an expanded buffer to avoid truncating
    /// PIDs on busy systems.
    public static func collectAllPIDs(
        maxAttempts: Int = 4,
        initialPadding: Int = 128,
        probeCount: () -> Int32 = { proc_listallpids(nil, 0) },
        fillBuffer: (_ buffer: UnsafeMutablePointer<Int32>, _ byteSize: Int32) -> Int32 = { ptr, byteSize in
            proc_listallpids(UnsafeMutableRawPointer(ptr), byteSize)
        }
    ) -> [Int32] {
        let attempts = max(1, maxAttempts)
        let estimatedCount = probeCount()
        guard estimatedCount > 0 else { return [] }

        let maxCapacity = 1_048_576
        let padding = max(0, initialPadding)
        var capacity = min(max(1, Int(estimatedCount) + padding), maxCapacity)

        for attempt in 0..<attempts {
            let byteSize = capacity * MemoryLayout<Int32>.stride
            guard byteSize <= Int(Int32.max) else { break }

            var pids = [Int32](repeating: 0, count: capacity)
            let returnedCount = pids.withUnsafeMutableBufferPointer { buf -> Int32 in
                guard let base = buf.baseAddress else { return -1 }
                return fillBuffer(base, Int32(byteSize))
            }
            guard returnedCount > 0 else { return [] }

            let validCount = min(Int(returnedCount), pids.count)
            if Int(returnedCount) < pids.count || attempt == attempts - 1 {
                return Array(pids.prefix(validCount))
            }

            // Buffer filled to capacity; processes may have been truncated. Grow and retry.
            let nextProbe = Int(probeCount())
            let expanded = max(capacity * 2, max(nextProbe, capacity) + max(256, padding))
            let nextCapacity = min(expanded, maxCapacity)
            if nextCapacity <= capacity {
                return Array(pids.prefix(validCount))
            }
            capacity = nextCapacity
        }
        return []
    }

    /// Builds a dictionary keyed by normalized canonical prefix path, keeping the first element
    /// when multiple paths (such as symlinks or trailing-slash aliases) resolve to the same prefix.
    /// Entries whose paths normalize to empty are omitted.
    public static func mapByNormalizedPrefixPath<Value>(
        _ items: [Value],
        path: (Value) -> String,
        normalizer: (String) -> String = normalizePrefixPath
    ) -> [String: Value] {
        Dictionary(
            items.compactMap { item -> (String, Value)? in
                let normalized = normalizer(path(item))
                guard !normalized.isEmpty else { return nil }
                return (normalized, item)
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    public static func listOwnProcessRecords() -> [RawProcessRecord] {
        let incarnations = collectOwnProcessIncarnations()
        guard !incarnations.isEmpty else {
            nonWineNegativeCache.removeAll()
            return []
        }

        let toInspect = nonWineNegativeCache.pruneAndFilterMisses(incarnations)
        guard !toInspect.isEmpty else { return [] }

        var records: [RawProcessRecord] = []
        var newlyNegative: [ProcessIncarnationKey] = []
        for incarnation in toInspect {
            switch inspectProcessOutcome(for: incarnation) {
            case .record(let record):
                if isTrackedWineCandidate(record) {
                    records.append(record)
                } else if incarnation.hasValidStartTime {
                    newlyNegative.append(incarnation)
                }
            case .inaccessible:
                if incarnation.hasValidStartTime {
                    newlyNegative.append(incarnation)
                }
            case .transientFailure:
                break
            }
        }
        nonWineNegativeCache.insertAll(newlyNegative)
        return records
    }

    /// Fetches all processes owned by the current effective UID in a single `KERN_PROC_UID` sysctl
    /// (falling back to `collectAllPIDs()` + `PROC_PIDTBSDINFO` if sysctl fails).
    private static func collectOwnProcessIncarnations() -> [ProcessIncarnationKey] {
        let selfPID = getpid()
        let euid = geteuid()
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(euid)]
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs: [kinfo_proc] = []
        var actualSize = 0
        var succeeded = false

        for attempt in 0..<3 {
            var size = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else {
                break
            }
            let extraSlots = 32 * (1 << attempt)
            let capacity = max(1, (size / stride) + extraSlots)
            var buffer = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            var bufferBytes = capacity * stride
            if sysctl(&mib, UInt32(mib.count), &buffer, &bufferBytes, nil, 0) == 0 {
                procs = buffer
                actualSize = min(bufferBytes, capacity * stride)
                succeeded = actualSize > 0
                break
            }
            if errno != ENOMEM {
                break
            }
        }

        if succeeded {
            let count = min(procs.count, actualSize / stride)
            var result: [ProcessIncarnationKey] = []
            result.reserveCapacity(count)
            for i in 0..<count {
                let proc = procs[i]
                let pid = proc.kp_proc.p_pid
                guard pid > 1, pid != selfPID else { continue }
                let start = proc.kp_proc.p_un.__p_starttime
                let comm = withUnsafeBytes(of: proc.kp_proc.p_comm) { raw -> String in
                    let bytes = raw.prefix { $0 != 0 }
                    return String(decoding: bytes, as: UTF8.self)
                }
                result.append(ProcessIncarnationKey(
                    pid: pid,
                    startTimeSec: Int64(start.tv_sec),
                    startTimeUsec: Int32(start.tv_usec),
                    comm: comm
                ))
            }
            return result
        }

        // Fallback: enumerate all PIDs and filter via PROC_PIDTBSDINFO.
        let pids = collectAllPIDs()
        guard !pids.isEmpty else { return [] }
        let myUID = getuid()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        var fallback: [ProcessIncarnationKey] = []
        fallback.reserveCapacity(min(pids.count, 128))
        for pid in pids {
            guard pid > 1, pid != selfPID else { continue }
            var bsdInfo = proc_bsdinfo()
            let gotInfo = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
            guard gotInfo == bsdSize, bsdInfo.pbi_uid == myUID else { continue }
            let comm = withUnsafeBytes(of: bsdInfo.pbi_name) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            let resolvedComm: String
            if !comm.isEmpty {
                resolvedComm = comm
            } else {
                resolvedComm = withUnsafeBytes(of: bsdInfo.pbi_comm) { raw -> String in
                    let bytes = raw.prefix { $0 != 0 }
                    return String(decoding: bytes, as: UTF8.self)
                }
            }
            fallback.append(ProcessIncarnationKey(
                pid: pid,
                startTimeSec: Int64(bitPattern: bsdInfo.pbi_start_tvsec),
                startTimeUsec: Int32(truncatingIfNeeded: bsdInfo.pbi_start_tvusec),
                comm: resolvedComm
            ))
        }
        return fallback
    }

    private static func inspectProcessOutcome(for incarnation: ProcessIncarnationKey) -> ProcessInspectionOutcome {
        let pid = incarnation.pid
        guard pid > 0 else { return .transientFailure }

        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        if sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) != 0 {
            let err = errno
            if err == EPERM || err == EACCES {
                return .inaccessible
            }
            return .transientFailure
        }
        guard size > 0 else { return .transientFailure }

        var buffer = Data(count: size)
        var readErr: Int32 = 0
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ptr = raw.baseAddress else { return false }
            if sysctl(&mib, UInt32(mib.count), ptr, &size, nil, 0) == 0 {
                return true
            }
            readErr = errno
            return false
        }
        guard ok else {
            if readErr == EPERM || readErr == EACCES {
                return .inaccessible
            }
            return .transientFailure
        }
        if size < buffer.count {
            buffer = buffer.prefix(size)
        }
        guard let parsed = parseKernProcArgs2(buffer) else {
            return .transientFailure
        }

        let startSeconds = TimeInterval(incarnation.startTimeSec)
            + TimeInterval(incarnation.startTimeUsec) / 1_000_000.0
        let startDate = startSeconds > 0 ? Date(timeIntervalSince1970: startSeconds) : nil

        return .record(RawProcessRecord(
            pid: pid,
            executablePath: parsed.executablePath,
            arguments: parsed.arguments,
            environment: parsed.environment,
            startTime: startDate
        ))
    }

    public static func runningProcesses(forPrefix prefixPath: String, now: Date = Date()) -> [WineRunningProcess] {
        let records = listOwnProcessRecords()
        return filterProcesses(from: records, prefixPath: prefixPath, now: now)
    }

    /// Extracts `WINEMSYNC` / `WINEESYNC` flags from the live `wineserver` (or fallback active Wine
    /// process) owning `prefixPath` so out-of-band `wine reg` helpers match the server's sync mode.
    public static func extractLiveWineserverSyncEnvironment(
        from records: [RawProcessRecord],
        prefixPath: String
    ) -> [String: String] {
        let targetPrefix = normalizePrefixPath(prefixPath)
        guard !targetPrefix.isEmpty else { return [:] }

        var fallback: [String: String]?
        for record in records {
            guard let rawPrefix = record.environment["WINEPREFIX"], !rawPrefix.isEmpty,
                  normalizePrefixPath(rawPrefix) == targetPrefix,
                  isWineOrWindowsProcess(record) else {
                continue
            }
            var syncEnv: [String: String] = [:]
            if let msync = record.environment["WINEMSYNC"], !msync.isEmpty {
                syncEnv["WINEMSYNC"] = msync
            }
            if let esync = record.environment["WINEESYNC"], !esync.isEmpty {
                syncEnv["WINEESYNC"] = esync
            }
            let winName = extractWindowsExecutableName(
                executablePath: record.executablePath,
                arguments: record.arguments
            ).lowercased()
            if winName == "wineserver" {
                return syncEnv
            }
            if fallback == nil && !syncEnv.isEmpty {
                fallback = syncEnv
            }
        }
        return fallback ?? [:]
    }

    /// Queries the live `wineserver` for `prefixPath` to obtain its active `WINEMSYNC`/`WINEESYNC` flags.
    public static func liveWineserverSyncEnvironment(forPrefix prefixPath: String) -> [String: String] {
        extractLiveWineserverSyncEnvironment(from: listOwnProcessRecords(), prefixPath: prefixPath)
    }

    /// Scans own processes once and groups matching Wine/Windows processes by normalized prefix path.
    public static func runningProcessesByPrefix(
        forPrefixes prefixPaths: [String],
        now: Date = Date()
    ) -> [String: [WineRunningProcess]] {
        let uniquePrefixes = Array(Set(prefixPaths.map(normalizePrefixPath).filter { !$0.isEmpty }))
        guard !uniquePrefixes.isEmpty else { return [:] }
        let records = listOwnProcessRecords()
        var grouped: [String: [WineRunningProcess]] = [:]
        grouped.reserveCapacity(uniquePrefixes.count)
        for prefix in uniquePrefixes {
            grouped[prefix] = filterProcesses(from: records, prefixPath: prefix, now: now)
        }
        return grouped
    }

    /// Safely terminates a single process inside `expectedPrefixPath` (SIGTERM -> optional SIGKILL)
    /// without killing sibling processes such as Steam in the same container.
    public static func terminateSingleProcess(
        pid: Int32,
        expectedPrefixPath: String,
        gracePeriodMs: UInt64 = 1200
    ) async -> ProcessTerminationResult {
        let targetPrefix = normalizePrefixPath(expectedPrefixPath)
        guard !targetPrefix.isEmpty else { return .prefixMismatch }

        guard let record = inspectProcess(pid: pid) else {
            return .alreadyExited
        }
        guard let envPrefix = record.environment["WINEPREFIX"],
              normalizePrefixPath(envPrefix) == targetPrefix,
              isWineOrWindowsProcess(record) else {
            return .prefixMismatch
        }

        if Darwin.kill(pid, SIGTERM) != 0 {
            let err = errno
            if err == ESRCH { return .alreadyExited }
            return .failed(errnoCode: err)
        }

        let deadline = Date().addingTimeInterval(Double(gracePeriodMs) / 1000.0)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Darwin.kill(pid, 0) != 0 && errno == ESRCH {
                return .terminatedGracefully
            }
        }

        // Re-verify prefix ownership before escalating to SIGKILL.
        guard let recheck = inspectProcess(pid: pid),
              let recheckPrefix = recheck.environment["WINEPREFIX"],
              normalizePrefixPath(recheckPrefix) == targetPrefix else {
            return .alreadyExited
        }

        if Darwin.kill(pid, SIGKILL) != 0 {
            let err = errno
            if err == ESRCH { return .terminatedGracefully }
            return .failed(errnoCode: err)
        }
        return .forceKilled
    }
}

public struct LibraryItemProcessMatchInput: Equatable, Sendable {
    public let id: UUID
    public let prefixPath: String
    public let exePath: String
    public let workingDir: String
    public let isSteamClient: Bool
    public let isSteamGame: Bool
    public let steamGameInstallDirName: String?

    public init(
        id: UUID,
        prefixPath: String,
        exePath: String,
        workingDir: String = "",
        isSteamClient: Bool = false,
        isSteamGame: Bool = false,
        steamGameInstallDirName: String? = nil
    ) {
        self.id = id
        self.prefixPath = prefixPath
        self.exePath = exePath
        self.workingDir = workingDir
        self.isSteamClient = isSteamClient
        self.isSteamGame = isSteamGame
        self.steamGameInstallDirName = steamGameInstallDirName
    }
}

/// Matches live Wine/Windows processes inside a prefix back to Home library items so that
/// Steam self-relaunch, launcher -> child game handoff, and external relaunches stay accurately
/// reflected without ever false-matching unrelated sibling apps in the same container.
public enum LibraryItemProcessMatcher {
    private static let genericDirectoryTokens: Set<String> = [
        "c:",
        "c:/program files",
        "c:/program files (x86)",
        "c:/windows",
        "c:/windows/system32",
        "c:/windows/syswow64",
        "c:/users",
        "c:/users/crossover",
        "c:/users/public",
        "c:/programdata",
        "c:/vulmetapps",
        // Legacy compatibility: recognize historical `C:\Port86Apps` shared root when matching processes.
        "c:/port86apps",
    ]

    private static let genericSubfolderNames: Set<String> = [
        "bin",
        "bin64",
        "win64",
        "win32",
        "x64",
        "x86",
        "binaries",
        "launcher",
        "client",
    ]

    private static let redistributableExactNames: Set<String> = [
        "dxsetup.exe",
        "dxwebsetup.exe",
        "msiexec.exe",
        "werfault.exe",
        "werfaultsecure.exe",
        "wermgr.exe",
        "steamerrorreporter.exe",
        "steamerrorreporter64.exe",
        "steamwebhelper.exe",
        "steamservice.exe",
        "gameoverlayui.exe",
        "gameoverlayui64.exe",
        "vdf_redist.exe",
    ]

    private static let redistributablePrefixes: [String] = [
        "vcredist",
        "vc_redist",
        "ndp4",
        "dotnetfx",
        "windowsdesktop-runtime",
        "oalinst",
        "physx",
    ]

    private static let crashAndHelperSubstrings: [String] = [
        "crashhandler",
        "crashreporter",
        "crashpad",
        "bugsplat",
        "steamerrorreporter",
        "steamwebhelper",
    ]

    /// Returns `true` when `proc` is a Steam host/helper, Wine system service,
    /// redistributable installer (`vc_redist*`, `vcredist*`, `dxsetup.exe`, `msiexec.exe`, etc.),
    /// or crash reporter that must never be bound as a Steam game process.
    public static func isRedistributableOrHelperProcess(_ proc: WineRunningProcess) -> Bool {
        if proc.isSteamProcess || proc.isWineService {
            return true
        }
        let lowerName = proc.windowsExecutableName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if redistributableExactNames.contains(lowerName) {
            return true
        }
        if redistributablePrefixes.contains(where: { lowerName.hasPrefix($0) }) {
            return true
        }
        if crashAndHelperSubstrings.contains(where: { lowerName.contains($0) }) {
            return true
        }
        let normalizedCmd = proc.fullCommandLine
            .replacingOccurrences(of: "\\", with: "/")
            .lowercased()
        if normalizedCmd.contains("/_commonredist/") {
            return true
        }
        return false
    }

    /// Strictly matches a Steam game's `installdir` folder name using full path-segment
    /// boundaries so short names like `game` never false-match `game2` or unrelated subdirectories.
    public static func matchesSteamInstallDirectory(
        commandLine: String,
        installDirName: String
    ) -> Bool {
        let token = installDirName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        guard !token.isEmpty else { return false }

        let cmd = commandLine
            .replacingOccurrences(of: "\\", with: "/")
            .lowercased()
        if cmd.contains("/steamapps/common/") {
            return cmd.contains("/steamapps/common/\(token)/")
        }
        return cmd.contains("/\(token)/")
    }

    /// Strictly matches a process against a known non-Steam game executable path inside `prefixPath`.
    public static func matchesKnownExecutable(
        _ proc: WineRunningProcess,
        knownExecutablePath: String,
        prefixPath: String
    ) -> Bool {
        let trimmed = knownExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !SteamCompat.isSteamExecutable(trimmed) else { return false }
        guard !isRedistributableOrHelperProcess(proc) else { return false }

        let normExe = normalizeWindowsPath(trimmed, prefixPath: prefixPath)
        guard !normExe.isEmpty else { return false }
        let normCmd = normalizeWindowsPath(proc.fullCommandLine, prefixPath: prefixPath)
        if normCmd == normExe
            || normCmd.contains(normExe + " ")
            || normCmd.contains(normExe + "\"")
            || normCmd.contains(normExe + "'")
            || normCmd.hasSuffix(normExe) {
            return true
        }
        let targetExeName = normExe.split(separator: "/").last.map(String.init) ?? ""
        guard !targetExeName.isEmpty,
              proc.windowsExecutableName.lowercased() == targetExeName else {
            return false
        }
        let dirTokens = appDirectoryTokens(exePath: trimmed, workingDir: "", prefixPath: prefixPath)
        guard !dirTokens.isEmpty else { return true }
        return dirTokens.contains { normCmd.contains($0 + "/") }
    }

    private static func normalizeWindowsPath(_ raw: String, prefixPath: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !path.isEmpty else { return "" }

        let normPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        if !normPrefix.isEmpty {
            let driveC = (normPrefix + "/drive_c").lowercased()
            if path.lowercased().hasPrefix(driveC + "/") {
                let suffix = path.dropFirst(driveC.count)
                path = "c:" + suffix
            } else if path.lowercased() == driveC {
                path = "c:"
            }
        }
        while path.count > 2 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path.lowercased()
    }

    private static func parentDirectory(of normalizedPath: String) -> String {
        guard let idx = normalizedPath.lastIndex(of: "/") else { return "" }
        return String(normalizedPath[..<idx])
    }

    /// Extracts safe, specific app-directory prefixes (never generic system/container roots)
    /// so launcher -> child `.exe` processes in the same app folder stay bound to the item.
    public static func appDirectoryTokens(
        exePath: String,
        workingDir: String,
        prefixPath: String
    ) -> [String] {
        var candidates: [String] = []
        let normExe = normalizeWindowsPath(exePath, prefixPath: prefixPath)
        if !normExe.isEmpty {
            let dir = parentDirectory(of: normExe)
            if !dir.isEmpty {
                candidates.append(dir)
                let lastComponent = dir.split(separator: "/").last.map(String.init) ?? ""
                if genericSubfolderNames.contains(lastComponent) {
                    let parent = parentDirectory(of: dir)
                    if !parent.isEmpty {
                        candidates.append(parent)
                    }
                }
            }
        }
        let normWork = normalizeWindowsPath(workingDir, prefixPath: prefixPath)
        if !normWork.isEmpty {
            candidates.append(normWork)
        }

        var out: [String] = []
        var seen = Set<String>()
        for dir in candidates {
            guard !dir.isEmpty,
                  !genericDirectoryTokens.contains(dir),
                  dir.contains("/"),
                  seen.insert(dir).inserted else {
                continue
            }
            out.append(dir)
        }
        return out
    }

    /// Matches live processes in `prefixProcesses` belonging to `item`.
    public static func matchProcesses(
        for item: LibraryItemProcessMatchInput,
        in prefixProcesses: [WineRunningProcess]
    ) -> [WineRunningProcess] {
        let normPrefix = ContainerProcessMonitor.normalizePrefixPath(item.prefixPath)
        guard !normPrefix.isEmpty else { return [] }

        let samePrefix = prefixProcesses.filter {
            !$0.isWineService && ContainerProcessMonitor.normalizePrefixPath($0.winePrefix) == normPrefix
        }
        guard !samePrefix.isEmpty else { return [] }

        let isSteamClient = item.isSteamClient
            || (!item.isSteamGame && SteamCompat.isSteamExecutable(item.exePath))
        if isSteamClient {
            let steamProcs = samePrefix.filter(\.isSteamProcess).sorted { lhs, rhs in
                func rank(_ proc: WineRunningProcess) -> Int {
                    let lower = proc.windowsExecutableName.lowercased()
                    if lower == "steam.exe" { return 0 }
                    if lower == "steamwebhelper.exe" {
                        return ContainerProcessMonitor.isMainSteamWebHelperProcess(proc) ? 1 : 2
                    }
                    if lower == "steamservice.exe" { return 4 }
                    return 3
                }
                let r1 = rank(lhs)
                let r2 = rank(rhs)
                if r1 != r2 { return r1 < r2 }
                return lhs.pid < rhs.pid
            }
            let hasPrimarySteam = steamProcs.contains { proc in
                let lower = proc.windowsExecutableName.lowercased()
                return lower == "steam.exe" || lower == "steamwebhelper.exe"
            }
            return hasPrimarySteam ? steamProcs : []
        }

        if item.isSteamGame {
            guard let rawDir = item.steamGameInstallDirName?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawDir.isEmpty else {
                return []
            }
            return samePrefix.filter { proc in
                guard !isRedistributableOrHelperProcess(proc) else { return false }
                return matchesSteamInstallDirectory(
                    commandLine: proc.fullCommandLine,
                    installDirName: rawDir
                )
            }
        }

        let normExe = normalizeWindowsPath(item.exePath, prefixPath: normPrefix)
        let targetExeName = normExe.split(separator: "/").last.map(String.init) ?? ""
        let dirTokens = appDirectoryTokens(
            exePath: item.exePath,
            workingDir: item.workingDir,
            prefixPath: normPrefix
        )

        return samePrefix.filter { proc in
            guard !proc.isSteamProcess else { return false }
            if !targetExeName.isEmpty,
               proc.windowsExecutableName.lowercased() == targetExeName {
                return true
            }
            if !dirTokens.isEmpty {
                let normCmd = normalizeWindowsPath(proc.fullCommandLine, prefixPath: normPrefix)
                for dir in dirTokens {
                    if normCmd.contains(dir + "/") {
                        return true
                    }
                }
            }
            return false
        }
    }
}

// MARK: - Pure-Swift Steam Game Session State Machine

/// Deterministic, unit-testable state machine governing `SteamGameSessionTracker` poll decisions:
/// - Applies a consecutive-absence grace window when `!steamAlive` so Steam client self-updates
///   or restarts do not prematurely end game tracking.
/// - Strictly binds only processes matching the game's install directory (with path-segment
///   boundaries) or known executable path, excluding redistributable/helper/crash-reporter
///   processes and never blindly binding unrelated apps in a shared container.
public struct SteamGameSessionStateMachine: Sendable {
    public enum PollOutcome: Equatable, Sendable {
        case continueTracking(newlyDetected: [WineRunningProcess], activePIDs: Set<Int32>)
        case finishedGameExited
        case finishedSteamExited
        case finishedStartupTimeout
    }

    public let prefixPath: String
    public let installDirName: String?
    public let knownExecutablePath: String?
    public let baselineNonSteamPIDs: Set<Int32>
    public let steamAbsenceGracePolls: Int
    public let emptyAfterLaunchGracePolls: Int
    public let startupDeadline: Date

    public private(set) var sawGameProcess: Bool = false
    public private(set) var reportedPIDs: Set<Int32> = []
    public private(set) var activeGamePIDs: Set<Int32> = []
    public private(set) var consecutiveEmptyAfterLaunch: Int = 0
    public private(set) var consecutiveSteamAbsentPolls: Int = 0

    public init(
        prefixPath: String,
        installDirName: String?,
        knownExecutablePath: String? = nil,
        baselineNonSteamPIDs: Set<Int32> = [],
        steamAbsenceGracePolls: Int = 5,
        emptyAfterLaunchGracePolls: Int = 2,
        startupTimeoutSeconds: TimeInterval = 60.0,
        startedAt: Date = Date()
    ) {
        self.prefixPath = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        let trimmedDir = installDirName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.installDirName = (trimmedDir?.isEmpty == false) ? trimmedDir : nil
        let trimmedExe = knownExecutablePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.knownExecutablePath = (trimmedExe?.isEmpty == false) ? trimmedExe : nil
        self.baselineNonSteamPIDs = baselineNonSteamPIDs
        self.steamAbsenceGracePolls = max(1, steamAbsenceGracePolls)
        self.emptyAfterLaunchGracePolls = max(1, emptyAfterLaunchGracePolls)
        self.startupDeadline = startedAt.addingTimeInterval(max(1.0, startupTimeoutSeconds))
    }

    /// Strictly selects only live processes belonging to this Steam game.
    public func matchingGameProcesses(in snapshot: [WineRunningProcess]) -> [WineRunningProcess] {
        snapshot.filter { proc in
            guard !LibraryItemProcessMatcher.isRedistributableOrHelperProcess(proc) else {
                return false
            }
            if let installDirName,
               LibraryItemProcessMatcher.matchesSteamInstallDirectory(
                   commandLine: proc.fullCommandLine,
                   installDirName: installDirName
               ) {
                return true
            }
            if let knownExecutablePath,
               LibraryItemProcessMatcher.matchesKnownExecutable(
                   proc,
                   knownExecutablePath: knownExecutablePath,
                   prefixPath: prefixPath
               ) {
                return true
            }
            return false
        }
    }

    public mutating func processPoll(
        snapshot: [WineRunningProcess],
        now: Date = Date()
    ) -> PollOutcome {
        let steamAlive = snapshot.contains(where: { $0.isSteamProcess })
        let candidateGames = matchingGameProcesses(in: snapshot)

        if !candidateGames.isEmpty {
            sawGameProcess = true
            consecutiveEmptyAfterLaunch = 0
            consecutiveSteamAbsentPolls = 0
            activeGamePIDs = Set(candidateGames.map(\.pid))
            let newlyDetected = candidateGames.filter { !reportedPIDs.contains($0.pid) }
            for proc in newlyDetected {
                reportedPIDs.insert(proc.pid)
            }
            return .continueTracking(newlyDetected: newlyDetected, activePIDs: activeGamePIDs)
        }

        if sawGameProcess {
            consecutiveEmptyAfterLaunch += 1
            activeGamePIDs = []
            if consecutiveEmptyAfterLaunch >= emptyAfterLaunchGracePolls {
                return .finishedGameExited
            }
            return .continueTracking(newlyDetected: [], activePIDs: [])
        }

        if steamAlive {
            consecutiveSteamAbsentPolls = 0
        } else {
            consecutiveSteamAbsentPolls += 1
            if consecutiveSteamAbsentPolls >= steamAbsenceGracePolls {
                return .finishedSteamExited
            }
        }

        if now >= startupDeadline {
            return .finishedStartupTimeout
        }
        return .continueTracking(newlyDetected: [], activePIDs: [])
    }
}

// MARK: - Mtime-Cached Steam Install Directory Lookup

/// Thread-safe mtime/stat-validated cache for resolving a Steam game's `installdir` folder name
/// (`<library>/steamapps/common/<installdir>`) from `libraryfolders.vdf` and `appmanifest_<appID>.acf`.
///
/// Designed for periodic background process-matching loops so unchanged VDF/ACF manifests are not
/// repeatedly opened and parsed on every poll tick.
public final class SteamInstallDirectoryCache: @unchecked Sendable {
    public struct FileStatFingerprint: Equatable, Sendable {
        public let exists: Bool
        public let mtimeSeconds: Int
        public let mtimeNanoseconds: Int
        public let size: Int64
        public let inode: UInt64

        public static func capture(atPath path: String) -> FileStatFingerprint {
            var st = stat()
            guard stat(path, &st) == 0 else {
                return FileStatFingerprint(
                    exists: false,
                    mtimeSeconds: 0,
                    mtimeNanoseconds: 0,
                    size: 0,
                    inode: 0
                )
            }
            return FileStatFingerprint(
                exists: true,
                mtimeSeconds: Int(st.st_mtimespec.tv_sec),
                mtimeNanoseconds: Int(st.st_mtimespec.tv_nsec),
                size: Int64(st.st_size),
                inode: UInt64(st.st_ino)
            )
        }
    }

    private struct CacheKey: Hashable {
        let normalizedPrefixPath: String
        let appID: String
        let itemExePath: String
        let itemWorkingDir: String
    }

    private struct CacheEntry {
        let installDirName: String?
        let trackedFiles: [(path: String, fingerprint: FileStatFingerprint)]
    }

    private let lock = NSLock()
    private var entries: [CacheKey: CacheEntry] = [:]
    private var _diskResolutionCount: Int = 0
    private let maxEntries: Int

    public init(maxEntries: Int = 512) {
        self.maxEntries = max(1, maxEntries)
    }

    /// Number of full disk VDF/ACF resolutions performed (incremented on cache miss or mtime invalidation).
    public var diskResolutionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _diskResolutionCount
    }

    public func invalidateAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    /// Resolves the Steam game's `installdir` leaf directory name, returning a cached result whenever
    /// all tracked manifest/library stat fingerprints are unchanged.
    public func resolveInstallDirName(
        appID: String,
        prefixPath: String,
        itemExePath: String? = nil,
        itemWorkingDir: String? = nil,
        fileManager: FileManager = .default
    ) -> String? {
        let cleanID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SteamArtworkResolver.isValidAppID(cleanID) else { return nil }

        let normalizedPrefix = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        guard !normalizedPrefix.isEmpty else { return nil }

        let trimmedExe = itemExePath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedWork = itemWorkingDir?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = CacheKey(
            normalizedPrefixPath: normalizedPrefix,
            appID: cleanID,
            itemExePath: trimmedExe,
            itemWorkingDir: trimmedWork
        )

        let cachedEntry: CacheEntry? = {
            lock.lock()
            defer { lock.unlock() }
            return entries[key]
        }()

        if let cached = cachedEntry, Self.fingerprintsMatch(cached.trackedFiles) {
            return cached.installDirName
        }

        let resolved = Self.resolveFromDisk(
            appID: cleanID,
            normalizedPrefix: normalizedPrefix,
            itemExePath: trimmedExe.isEmpty ? nil : trimmedExe,
            itemWorkingDir: trimmedWork.isEmpty ? nil : trimmedWork,
            fileManager: fileManager
        )

        lock.lock()
        _diskResolutionCount += 1
        if entries.count >= maxEntries && entries[key] == nil {
            entries.removeAll(keepingCapacity: true)
        }
        entries[key] = resolved
        lock.unlock()

        return resolved.installDirName
    }

    private static func fingerprintsMatch(_ trackedFiles: [(path: String, fingerprint: FileStatFingerprint)]) -> Bool {
        guard !trackedFiles.isEmpty else { return false }
        for item in trackedFiles {
            if FileStatFingerprint.capture(atPath: item.path) != item.fingerprint {
                return false
            }
        }
        return true
    }

    private static func resolveFromDisk(
        appID: String,
        normalizedPrefix: String,
        itemExePath: String?,
        itemWorkingDir: String?,
        fileManager: FileManager
    ) -> CacheEntry {
        var trackedPaths: [String] = []
        var seenPaths = Set<String>()
        func track(_ path: String) {
            guard !path.isEmpty, seenPaths.insert(path).inserted else { return }
            trackedPaths.append(path)
        }

        let steamRoot = SteamLibraryScanner.resolveSteamRoot(
            prefixPath: normalizedPrefix,
            itemExePath: itemExePath,
            itemWorkingDir: itemWorkingDir,
            fileManager: fileManager
        )

        guard let steamRoot else {
            track(normalizedPrefix + "/drive_c")
            track(normalizedPrefix + "/drive_c/Program Files (x86)")
            track(normalizedPrefix + "/drive_c/Program Files")
            track(normalizedPrefix + "/drive_c/Program Files (x86)/Steam")
            track(normalizedPrefix + "/drive_c/Program Files/Steam")
            track(normalizedPrefix + "/drive_c/Steam")
            if let rawWork = itemWorkingDir,
               let resolvedWork = SteamLibraryScanner.resolveWindowsPath(rawWork, inPrefix: normalizedPrefix, fileManager: fileManager) {
                track(resolvedWork.path)
            }
            if let rawExe = itemExePath,
               let resolvedExe = SteamLibraryScanner.resolveWindowsPath(rawExe, inPrefix: normalizedPrefix, fileManager: fileManager) {
                track(resolvedExe.deletingLastPathComponent().path)
            }
            let tracked = trackedPaths.map { ($0, FileStatFingerprint.capture(atPath: $0)) }
            return CacheEntry(installDirName: nil, trackedFiles: tracked)
        }

        track(steamRoot.path)
        track(normalizedPrefix + "/dosdevices")
        if let primarySteamApps = SteamLibraryScanner.steamAppsDirectory(in: steamRoot, fileManager: fileManager) {
            track(primarySteamApps.appendingPathComponent("libraryfolders.vdf").path)
        } else {
            track(steamRoot.appendingPathComponent("steamapps").path)
            track(steamRoot.appendingPathComponent("steamapps/libraryfolders.vdf").path)
        }
        track(steamRoot.appendingPathComponent("config/libraryfolders.vdf").path)

        let libraries = SteamLibraryScanner.discoverLibraryRoots(
            prefixPath: normalizedPrefix,
            steamRoot: steamRoot,
            fileManager: fileManager
        )

        var resolvedInstallDirName: String? = nil
        for lib in libraries {
            guard let steamApps = SteamLibraryScanner.steamAppsDirectory(in: lib, fileManager: fileManager) else {
                track(lib.appendingPathComponent("steamapps").path)
                continue
            }
            let manifest = steamApps.appendingPathComponent("appmanifest_\(appID).acf")
            track(manifest.path)
            guard let text = try? String(contentsOf: manifest, encoding: .utf8),
                  let installDir = SteamLibraryScanner.extractVDFValue(key: "installdir", from: text),
                  !installDir.isEmpty else {
                continue
            }
            let dir = steamApps
                .appendingPathComponent("common", isDirectory: true)
                .appendingPathComponent(installDir, isDirectory: true)
            track(dir.path)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
                resolvedInstallDirName = dir.standardizedFileURL.lastPathComponent
                break
            }
        }

        let tracked = trackedPaths.map { ($0, FileStatFingerprint.capture(atPath: $0)) }
        return CacheEntry(installDirName: resolvedInstallDirName, trackedFiles: tracked)
    }
}

// MARK: - Pure-Swift Adaptive Idle Polling Backoff

/// Adaptive polling cadence state machine for `LiveProcessSyncService`.
/// Keeps polling responsive (`activeIntervalSeconds`, default 2s) whenever any game, handoff,
/// installer, Steam task, or Wine prefix process is active, and backs off across consecutive
/// idle polls (`[5s, 10s, 15s]` by default) to eliminate idle main-thread and sysctl wakeups.
public struct LiveProcessPollingBackoff: Equatable, Sendable {
    public let activeIntervalSeconds: TimeInterval
    public let idleScheduleSeconds: [TimeInterval]
    public private(set) var consecutiveIdlePolls: Int = 0

    public init(
        activeIntervalSeconds: TimeInterval = 2.0,
        idleScheduleSeconds: [TimeInterval] = [5.0, 10.0, 15.0]
    ) {
        let clampedActive = max(0.5, activeIntervalSeconds)
        self.activeIntervalSeconds = clampedActive
        let sanitized = idleScheduleSeconds.map { max(clampedActive, $0) }
        self.idleScheduleSeconds = sanitized.isEmpty ? [max(clampedActive, 15.0)] : sanitized
    }

    /// Current sleep interval before the next scheduled poll.
    public var currentIntervalSeconds: TimeInterval {
        guard consecutiveIdlePolls > 0 else { return activeIntervalSeconds }
        let idx = min(consecutiveIdlePolls - 1, idleScheduleSeconds.count - 1)
        return idleScheduleSeconds[idx]
    }

    public var currentIntervalNanoseconds: UInt64 {
        UInt64((currentIntervalSeconds * 1_000_000_000.0).rounded())
    }

    /// Updates backoff state after a reconciliation pass and returns the next sleep interval in seconds.
    @discardableResult
    public mutating func recordPoll(hasActivity: Bool) -> TimeInterval {
        if hasActivity {
            consecutiveIdlePolls = 0
        } else {
            consecutiveIdlePolls = min(consecutiveIdlePolls + 1, idleScheduleSeconds.count)
        }
        return currentIntervalSeconds
    }

    /// Immediately resets backoff to the active cadence (e.g. on launch, handoff, or manual reconcile).
    public mutating func resetToActive() {
        consecutiveIdlePolls = 0
    }
}
