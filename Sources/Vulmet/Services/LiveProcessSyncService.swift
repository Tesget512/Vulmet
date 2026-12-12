import Foundation
import VulmetKit

private struct LiveProcessCandidateSnapshot: Sendable {
    let id: UUID
    let winePrefix: String
    let exePath: String
    let workingDir: String
    let isSteamClient: Bool
    let isSteamGame: Bool
    let resolvedSteamAppID: String
}

private struct LiveProcessScanResult: Sendable {
    let grouped: [String: [WineRunningProcess]]
    let normalizedByRawPrefix: [String: String]
    let liveIDs: Set<UUID>
    let matchedPrimaryByItem: [UUID: WineRunningProcess]
    let hasAnyRunningProcess: Bool
}

/// Lightweight periodic reconciler that binds Home card "Running / Stop" state to real alive
/// Windows processes inside each managed `WINEPREFIX`, handles launcher/self-relaunch session
/// handoffs cleanly, and feeds observed Steam processes to `SteamLifecycleGuard`.
@MainActor
final class LiveProcessSyncService {
    static let shared = LiveProcessSyncService()

    private struct HandoffTrackedSession {
        let item: LibraryItem
        let startedAt: Date
        weak var store: LibraryStore?
        var consecutiveEmptyPolls: Int
    }

    private var monitorTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var sleepGeneration: UInt64 = 0
    private var activeReconcileTask: Task<Void, Never>?
    private var reconcileGeneration: UInt64 = 0
    private weak var boundService: BackendService?
    private weak var boundStore: LibraryStore?
    private var handoffSessions: [UUID: HandoffTrackedSession] = [:]
    private let steamInstallDirCache = SteamInstallDirectoryCache()
    private var pollingBackoff = LiveProcessPollingBackoff()
    private var lastNonEmptyObservedPrefixes: Set<String> = []

    private init() {}

    func startMonitoring(service: BackendService, store: LibraryStore) {
        boundService = service
        boundStore = store
        guard monitorTask == nil else { return }

        pollingBackoff.resetToActive()
        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.activeReconcileTask == nil {
                    await self.runReconcilePass()
                }
                guard !Task.isCancelled else { return }
                await self.sleepForNextPoll()
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        sleepGeneration &+= 1
        sleepTask?.cancel()
        sleepTask = nil
        reconcileGeneration &+= 1
        activeReconcileTask?.cancel()
        activeReconcileTask = nil
        lastNonEmptyObservedPrefixes.removeAll()
    }

    /// Resets idle backoff immediately to the active 2s cadence and wakes any long idle sleep.
    func notifyActivity() {
        pollingBackoff.resetToActive()
        sleepGeneration &+= 1
        sleepTask?.cancel()
        sleepTask = nil
    }

    func registerHandoffSession(item: LibraryItem, startedAt: Date, store: LibraryStore?) {
        handoffSessions[item.id] = HandoffTrackedSession(
            item: item,
            startedAt: startedAt,
            store: store,
            consecutiveEmptyPolls: 0
        )
        notifyActivity()
    }

    func cancelHandoffSession(itemID: UUID) {
        handoffSessions.removeValue(forKey: itemID)
    }

    func reconcileNow() async {
        notifyActivity()
        if let existing = activeReconcileTask {
            await existing.value
        }
        await runReconcilePass()
    }

