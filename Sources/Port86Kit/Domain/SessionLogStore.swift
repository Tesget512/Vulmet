import Combine
import Foundation

public struct RuntimeSessionRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var isRunning: Bool
    public var startedAt: Date
    public var endedAt: Date?
    public var exitCode: Int32?
    public var log: String

    public init(
        id: UUID,
        title: String,
        isRunning: Bool,
        startedAt: Date,
        endedAt: Date? = nil,
        exitCode: Int32? = nil,
        log: String = ""
    ) {
        self.id = id
        self.title = title
        self.isRunning = isRunning
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.exitCode = exitCode
        self.log = log
    }
}

@MainActor
public final class SessionStatusStore: ObservableObject {
    @Published public private(set) var runningItemIDs: Set<UUID> = []

    public init() {}

    public var hasRunningSessions: Bool {
        !runningItemIDs.isEmpty
    }

    public var runningSessionCount: Int {
        runningItemIDs.count
    }

    public func isItemRunning(_ id: UUID) -> Bool {
        runningItemIDs.contains(id)
    }

    internal func sync(runningIDs: Set<UUID>) {
        guard runningItemIDs != runningIDs else { return }
        runningItemIDs = runningIDs
    }
}

@MainActor
public final class SessionLogStore: ObservableObject {
    public let status = SessionStatusStore()

    @Published public var appSessions: [UUID: RuntimeSessionRecord] = [:] {
        didSet {
            syncRunningStatus()
        }
    }
    @Published public var sessionOrder: [UUID] = []
    @Published public var activeLogFilterID: UUID? = nil
    @Published public var liveLog: String = ""
    @Published public var consoleLog: String = ""
    public private(set) var liveDetectedRunningItemIDs: Set<UUID> = []

    public init() {}

    public var hasRunningSessions: Bool {
        status.hasRunningSessions
    }

    public var runningSessionCount: Int {
        status.runningSessionCount
    }

    public var orderedSessions: [RuntimeSessionRecord] {
        sessionOrder.compactMap { appSessions[$0] }
    }

    public func isItemRunning(_ id: UUID) -> Bool {
        status.isItemRunning(id)
    }

    public func startSession(
        id: UUID,
        title: String,
        initialLog: String = "",
        insertAtFront: Bool = true
    ) {
        appSessions[id] = RuntimeSessionRecord(
            id: id,
            title: title,
            isRunning: true,
            startedAt: Date(),
            endedAt: nil,
            exitCode: nil,
            log: initialLog
        )
        sessionOrder.removeAll { $0 == id }
        if insertAtFront {
            sessionOrder.insert(id, at: 0)
        } else {
            sessionOrder.append(id)
        }
        activeLogFilterID = id
    }

    public func finishSession(
        id: UUID,
        exitCode: Int32? = nil,
        endedAt: Date = Date()
    ) {
        guard var session = appSessions[id] else { return }
        session.isRunning = false
        session.endedAt = endedAt
        if let exitCode {
            session.exitCode = exitCode
        }
        appSessions[id] = session
    }

    public func appendLiveLog(
        _ text: String,
        limit: Int = 65_536,
        keeping: Int = 49_152
    ) {
        guard !text.isEmpty else { return }
        liveLog = LogBuffer.clampedTail(
            liveLog + text,
            limit: limit,
            keeping: keeping
        )
    }

    public func appendConsoleLog(
        _ line: String,
        limit: Int = 65_536,
        keeping: Int = 49_152
    ) {
        guard !line.isEmpty else { return }
        let normalized = line.hasSuffix("\n") ? line : line + "\n"
        consoleLog = LogBuffer.clampedTail(
            consoleLog + normalized,
            limit: limit,
            keeping: keeping
        )
    }

    public func appendSessionLog(
        itemID: UUID,
        text: String,
        limit: Int = 65_536,
        keeping: Int = 49_152
    ) {
        guard !text.isEmpty, var session = appSessions[itemID] else { return }
        session.log = LogBuffer.clampedTail(
            session.log + text,
            limit: limit,
            keeping: keeping
        )
        appSessions[itemID] = session
    }

    public func clearLog(for sessionID: UUID?) {
        if let sessionID {
            if var session = appSessions[sessionID] {
                session.log = ""
                appSessions[sessionID] = session
            }
        } else {
            liveLog = ""
        }
    }

    public func dismissFinishedSession(_ id: UUID) {
        guard appSessions[id]?.isRunning != true else { return }
        appSessions.removeValue(forKey: id)
        sessionOrder.removeAll { $0 == id }
        if activeLogFilterID == id {
            activeLogFilterID = nil
        }
    }

    /// Merges live prefix process detection results into `SessionStatusStore.runningItemIDs`
    /// without mutating `@Published appSessions` on every polling tick.
    public func syncLiveRunningItemIDs(_ ids: Set<UUID>) {
        guard liveDetectedRunningItemIDs != ids else { return }
        liveDetectedRunningItemIDs = ids
        syncRunningStatus()
    }

    public func clearLiveRunningItemID(_ id: UUID) {
        guard liveDetectedRunningItemIDs.remove(id) != nil else { return }
        syncRunningStatus()
    }

    private func syncRunningStatus() {
        let sessionRunning = Set(appSessions.values.lazy.filter(\.isRunning).map(\.id))
        let running = sessionRunning.union(liveDetectedRunningItemIDs)
        status.sync(runningIDs: running)
    }
}
