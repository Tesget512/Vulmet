import Foundation
import VulmetKit

/// Lightweight independent tracker for Steam game sessions handed off via `steam.exe -applaunch <appid>`
/// IPC (or cold-start Steam self-relaunch). Keeps zero `@Published` state on `BackendService`.
@MainActor
final class SteamGameSessionTracker {
    static let shared = SteamGameSessionTracker()

    private struct TrackedSession {
        let prefixPath: String
        let installDirName: String?
        let knownExecutablePath: String?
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
        knownExecutablePath: String? = nil,
        steamAbsenceGracePolls: Int = 5,
        onLog: @escaping @MainActor (String) -> Void,
        onDetectedGameProcess: @escaping @MainActor (Int32, String) -> Void,
        onFinished: @escaping @MainActor (Int32) -> Void
    ) {
        sessions[itemID]?.task.cancel()
        sessions.removeValue(forKey: itemID)

        let task = Task { [weak self] in
            var stateMachine = SteamGameSessionStateMachine(
                prefixPath: prefixPath,
                installDirName: installDirName,
                knownExecutablePath: knownExecutablePath,
                baselineNonSteamPIDs: baselineNonSteamPIDs,
                steamAbsenceGracePolls: steamAbsenceGracePolls,
                emptyAfterLaunchGracePolls: 2,
                startupTimeoutSeconds: max(30.0, startupTimeoutSeconds),
                startedAt: Date()
            )

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { return }

                let snapshot = await Task.detached(priority: .utility) {
                    ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath)
                }.value
                if Task.isCancelled { return }

                switch stateMachine.processPoll(snapshot: snapshot, now: Date()) {
                case let .continueTracking(newlyDetected, activePIDs):
                    self?.updateTrackedPIDs(activePIDs, for: itemID)
                    for proc in newlyDetected {
                        onLog("[Vulmet Steam] Detected game process for AppID \(appID): \(proc.windowsExecutableName) (PID \(proc.pid))\n")
                        onDetectedGameProcess(proc.pid, proc.windowsExecutableName)
                    }
                case .finishedGameExited:
                    onLog("[Vulmet Steam] Game process for AppID \(appID) exited.\n")
                    self?.sessions.removeValue(forKey: itemID)
                    onFinished(0)
                    return
                case .finishedSteamExited:
                    onLog("[Vulmet Steam] Steam remained absent for \(steamAbsenceGracePolls) consecutive polls before a game process appeared for AppID \(appID).\n")
                    self?.sessions.removeValue(forKey: itemID)
                    onFinished(0)
                    return
                case .finishedStartupTimeout:
                    onLog("[Vulmet Steam] Launch handoff for AppID \(appID) completed (no active game process detected within \(Int(startupTimeoutSeconds))s).\n")
                    self?.sessions.removeValue(forKey: itemID)
                    onFinished(0)
                    return
                }
            }
        }

        sessions[itemID] = TrackedSession(
            prefixPath: prefixPath,
            installDirName: installDirName,
            knownExecutablePath: knownExecutablePath,
            trackedPIDs: [],
            task: task
        )
    }

    private func updateTrackedPIDs(_ pids: Set<Int32>, for itemID: UUID) {
        sessions[itemID]?.trackedPIDs = pids
    }

    /// Stops tracking for `itemID` and optionally terminates any tracked game processes in that prefix.
    /// Double-checks live prefix processes against strict game matching to guarantee Steam host/helper,
    /// redistributable installers, and unrelated sibling apps are never terminated.
    func stopTracking(itemID: UUID, terminateProcesses: Bool) async {
        guard let tracked = sessions.removeValue(forKey: itemID) else { return }
        tracked.task.cancel()
        guard terminateProcesses, !tracked.trackedPIDs.isEmpty else { return }
        let prefix = tracked.prefixPath
        let live = await Task.detached(priority: .utility) {
            ContainerProcessMonitor.runningProcesses(forPrefix: prefix)
        }.value
        let verifier = SteamGameSessionStateMachine(
            prefixPath: prefix,
            installDirName: tracked.installDirName,
            knownExecutablePath: tracked.knownExecutablePath
        )
        let verifiedLiveGamePIDs = Set(verifier.matchingGameProcesses(in: live).map(\.pid))
        for pid in tracked.trackedPIDs {
            guard verifiedLiveGamePIDs.contains(pid) else { continue }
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