    private func runReconcilePass() async {
        reconcileGeneration &+= 1
        let gen = reconcileGeneration
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.reconcileOnce()
        }
        activeReconcileTask = task
        await task.value
        if reconcileGeneration == gen {
            activeReconcileTask = nil
        }
    }

    private func sleepForNextPoll() async {
        let nanos = pollingBackoff.currentIntervalNanoseconds
        sleepGeneration &+= 1
        let gen = sleepGeneration
        let task = Task<Void, Never> {
            _ = try? await Task.sleep(nanoseconds: nanos)
        }
        sleepTask = task
        await task.value
        if sleepGeneration == gen {
            sleepTask = nil
        }
    }

    nonisolated private static func buildMatchInput(
        for item: LiveProcessCandidateSnapshot,
        installDirCache: SteamInstallDirectoryCache
    ) -> LibraryItemProcessMatchInput {
        var installDirName: String? = nil
        if item.isSteamGame, !item.winePrefix.isEmpty {
            installDirName = installDirCache.resolveInstallDirName(
                appID: item.resolvedSteamAppID,
                prefixPath: item.winePrefix,
                itemExePath: item.exePath,
                itemWorkingDir: item.workingDir
            )
        }
        return LibraryItemProcessMatchInput(
            id: item.id,
            prefixPath: item.winePrefix,
            exePath: item.exePath,
            workingDir: item.workingDir,
            isSteamClient: item.isSteamClient,
            isSteamGame: item.isSteamGame,
            steamGameInstallDirName: installDirName
        )
    }

    private func reconcileOnce() async {
        guard let service = boundService else { return }
        let storeItems = boundStore?.items ?? []
        let hasActiveServiceWork = !service.sessionProcesses.isEmpty
            || !handoffSessions.isEmpty
            || service.isGameRunning
            || service.isInstallingApp
            || service.isSteamBusy
            || storeItems.contains(where: { SteamGameSessionTracker.shared.isTracking(itemID: $0.id) })

        var candidateItems: [LibraryItem] = storeItems.filter {
            !$0.isLegacyCrossOverItem && !$0.winePrefix.isEmpty
        }
        if let virtualSteam = service.steamProductItem,
           !virtualSteam.winePrefix.isEmpty,
           !candidateItems.contains(where: { $0.id == virtualSteam.id }) {
            candidateItems.append(virtualSteam)
        }
        for tracked in handoffSessions.values where !candidateItems.contains(where: { $0.id == tracked.item.id }) {
            if !tracked.item.isLegacyCrossOverItem && !tracked.item.winePrefix.isEmpty {
                candidateItems.append(tracked.item)
            }
        }

        let itemSnapshots: [LiveProcessCandidateSnapshot] = candidateItems.map { item in
            LiveProcessCandidateSnapshot(
                id: item.id,
                winePrefix: item.winePrefix,
                exePath: item.exePath,
                workingDir: item.workingDir,
                isSteamClient: item.isSteamClient,
                isSteamGame: item.isSteamGame,
                resolvedSteamAppID: item.resolvedSteamAppID
            )
        }
        let rawPrefixPaths: [String] = itemSnapshots.map(\.winePrefix) + service.prefixes.map(\.path)
        let hasCandidatePrefixes = rawPrefixPaths.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard hasCandidatePrefixes else {
            service.sessionLogStore.syncLiveRunningItemIDs([])
            pollingBackoff.recordPoll(hasActivity: hasActiveServiceWork)
            return
        }

        let installDirCache = self.steamInstallDirCache
        let scanResult: LiveProcessScanResult = await Task.detached(priority: .utility) {
            var normalizedByRawPrefix: [String: String] = [:]
            func normalizedPrefix(for rawPath: String) -> String {
                if let existing = normalizedByRawPrefix[rawPath] {
                    return existing
                }
                let normalized = ContainerProcessMonitor.normalizePrefixPath(rawPath)
                normalizedByRawPrefix[rawPath] = normalized
                return normalized
            }

            var prefixesToScan = Set<String>()
            for rawPath in rawPrefixPaths {
                let norm = normalizedPrefix(for: rawPath)
                if !norm.isEmpty {
                    prefixesToScan.insert(norm)
                }
            }
            guard !prefixesToScan.isEmpty else {
                return LiveProcessScanResult(
                    grouped: [:],
                    normalizedByRawPrefix: normalizedByRawPrefix,
                    liveIDs: [],
                    matchedPrimaryByItem: [:],
                    hasAnyRunningProcess: false
                )
            }

            let grouped = ContainerProcessMonitor.runningProcessesByPrefix(
                forPrefixes: Array(prefixesToScan)
            )
            let hasAnyRunningProcess = grouped.values.contains { !$0.isEmpty }

            var liveIDs = Set<UUID>()
            var matchedPrimaryByItem: [UUID: WineRunningProcess] = [:]
            if hasAnyRunningProcess {
                for item in itemSnapshots {
                    let normPrefix = normalizedPrefix(for: item.winePrefix)
                    guard let procs = grouped[normPrefix], !procs.isEmpty else { continue }
                    let input = Self.buildMatchInput(for: item, installDirCache: installDirCache)
                    let matched = LibraryItemProcessMatcher.matchProcesses(for: input, in: procs)
                    if let primary = matched.first {
                        liveIDs.insert(item.id)
                        matchedPrimaryByItem[item.id] = primary
                    }
                }
            }

            return LiveProcessScanResult(
                grouped: grouped,
                normalizedByRawPrefix: normalizedByRawPrefix,
                liveIDs: liveIDs,
                matchedPrimaryByItem: matchedPrimaryByItem,
                hasAnyRunningProcess: hasAnyRunningProcess
            )
        }.value
        guard !Task.isCancelled else { return }

        if scanResult.hasAnyRunningProcess || !lastNonEmptyObservedPrefixes.isEmpty {
            let prefixSummariesByPath: [String: PrefixSummary] = ContainerProcessMonitor.mapByNormalizedPrefixPath(
                service.prefixes,
                path: \.path,
                normalizer: { rawPath in
                    scanResult.normalizedByRawPrefix[rawPath]
                        ?? ContainerProcessMonitor.normalizePrefixPath(rawPath)
                }
            )
            var nextNonEmptyPrefixes = Set<String>()
            for (normPrefix, procs) in scanResult.grouped {
                if !procs.isEmpty {
                    nextNonEmptyPrefixes.insert(normPrefix)
                    let summary = prefixSummariesByPath[normPrefix]
                    let wineRoot = (summary?.wineRoot?.isEmpty == false) ? summary?.wineRoot : service.preferredWineRoot
                    SteamLifecycleGuard.shared.updateObservedProcesses(
                        prefixPath: normPrefix,
                        processes: procs,
                        wineRoot: wineRoot,
                        frameworksDir: nil
                    )
                } else if lastNonEmptyObservedPrefixes.contains(normPrefix) {
                    let summary = prefixSummariesByPath[normPrefix]
                    let wineRoot = (summary?.wineRoot?.isEmpty == false) ? summary?.wineRoot : service.preferredWineRoot
                    SteamLifecycleGuard.shared.updateObservedProcesses(
                        prefixPath: normPrefix,
                        processes: [],
                        wineRoot: wineRoot,
                        frameworksDir: nil
                    )
                }
            }
            for vanishedPrefix in lastNonEmptyObservedPrefixes where scanResult.grouped[vanishedPrefix] == nil {
                SteamLifecycleGuard.shared.updateObservedProcesses(
                    prefixPath: vanishedPrefix,
                    processes: [],
                    wineRoot: service.preferredWineRoot,
                    frameworksDir: nil
                )
            }
            lastNonEmptyObservedPrefixes = nextNonEmptyPrefixes
        }

        service.sessionLogStore.syncLiveRunningItemIDs(scanResult.liveIDs)
        let matchedPrimaryByItem = scanResult.matchedPrimaryByItem

        let trackedIDs = Array(handoffSessions.keys)
        for itemID in trackedIDs {
            guard var session = handoffSessions[itemID] else { continue }
            if let primary = matchedPrimaryByItem[itemID] {
                session.consecutiveEmptyPolls = 0
                handoffSessions[itemID] = session
                service.hudManager.updateSessionTarget(
                    id: itemID,
                    pid: primary.pid,
                    prefixPath: session.item.winePrefix,
                    executableName: primary.windowsExecutableName
                )
            } else {
                session.consecutiveEmptyPolls += 1
                if session.consecutiveEmptyPolls >= 2 {
                    handoffSessions.removeValue(forKey: itemID)
                    let endedAt = Date()
                    if var appSession = service.appSessions[itemID], appSession.isRunning {
                        appSession.isRunning = false
                        appSession.exitCode = appSession.exitCode ?? 0
                        appSession.endedAt = endedAt
                        service.appSessions[itemID] = appSession
                    }
                    session.store?.addPlayTime(id: itemID, startedAt: session.startedAt, endedAt: endedAt)
                    service.hudManager.sessionEnded(id: itemID)
                } else {
                    handoffSessions[itemID] = session
                }
            }
        }

        let currentStoreItems = boundStore?.items ?? []
        let hasPostReconcileActivity = scanResult.hasAnyRunningProcess
            || !service.sessionProcesses.isEmpty
            || !handoffSessions.isEmpty
            || service.isGameRunning
            || service.isInstallingApp
            || service.isSteamBusy
            || currentStoreItems.contains(where: { SteamGameSessionTracker.shared.isTracking(itemID: $0.id) })
        pollingBackoff.recordPoll(hasActivity: hasPostReconcileActivity)
    }
}
