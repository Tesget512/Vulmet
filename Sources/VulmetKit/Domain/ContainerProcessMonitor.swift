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
            let token = rawDir.replacingOccurrences(of: "\\", with: "/").lowercased()
            return samePrefix.filter { proc in
                guard !proc.isSteamProcess else { return false }
                let cmd = proc.fullCommandLine.replacingOccurrences(of: "\\", with: "/").lowercased()
                return cmd.contains("/\(token)/") || cmd.contains("/\(token)")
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
