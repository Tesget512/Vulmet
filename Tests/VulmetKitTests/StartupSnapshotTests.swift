import XCTest
@testable import VulmetKit

final class StartupSnapshotTests: XCTestCase {
    private struct DummySnapshot: Codable, Equatable {
        let count: Int
        let label: String
    }

    func testRoundTripSaveAndLoad() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("port86-snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("ui-snapshot-v1.json")

        let payload = DummySnapshot(count: 4, label: "winecx-ready")
        XCTAssertTrue(StartupSnapshotStore.save(payload, to: file))
        let loaded = StartupSnapshotStore.load(DummySnapshot.self, from: file)
        XCTAssertEqual(loaded, payload)
    }

    func testRejectsCorruptOrMismatchedSchema() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("port86-snap-bad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("bad.json")
        try Data("{broken json".utf8).write(to: file)
        XCTAssertNil(StartupSnapshotStore.load(DummySnapshot.self, from: file))

        let future = StartupSnapshotEnvelope(schemaVersion: 99, payload: DummySnapshot(count: 1, label: "v99"))
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(future).write(to: file)
        XCTAssertNil(StartupSnapshotStore.load(DummySnapshot.self, from: file))
    }
}
