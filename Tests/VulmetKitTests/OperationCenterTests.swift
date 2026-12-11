import Combine
import Foundation
import XCTest
@testable import VulmetKit

@MainActor
final class OperationCenterTests: XCTestCase {
    func testTracksProgressUntilCompletion() {
        let center = OperationCenter()
        let id = center.start(
            kind: .steamInstall,
            title: "Install Steam",
            cancellable: true
        )
        center.update(
            id: id,
            phase: "Downloading",
            detail: "SteamSetup.exe",
            progress: 0.4
        )
        XCTAssertEqual(center.active.count, 1)
        XCTAssertEqual(center.operations[0].progress, 0.4)
        center.complete(id: id)
        XCTAssertTrue(center.active.isEmpty)
        XCTAssertEqual(center.operations[0].status, .completed)
        XCTAssertEqual(center.operations[0].progress, 1.0)
    }

    func testRecordsFailureAndAllowsDismissal() {
        let center = OperationCenter()
        let id = center.start(kind: .containerInit, title: "Create Container")
        center.fail(id: id, error: "wineboot failed")
        XCTAssertEqual(
            center.operations[0].status,
            .failed("wineboot failed")
        )
        center.dismiss(id: id)
        XCTAssertTrue(center.operations.isEmpty)
    }

    func testCancellationStopsActiveOperation() {
        let center = OperationCenter()
        let id = center.start(
            kind: .graphicsLayer,
            title: "Install DXVK",
            cancellable: true
        )
        center.cancel(id: id)
        XCTAssertEqual(center.operations[0].status, .cancelled)
        XCTAssertFalse(center.operations[0].isCancellable)
    }

    func testKeepsBoundedTaskLogAlongsideOperationStatus() {
        let center = OperationCenter()
        let id = center.start(kind: .containerInit, title: "Create Container")

        center.appendLog(id: id, text: String(repeating: "a", count: 100))
        center.appendLog(id: id, text: "TAIL", limit: 40, keeping: 30)

        XCTAssertEqual(center.operations[0].log.count, 30)
        XCTAssertTrue(center.operations[0].log.hasSuffix("TAIL\n"))
    }

    func testMostRecentOperationSurvivesCompletionUntilDismissed() {
        let center = OperationCenter()
        let first = center.start(kind: .containerInit, title: "First")
        let second = center.start(kind: .steamInstall, title: "Second")

        XCTAssertEqual(center.mostRecentOperation?.id, second)
        center.complete(id: second)
        center.complete(id: first)
        XCTAssertTrue(center.active.isEmpty)
        XCTAssertEqual(center.mostRecentOperation?.id, second)
        center.dismiss(id: second)
        XCTAssertEqual(center.mostRecentOperation?.id, first)
    }

    func testOperationCatalogInfersLongRunningCLICommands() {
        XCTAssertEqual(
            OperationCatalog.infer(arguments: ["prefix", "cjk-fonts"]).kind,
            .fontSetup
        )
        XCTAssertEqual(
            OperationCatalog.infer(arguments: ["prefix", "install-app"]).kind,
            .appInstall
        )
        XCTAssertEqual(
            OperationCatalog.infer(arguments: ["steam", "patch-webhelper"]).kind,
            .steamRepair
        )
        XCTAssertEqual(
            OperationCatalog.infer(arguments: ["prefix", "clone"]).kind,
            .containerClone
        )
    }

    func testCancelledOperationCannotBeOverwrittenByLateCompletionOrFailure() {
        let center = OperationCenter()
        let id = center.start(
            kind: .containerInit,
            title: "Create",
            cancellable: true
        )
        center.cancel(id: id)
        center.complete(id: id)
        center.fail(id: id, error: "late failure")

        XCTAssertEqual(center.operations[0].status, .cancelled)
    }

    func testProgressDoesNotMoveBackwardWhenPipelineStagesChangeScale() {
        let center = OperationCenter()
        let id = center.start(kind: .containerInit, title: "Create")

        center.update(id: id, progress: 0.5)
        center.update(id: id, progress: 0.25)

        XCTAssertEqual(center.operations[0].progress, 0.5)
    }

    func testActiveTransitionStreamDeduplicatesHighFrequencyProgressAndLogUpdates() {
        let center = OperationCenter()
        var transitions: [Bool] = []
        let cancellable = center.$operations
            .map { ops in ops.contains(where: { $0.status == .running }) }
            .removeDuplicates()
            .sink { transitions.append($0) }
        defer { cancellable.cancel() }

        let id = center.start(kind: .containerInit, title: "Create Container", cancellable: true)
        for step in 1...200 {
            center.update(
                id: id,
                phase: "Step \(step)",
                detail: "Running \(step)/200",
                progress: Double(step) / 200.0
            )
            center.appendLog(id: id, text: "line \(step)")
        }
        center.complete(id: id)
        center.dismiss(id: id)

        XCTAssertEqual(transitions, [false, true, false])
    }
}
