import Foundation
import VulmetKit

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
    private weak var boundService: BackendService?
    private weak var boundStore: LibraryStore?
    private var handoffSessions: [UUID: HandoffTrackedSession] = [:]

    private init() {}

    func startMonitoring(service: BackendService, store: LibraryStore) {
        boundService = service
        boundStore = store
        guard monitorTask == nil else { return }

        monitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.reconcileOnce()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    func registerHandoffSession(item: LibraryItem, startedAt: Date, store: LibraryStore?) {
        handoffSessions[item.id] = HandoffTrackedSession(
            item: item,
            startedAt: startedAt,
            store: store,
            consecutiveEmptyPolls: 0
        )
    }

    func cancelHandoffSession(itemID: UUID) {
        handoffSessions.removeValue(forKey: itemID)
    }

    func reconcileNow() async {
        await reconcileOnce()
    }

    private func buildMatchInput(for item: LibraryItem) -> LibraryItemProcessMatchInput {
        var installDirName: String? = nil
        if item.isSteamGame, !item.winePrefix.isEmpty {
            if let steamRoot = SteamLibraryScanner.resolveSteamRoot(
                prefixPath: item.winePrefix,
                itemExePath: item.exePath,
                itemWorkingDir: item.workingDir
            ),
               let dir = SteamArtworkResolver.resolveGameInstallDirectory(
                   appID: item.resolvedSteamAppID,
                   steamRoot: steamRoot,
                   prefixPath: item.winePrefix
               ) {
                installDirName = dir.lastPathComponent
            }
        }
        let isSteamClient = item.isSteamClient
        return LibraryItemProcessMatchInput(
            id: item.id,
            prefixPath: item.winePrefix,
            exePath: item.exePath,
            workingDir: item.workingDir,
            isSteamClient: isSteamClient,
            isSteamGame: item.isSteamGame,
            steamGameInstallDirName: installDirName
        )
    }

    private func reconcileOnce() async {
        guard let service = boundService else { return }
        let storeItems = boundStore?.items ?? []

        var candidateItems: [LibraryItem] = storeItems.filter {
            $0.runnerMode == .customWine && !$0.winePrefix.isEmpty
        }
        if let virtualSteam = service.steamProductItem,
           !virtualSteam.winePrefix.isEmpty,
           !candidateItems.contains(where: { $0.id == virtualSteam.id }) {
            candidateItems.append(virtualSteam)
        }
        for tracked in handoffSessions.values where !candidateItems.contains(where: { $0.id == tracked.item.id }) {
            if tracked.item.runnerMode == .customWine && !tracked.item.winePrefix.isEmpty {
                candidateItems.append(tracked.item)
            }
        }

        var prefixesToScan = Set<String>()
        for item in candidateItems {
            let norm = ContainerProcessMonitor.normalizePrefixPath(item.winePrefix)
            if !norm.isEmpty { prefixesToScan.insert(norm) }
        }
        for prefix in service.prefixes {
            let norm = ContainerProcessMonitor.normalizePrefixPath(prefix.path)
            if !norm.isEmpty { prefixesToScan.insert(norm) }
        }
        guard !prefixesToScan.isEmpty else {
            service.sessionLogStore.syncLiveRunningItemIDs([])
            return
        }

        let prefixList = Array(prefixesToScan)
        let grouped = await Task.detached(priority: .utility) {
            ContainerProcessMonitor.runningProcessesByPrefix(forPrefixes: prefixList)
        }.value
        guard !Task.isCancelled else { return }

        let prefixSummariesByPath: [String: PrefixSummary] = Dictionary(
            uniqueKeysWithValues: service.prefixes.map {
                (ContainerProcessMonitor.normalizePrefixPath($0.path), $0)
            }
        )
        for (normPrefix, procs) in grouped {
            let summary = prefixSummariesByPath[normPrefix]
            let wineRoot = (summary?.wineRoot?.isEmpty == false) ? summary?.wineRoot : service.preferredWineRoot
            SteamLifecycleGuard.shared.updateObservedProcesses(
                prefixPath: normPrefix,
                processes: procs,
                wineRoot: wineRoot,
                frameworksDir: nil
            )
        }

        var liveIDs = Set<UUID>()
        var matchedPrimaryByItem: [UUID: WineRunningProcess] = [:]
        for item in candidateItems {
            let normPrefix = ContainerProcessMonitor.normalizePrefixPath(item.winePrefix)
            guard let procs = grouped[normPrefix], !procs.isEmpty else { continue }
            let input = buildMatchInput(for: item)
            let matched = LibraryItemProcessMatcher.matchProcesses(for: input, in: procs)
            if let primary = matched.first {
                liveIDs.insert(item.id)
                matchedPrimaryByItem[item.id] = primary
            }
        }

        service.sessionLogStore.syncLiveRunningItemIDs(liveIDs)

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
    }
}
