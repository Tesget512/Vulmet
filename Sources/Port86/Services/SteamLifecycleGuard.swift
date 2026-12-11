import AppKit
import Foundation
import Port86Kit

/// Guards running Wine Steam instances against the macOS Menu Bar / Dock Quit resurrection loop.
///
/// Under Wine's `winemac.drv`, `steamwebhelper.exe` owns the visible Steam window and runs as a
/// `.regular` macOS application (Dock icon + top menu bar), while `Steam.exe` runs as `.prohibited`.
/// When the user triggers macOS Menu Bar -> Quit (`Cmd+Q`) or Dock -> Quit, macOS terminates
/// `steamwebhelper.exe` while `Steam.exe` stays alive and immediately respawns `steamwebhelper.exe`
/// (`-startcount=1, 2, ...`). Observing termination of a tracked main `steamwebhelper.exe` (as well
/// as `winemac.so`'s `WineExternalQuitRequestNotification`) lets Vulmet send `steam.exe -shutdown`
/// to cleanly shut down the entire Steam tree without killing unrelated sibling apps in the container.
@MainActor
final class SteamLifecycleGuard {
    static let shared = SteamLifecycleGuard()

    private struct TrackedSteamPrefix {
        let prefixPath: String
        var wineRoot: String
        var frameworksDir: String?
        var steamPID: Int32?
        var mainWebHelperPID: Int32?
        var shuttingDownUntil: Date?
        var supportsExternalQuitNotification: Bool?
    }

    private var trackedByPrefix: [String: TrackedSteamPrefix] = [:]
    private var shutdownHandler: ((String, String) async -> Void)?
    private var workspaceObserver: NSObjectProtocol?
    private var distributedObserver: NSObjectProtocol?
    private var pendingQuitTasks: [String: Task<Void, Never>] = [:]
    private var externalQuitSupportByWineRoot: [String: Bool] = [:]

    /// Inspects the Wine engine's `winemac.so` once per `wineRoot` to determine whether it
    /// emits `WineExternalQuitRequestNotification` on genuine macOS Menu Bar / Dock Quit events.
    /// When supported, `NSWorkspace.didTerminateApplicationNotification` alone must NOT shut down
    /// `Steam.exe`, because an unhandled `steamwebhelper.exe` crash (e.g. CEF StackSamplingProfiler
    /// page fault) triggers termination + `-startcount=1` recovery without any user Quit action.
    private func engineSupportsExternalQuitNotification(wineRoot: String) -> Bool {
        let trimmed = wineRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let cached = externalQuitSupportByWineRoot[trimmed] {
            return cached
        }
        let rootURL = URL(fileURLWithPath: trimmed, isDirectory: true)
        let candidates = [
            rootURL.appendingPathComponent("lib/wine/x86_64-unix/winemac.so"),
            rootURL.appendingPathComponent("lib64/wine/x86_64-unix/winemac.so"),
        ]
        let needle = Data("WineExternalQuitRequestNotification".utf8)
        var supported = false
        for url in candidates {
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               data.range(of: needle) != nil {
                supported = true
                break
            }
        }
        externalQuitSupportByWineRoot[trimmed] = supported
        return supported
    }

