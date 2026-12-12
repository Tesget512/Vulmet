import Combine
import Foundation

public enum OperationKind: String, CaseIterable, Sendable {
    case containerInit
    case containerClone
    case containerConfig
    case runtimeRepair
    case fontSetup
    case appInstall
    case refresh
    case steamInstall
    case steamLaunch
    case steamSync
    case steamRepair
    case runtimeInstall
    case graphicsLayer
    case engineInstall
    case cacheMaintenance
}

public enum OperationStatus: Equatable, Sendable {
    case running
    case completed
    case failed(String)
    case cancelled
}

public struct OperationRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: OperationKind
    public let title: String
    public var phase: String
    public var detail: String
    public var progress: Double
    public var status: OperationStatus
    public var isCancellable: Bool
    public var log: String
    public let startedAt: Date

    public init(
        id: UUID = UUID(),
        kind: OperationKind,
        title: String,
        phase: String = "",
        detail: String = "",
        progress: Double = 0,
        status: OperationStatus = .running,
        isCancellable: Bool = false,
        log: String = "",
        startedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.phase = phase
        self.detail = detail
        self.progress = min(1, max(0, progress))
        self.status = status
        self.isCancellable = isCancellable
        self.log = log
        self.startedAt = startedAt
    }
}

@MainActor
public final class OperationCenter: ObservableObject {
    @Published public private(set) var operations: [OperationRecord] = []

    public init() {}

    public var active: [OperationRecord] {
        operations.filter { $0.status == .running }
    }

    public var mostRecentOperation: OperationRecord? {
        operations.last
    }

    @discardableResult
    public func start(
        kind: OperationKind,
        title: String,
        phase: String = "",
        detail: String = "",
        cancellable: Bool = false
    ) -> UUID {
        let record = OperationRecord(
            kind: kind,
            title: title,
            phase: phase,
            detail: detail,
            isCancellable: cancellable
        )
        operations.append(record)
        return record.id
    }

    public func update(
        id: UUID,
        phase: String? = nil,
        detail: String? = nil,
        progress: Double? = nil
    ) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        guard operations[index].status == .running else { return }
        var updated = operations[index]
        if let phase { updated.phase = phase }
        if let detail { updated.detail = detail }
        if let progress {
            updated.progress = max(
                updated.progress,
                min(1, max(0, progress))
            )
        }
        guard updated != operations[index] else { return }
        operations[index] = updated
    }

    public func appendLog(
        id: UUID,
        text: String,
        limit: Int = 65_536,
        keeping: Int = 49_152
    ) {
        guard !text.isEmpty,
              let index = operations.firstIndex(where: { $0.id == id }) else {
            return
        }
        var updated = operations[index]
        updated.log += text.hasSuffix("\n") ? text : text + "\n"
        updated.log = LogBuffer.clampedTail(
            updated.log,
            limit: limit,
            keeping: keeping
        )
        guard updated != operations[index] else { return }
        operations[index] = updated
    }

    public func complete(id: UUID, phase: String? = nil, detail: String? = nil) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        guard operations[index].status == .running else { return }
        var updated = operations[index]
        if let phase { updated.phase = phase }
        if let detail { updated.detail = detail }
        updated.status = .completed
        updated.progress = 1
        updated.isCancellable = false
        operations[index] = updated
    }

    public func fail(id: UUID, error: String) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        guard operations[index].status == .running else { return }
        var updated = operations[index]
        updated.status = .failed(error)
        updated.detail = error
        updated.isCancellable = false
        operations[index] = updated
    }

    public func cancel(id: UUID, detail: String? = nil) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        var updated = operations[index]
        if updated.status == .running {
            updated.status = .cancelled
            updated.isCancellable = false
        }
        if let detail, !detail.isEmpty {
            updated.detail = detail
        }
        guard updated != operations[index] else { return }
        operations[index] = updated
    }

    public func setCancelDetail(id: UUID, phase: String? = nil, detail: String) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        var updated = operations[index]
        if let phase { updated.phase = phase }
        updated.detail = detail
        updated.status = .cancelled
        updated.isCancellable = false
        guard updated != operations[index] else { return }
        operations[index] = updated
    }

    public func dismiss(id: UUID) {
        operations.removeAll { $0.id == id }
    }
}
