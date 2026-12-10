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
        if let phase { operations[index].phase = phase }
        if let detail { operations[index].detail = detail }
        if let progress {
            operations[index].progress = max(
                operations[index].progress,
                min(1, max(0, progress))
            )
        }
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
        operations[index].log += text.hasSuffix("\n") ? text : text + "\n"
        operations[index].log = LogBuffer.clampedTail(
            operations[index].log,
            limit: limit,
            keeping: keeping
        )
    }

    public func complete(id: UUID, phase: String? = nil, detail: String? = nil) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        guard operations[index].status == .running else { return }
        if let phase { operations[index].phase = phase }
        if let detail { operations[index].detail = detail }
        operations[index].status = .completed
        operations[index].progress = 1
        operations[index].isCancellable = false
    }

    public func fail(id: UUID, error: String) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        guard operations[index].status == .running else { return }
        operations[index].status = .failed(error)
        operations[index].detail = error
        operations[index].isCancellable = false
    }

    public func cancel(id: UUID, detail: String? = nil) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        if operations[index].status == .running {
            operations[index].status = .cancelled
            operations[index].isCancellable = false
        }
        if let detail, !detail.isEmpty {
            operations[index].detail = detail
        }
    }

    public func setCancelDetail(id: UUID, phase: String? = nil, detail: String) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        if let phase { operations[index].phase = phase }
        operations[index].detail = detail
        operations[index].status = .cancelled
        operations[index].isCancellable = false
    }

    public func dismiss(id: UUID) {
        operations.removeAll { $0.id == id }
    }
}