    private init() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.handleTerminatedApplication(pid: pid)
            }
        }

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("WineExternalQuitRequestNotification"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let info = note.userInfo ?? [:]
            let aumid = (info["AUMID"] as? String ?? "").lowercased()
            let exeName = (info["ExeName"] as? String ?? "").lowercased()
            let rawPrefix = (info["WinePrefix"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isSteamQuit = aumid == "valve.steam.client"
                || exeName == "steamwebhelper.exe"
                || exeName == "steam.exe"
            guard isSteamQuit, !rawPrefix.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.triggerGracefulShutdownForExternalQuit(prefixPath: rawPrefix)
            }
        }
    }

    func configureShutdownHandler(_ handler: @escaping (String, String) async -> Void) {
        shutdownHandler = handler
    }

    func registerSteamPrefix(prefixPath: String, wineRoot: String, frameworksDir: String?) {
        let norm = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        guard !norm.isEmpty else { return }
        let supportsQuitNote = wineRoot.isEmpty ? nil : engineSupportsExternalQuitNotification(wineRoot: wineRoot)
        if var existing = trackedByPrefix[norm] {
            if !wineRoot.isEmpty {
                existing.wineRoot = wineRoot
                existing.supportsExternalQuitNotification = supportsQuitNote
            }
            if let frameworksDir, !frameworksDir.isEmpty { existing.frameworksDir = frameworksDir }
            trackedByPrefix[norm] = existing
        } else {
            trackedByPrefix[norm] = TrackedSteamPrefix(
                prefixPath: norm,
                wineRoot: wineRoot,
                frameworksDir: frameworksDir,
                steamPID: nil,
                mainWebHelperPID: nil,
                shuttingDownUntil: nil,
                supportsExternalQuitNotification: supportsQuitNote
            )
        }
    }

    func markShuttingDown(prefixPath: String, duration: TimeInterval = 12.0) {
        let norm = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        guard !norm.isEmpty else { return }
        pendingQuitTasks.removeValue(forKey: norm)?.cancel()
        let until = Date().addingTimeInterval(duration)
        if var existing = trackedByPrefix[norm] {
            existing.shuttingDownUntil = until
            trackedByPrefix[norm] = existing
        } else {
            trackedByPrefix[norm] = TrackedSteamPrefix(
                prefixPath: norm,
                wineRoot: "",
                frameworksDir: nil,
                steamPID: nil,
                mainWebHelperPID: nil,
                shuttingDownUntil: until,
                supportsExternalQuitNotification: nil
            )
        }
    }

    func updateObservedProcesses(
        prefixPath: String,
        processes: [WineRunningProcess],
        wineRoot: String?,
        frameworksDir: String?
    ) {
        let norm = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        guard !norm.isEmpty else { return }
        let steamProc = processes.first(where: { $0.windowsExecutableName.lowercased() == "steam.exe" })
        let mainWebHelper = processes.first(where: { ContainerProcessMonitor.isMainSteamWebHelperProcess($0) })

        if steamProc == nil && mainWebHelper == nil {
            if var existing = trackedByPrefix[norm] {
                existing.steamPID = nil
                existing.mainWebHelperPID = nil
                trackedByPrefix[norm] = existing
            }
            return
        }

        var entry = trackedByPrefix[norm] ?? TrackedSteamPrefix(
            prefixPath: norm,
            wineRoot: wineRoot ?? "",
            frameworksDir: frameworksDir,
            steamPID: nil,
            mainWebHelperPID: nil,
            shuttingDownUntil: nil,
            supportsExternalQuitNotification: nil
        )
        if let wineRoot, !wineRoot.isEmpty {
            entry.wineRoot = wineRoot
            entry.supportsExternalQuitNotification = engineSupportsExternalQuitNotification(wineRoot: wineRoot)
        }
        if let frameworksDir, !frameworksDir.isEmpty {
            entry.frameworksDir = frameworksDir
        }
        entry.steamPID = steamProc?.pid
        entry.mainWebHelperPID = mainWebHelper?.pid
        trackedByPrefix[norm] = entry
    }

    private func isInShutdownCooldown(_ entry: TrackedSteamPrefix) -> Bool {
        if let until = entry.shuttingDownUntil, Date() < until {
            return true
        }
        return false
    }

    private func triggerGracefulShutdownForExternalQuit(prefixPath: String) {
        let norm = ContainerProcessMonitor.normalizePrefixPath(prefixPath)
        guard let entry = trackedByPrefix[norm], !isInShutdownCooldown(entry) else { return }
        markShuttingDown(prefixPath: norm)
        let wineRoot = entry.wineRoot
        Task { [weak self] in
            await self?.shutdownHandler?(norm, wineRoot)
        }
    }

    private func handleTerminatedApplication(pid: Int32) {
        guard pid > 0 else { return }
        guard let matched = trackedByPrefix.values.first(where: { $0.mainWebHelperPID == pid }) else {
            return
        }
        guard !isInShutdownCooldown(matched), let expectedSteamPID = matched.steamPID else {
            return
        }
        let supportsNativeQuitNote = matched.supportsExternalQuitNotification
            ?? engineSupportsExternalQuitNotification(wineRoot: matched.wineRoot)
        if supportsNativeQuitNote {
            // Authentic macOS Menu Bar / Dock Quit is delivered via `WineExternalQuitRequestNotification`.
            // Do not misclassify a `steamwebhelper.exe` crash + Steam recovery respawn as a user Quit.
            return
        }

        let prefixPath = matched.prefixPath
        let wineRoot = matched.wineRoot
        pendingQuitTasks[prefixPath]?.cancel()
        pendingQuitTasks[prefixPath] = Task { @MainActor [weak self] in
            var sawResurrection = false
            var steamStillAliveAtEnd = false
            for step in 0..<9 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Task.isCancelled { return }
                let live = await Task.detached(priority: .utility) {
                    ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath)
                }.value
                // If winedbg is active in this prefix, the helper crashed rather than receiving a user Quit.
                if live.contains(where: { $0.windowsExecutableName.lowercased() == "winedbg.exe" }) {
                    self?.pendingQuitTasks.removeValue(forKey: prefixPath)
                    return
                }
                if Task.isCancelled { return }
                let steamAliveSamePID = live.contains(where: {
                    $0.windowsExecutableName.lowercased() == "steam.exe" && $0.pid == expectedSteamPID
                })
                if !steamAliveSamePID {
                    self?.pendingQuitTasks.removeValue(forKey: prefixPath)
                    return
                }
                steamStillAliveAtEnd = true
                if let respawned = live.first(where: {
                    ContainerProcessMonitor.isMainSteamWebHelperProcess($0) && $0.pid != pid
                }) {
                    let startCount = ContainerProcessMonitor.steamWebHelperStartCount(respawned) ?? 1
                    if startCount >= 1 || step >= 1 {
                        sawResurrection = true
                        break
                    }
                }
            }

            guard let self, !Task.isCancelled else { return }
            self.pendingQuitTasks.removeValue(forKey: prefixPath)
            guard sawResurrection || steamStillAliveAtEnd else { return }
            guard let current = self.trackedByPrefix[prefixPath], !self.isInShutdownCooldown(current) else {
                return
            }
            self.markShuttingDown(prefixPath: prefixPath)
            await self.shutdownHandler?(prefixPath, wineRoot)
        }
    }
}
