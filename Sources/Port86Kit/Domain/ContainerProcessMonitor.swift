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

public enum ContainerProcessMonitor {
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
    ]

    private static let steamProcessNames: Set<String> = [
        "steam.exe",
        "steamwebhelper.exe",
        "steamservice.exe",
        "steamerrorreporter.exe",
        "gameoverlayui.exe",
        "steammonitor.exe",
    ]

    private static let ignoredHostProcessNames: Set<String> = [
        "port86",
        "vulmet",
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
            raw.load(as: Int32.self)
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
            let isSteam = steamProcessNames.contains(lowerName)
            let elapsed = record.startTime.map { max(0, now.timeIntervalSince($0)) } ?? 0
            let fullCmd = record.arguments.isEmpty
                ? record.executablePath
                : record.arguments.joined(separator: " ")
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

    public static func listOwnProcessRecords() -> [RawProcessRecord] {
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }
        let capacity = Int(estimatedCount) + 64
        var pids = [Int32](repeating: 0, count: capacity)
        let bytesWritten = pids.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, Int32(raw.count))
        }
        guard bytesWritten > 0 else { return [] }
        let count = Int(bytesWritten) / MemoryLayout<Int32>.size
        let selfPID = getpid()

        var records: [RawProcessRecord] = []
        records.reserveCapacity(min(count, 128))
        for i in 0..<min(count, pids.count) {
            let pid = pids[i]
            guard pid > 1, pid != selfPID else { continue }
            if let record = inspectProcess(pid: pid) {
                records.append(record)
            }
        }
        return records
    }

    public static func runningProcesses(forPrefix prefixPath: String, now: Date = Date()) -> [WineRunningProcess] {
        let records = listOwnProcessRecords()
        return filterProcesses(from: records, prefixPath: prefixPath, now: now)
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
