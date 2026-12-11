import Foundation
import Port86Kit

/// Lightweight independent tracker for Steam game sessions handed off via `steam.exe -applaunch <appid>`
/// IPC (or cold-start Steam self-relaunch). Keeps zero `@Published` state on `BackendService`.
@MainActor
final class SteamGameSessionTracker {
    static let shared = SteamGameSessionTracker()

    private struct TrackedSession {
        let prefixPath: String
        var trackedPIDs: Set<Int32>
        let task: Task<Void, Never>
    }

    private var sessions: [UUID: TrackedSession] = [:]

    private init() {}

    func isTracking(itemID: UUID) -> Bool {
        sessions[itemID] != nil
    }

    /// Begins polling `prefixPath` after `steam.exe -applaunch <appID>` exits with code 0.
    /// Detects newly spawned game processes, attaches Performance HUD to the real game PID,
    /// and invokes `onFinished` once all detected game processes exit (or the startup window elapses).
    func startTracking(
        itemID: UUID,
        appID: String,
        prefixPath: String,
        installDirName: String?,
        baselineNonSteamPIDs: Set<Int32>,
        startupTimeoutSeconds: TimeInterval = 60.0,
        onLog: @escaping @MainActor (String) -> Void,
        onDetectedGameProcess: @escaping @MainActor (Int32, String) -> Void,
        onFinished: @escaping @MainActor (Int32) -> Void
    ) {
        sessions[itemID]?.task.cancel()
        sessions.removeValue(forKey: itemID)

        let normalizedInstallToken = installDirName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        let task = Task { [weak self] in
            let startupDeadline = Date().addingTimeInterval(max(30.0, startupTimeoutSeconds))
            var sawGameProcess = false
            var reportedPIDs: Set<Int32> = []
            var activeGamePIDs: Set<Int32> = []
            var consecutiveEmptyAfterLaunch = 0

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { return }

                let snapshot = await Task.detached(priority: .utility) {
                    ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath)
                }.value
                if Task.isCancelled { return }

                let steamAlive = snapshot.contains(where: { $0.isSteamProcess })
                let allNonSteamCandidates = snapshot.filter { proc in
                    guard !proc.isSteamProcess && !proc.isWineService else { return false }
                    if !baselineNonSteamPIDs.contains(proc.pid) {
                        return true
                    }
                    if let token = normalizedInstallToken, !token.isEmpty,
                       proc.fullCommandLine.lowercased().contains(token) {
                        return true
                    }
                    return false
                }
                let installDirMatches: [WineRunningProcess]
                if let token = normalizedInstallToken, !token.isEmpty {
                    installDirMatches = allNonSteamCandidates.filter {
                        $0.fullCommandLine.replacingOccurrences(of: "\\", with: "/").lowercased().contains(token)
                    }
                } else {
                    installDirMatches = []
                }
                let candidateGames = !installDirMatches.isEmpty ? installDirMatches : allNonSteamCandidates

                if !candidateGames.isEmpty {
                    sawGameProcess = true
                    consecutiveEmptyAfterLaunch = 0
                    activeGamePIDs = Set(candidateGames.map(\.pid))
                    self?.updateTrackedPIDs(activeGamePIDs, for: itemID)

                    for proc in candidateGames where !reportedPIDs.contains(proc.pid) {
                        reportedPIDs.insert(proc.pid)
                        onLog("[Vulmet Steam] Detected game process for AppID \(appID): \(proc.windowsExecutableName) (PID \(proc.pid))\n")
                        onDetectedGameProcess(proc.pid, proc.windowsExecutableName)
                    }
                } else if sawGameProcess {
                    consecutiveEmptyAfterLaunch += 1
                    // Wait two consecutive polls (~3s) to cover launcher -> game sub-process handoff.
                    if consecutiveEmptyAfterLaunch >= 2 {
                        onLog("[Vulmet Steam] Game process for AppID \(appID) exited.\n")
                        self?.sessions.removeValue(forKey: itemID)
                        onFinished(0)
                        return
                    }
                } else if !steamAlive {
                    onLog("[Vulmet Steam] Steam exited before a game process appeared for AppID \(appID).\n")
                    self?.sessions.removeValue(forKey: itemID)
                    onFinished(0)
                    return
                } else if Date() >= startupDeadline {
                    onLog("[Vulmet Steam] Launch handoff for AppID \(appID) completed (no active game process detected within \(Int(startupTimeoutSeconds))s).\n")
                    self?.sessions.removeValue(forKey: itemID)
                    onFinished(0)
                    return
                }
            }
        }

        sessions[itemID] = TrackedSession(
            prefixPath: prefixPath,
            trackedPIDs: [],
            task: task
        )
    }

    private func updateTrackedPIDs(_ pids: Set<Int32>, for itemID: UUID) {
        sessions[itemID]?.trackedPIDs = pids
    }

    /// Stops tracking for `itemID` and optionally terminates any tracked game processes in that prefix.
    /// Double-checks live prefix processes to guarantee Steam host/helper processes are never terminated.
    func stopTracking(itemID: UUID, terminateProcesses: Bool) async {
        guard let tracked = sessions.removeValue(forKey: itemID) else { return }
        tracked.task.cancel()
        guard terminateProcesses, !tracked.trackedPIDs.isEmpty else { return }
        let prefix = tracked.prefixPath
        let live = await Task.detached(priority: .utility) {
            ContainerProcessMonitor.runningProcesses(forPrefix: prefix)
        }.value
        let steamOrServicePIDs = Set(live.filter { $0.isSteamProcess || $0.isWineService }.map(\.pid))
        for pid in tracked.trackedPIDs {
            guard !steamOrServicePIDs.contains(pid) else { continue }
            _ = await ContainerProcessMonitor.terminateSingleProcess(
                pid: pid,
                expectedPrefixPath: prefix
            )
        }
    }

    func stopAll(terminateProcesses: Bool) async {
        let ids = Array(sessions.keys)
        for id in ids {
            await stopTracking(itemID: id, terminateProcesses: terminateProcesses)
        }
    }
}
