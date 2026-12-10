import AppKit
import Combine
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Port86Kit

final class AppIconCacheTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-icon-cache-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func writeTestPNG(named name: String, width: Int = 32, height: Int = 32) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "AppIconCacheTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create bitmap rep"])
        }
        rep.setColor(.systemBlue, atX: 0, y: 0)
        rep.setColor(.systemGreen, atX: width - 1, y: height - 1)
        guard let cgImage = rep.cgImage,
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "AppIconCacheTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination"])
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "AppIconCacheTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG"])
        }
        return url
    }

    func testMemoryCacheMissThenAsyncLoadHitAndInvalidate() async throws {
        let cache = AppIconCache(countLimit: 16, totalCostLimit: 4 * 1024 * 1024)
        let pngURL = try writeTestPNG(named: "icon.png", width: 48, height: 48)

        XCTAssertNil(cache.cachedImage(forPath: pngURL.path))

        let loaded = await cache.loadImage(forPath: pngURL.path)
        XCTAssertNotNil(loaded)
        XCTAssertEqual(Int(loaded?.size.width ?? 0), 48)
        XCTAssertEqual(Int(loaded?.size.height ?? 0), 48)

        let cached = cache.cachedImage(forPath: pngURL.path)
        XCTAssertNotNil(cached)
        XCTAssertTrue(loaded === cached)

        cache.invalidate(path: pngURL.path)
        XCTAssertNil(cache.cachedImage(forPath: pngURL.path))
    }

    func testRemoveAllClearsCachedEntries() async throws {
        let cache = AppIconCache(countLimit: 16, totalCostLimit: 4 * 1024 * 1024)
        let first = try writeTestPNG(named: "first.png")
        let second = try writeTestPNG(named: "second.png")

        _ = await cache.loadImage(forPath: first.path)
        _ = await cache.loadImage(forPath: second.path)
        XCTAssertNotNil(cache.cachedImage(forPath: first.path))
        XCTAssertNotNil(cache.cachedImage(forPath: second.path))

        cache.removeAll()
        XCTAssertNil(cache.cachedImage(forPath: first.path))
        XCTAssertNil(cache.cachedImage(forPath: second.path))
    }

    func testEmptyAndMissingPathsReturnNil() async {
        let cache = AppIconCache()
        XCTAssertNil(cache.cachedImage(forPath: ""))
        XCTAssertNil(cache.cachedImage(forPath: "   \n"))
        let emptyResult = await cache.loadImage(forPath: "")
        let missingResult = await cache.loadImage(forPath: tempDir.appendingPathComponent("does-not-exist.png").path)
        XCTAssertNil(emptyResult)
        XCTAssertNil(missingResult)
    }

    func testConcurrentLoadsCoalesceCleanly() async throws {
        let cache = AppIconCache(countLimit: 16, totalCostLimit: 4 * 1024 * 1024)
        let pngURL = try writeTestPNG(named: "concurrent.png", width: 64, height: 64)

        let images: [NSImage] = await withTaskGroup(of: NSImage?.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    await cache.loadImage(forPath: pngURL.path)
                }
            }
            var results: [NSImage] = []
            for await img in group {
                if let img {
                    results.append(img)
                }
            }
            return results
        }

        XCTAssertEqual(images.count, 12)
        let cached = cache.cachedImage(forPath: pngURL.path)
        XCTAssertNotNil(cached)
        for img in images {
            XCTAssertEqual(Int(img.size.width), 64)
            XCTAssertEqual(Int(img.size.height), 64)
        }
    }
}

@MainActor
private final class ParentServiceHarness: ObservableObject {
    @Published var unrelatedState: String = "idle"
    let sessionLogStore = SessionLogStore()

    var liveLog: String {
        get { sessionLogStore.liveLog }
        set { sessionLogStore.liveLog = newValue }
    }

    var consoleLog: String {
        get { sessionLogStore.consoleLog }
        set { sessionLogStore.consoleLog = newValue }
    }

    var appSessions: [UUID: RuntimeSessionRecord] {
        get { sessionLogStore.appSessions }
        set { sessionLogStore.appSessions = newValue }
    }

    var sessionOrder: [UUID] {
        get { sessionLogStore.sessionOrder }
        set { sessionLogStore.sessionOrder = newValue }
    }

    var activeLogFilterID: UUID? {
        get { sessionLogStore.activeLogFilterID }
        set { sessionLogStore.activeLogFilterID = newValue }
    }
}

@MainActor
final class SessionLogStoreTests: XCTestCase {
    func testLogAppendsClampBuffersAndTriggerStoreUpdatesOnly() {
        let parent = ParentServiceHarness()
        let store = parent.sessionLogStore
        let status = store.status

        var parentChanges = 0
        var logStoreChanges = 0
        var statusChanges = 0

        let c1 = parent.objectWillChange.sink { _ in parentChanges += 1 }
        let c2 = store.objectWillChange.sink { _ in logStoreChanges += 1 }
        let c3 = status.objectWillChange.sink { _ in statusChanges += 1 }
        defer {
            c1.cancel()
            c2.cancel()
            c3.cancel()
        }

        let sessionID = UUID()
        store.startSession(id: sessionID, title: "TestGame", initialLog: "start\n")
        XCTAssertEqual(parentChanges, 0)
        XCTAssertEqual(statusChanges, 1)
        XCTAssertTrue(status.isItemRunning(sessionID))
        XCTAssertEqual(status.runningSessionCount, 1)
        XCTAssertTrue(store.hasRunningSessions)

        let statusBeforeLogs = statusChanges
        let logChangesBeforeAppends = logStoreChanges

        for i in 0..<50 {
            store.appendLiveLog("live-\(i)-\(String(repeating: "x", count: 10))\n", limit: 120, keeping: 80)
            store.appendConsoleLog("console-\(i)-\(String(repeating: "y", count: 10))", limit: 120, keeping: 80)
            store.appendSessionLog(itemID: sessionID, text: "session-\(i)-\(String(repeating: "z", count: 10))\n", limit: 120, keeping: 80)
        }

        XCTAssertEqual(parentChanges, 0, "Enclosing parent ObservableObject must not emit on log mutations")
        XCTAssertEqual(statusChanges, statusBeforeLogs, "SessionStatusStore must not emit on log appends")
        XCTAssertGreaterThan(logStoreChanges, logChangesBeforeAppends)

        XCTAssertLessThanOrEqual(store.liveLog.count, 120)
        XCTAssertLessThanOrEqual(store.consoleLog.count, 120)
        XCTAssertLessThanOrEqual(store.appSessions[sessionID]?.log.count ?? 0, 120)
        XCTAssertTrue(store.liveLog.contains("live-49-"))
        XCTAssertTrue(store.consoleLog.contains("console-49-"))
        XCTAssertTrue(store.appSessions[sessionID]?.log.contains("session-49-") == true)

        store.clearLog(for: sessionID)
        store.clearLog(for: nil)
        XCTAssertEqual(store.appSessions[sessionID]?.log, "")
        XCTAssertEqual(store.liveLog, "")
        XCTAssertEqual(statusChanges, statusBeforeLogs, "Clearing logs must not trigger SessionStatusStore")
        XCTAssertEqual(parentChanges, 0)

        store.finishSession(id: sessionID, exitCode: 0)
        XCTAssertEqual(statusChanges, statusBeforeLogs + 1, "Finishing a session must notify SessionStatusStore once")
        XCTAssertFalse(status.isItemRunning(sessionID))
        XCTAssertEqual(status.runningSessionCount, 0)
        XCTAssertFalse(store.hasRunningSessions)
        XCTAssertEqual(store.appSessions[sessionID]?.exitCode, 0)
        XCTAssertEqual(parentChanges, 0)
    }

    func testForwardedMutationsOnParentNeverTriggerParentObjectWillChange() {
        let parent = ParentServiceHarness()
        var parentChanges = 0
        let cancellable = parent.objectWillChange.sink { _ in parentChanges += 1 }
        defer { cancellable.cancel() }

        let id = UUID()
        parent.appSessions[id] = RuntimeSessionRecord(
            id: id,
            title: "Forwarded",
            isRunning: true,
            startedAt: Date(),
            log: "boot\n"
        )
        parent.sessionOrder = [id]
        parent.activeLogFilterID = id
        parent.liveLog = "output\n"
        parent.consoleLog = "console\n"

        XCTAssertEqual(parentChanges, 0)
        XCTAssertTrue(parent.sessionLogStore.status.isItemRunning(id))
        XCTAssertEqual(parent.sessionLogStore.orderedSessions.map(\.id), [id])
    }

    func testDismissFinishedSessionGuardsRunningAndResetsActiveFilter() {
        let store = SessionLogStore()
        let id = UUID()
        store.startSession(id: id, title: "App")
        XCTAssertEqual(store.activeLogFilterID, id)

        // Cannot dismiss while still running.
        store.dismissFinishedSession(id)
        XCTAssertNotNil(store.appSessions[id])
        XCTAssertEqual(store.sessionOrder, [id])

        store.finishSession(id: id, exitCode: 0)
        store.dismissFinishedSession(id)
        XCTAssertNil(store.appSessions[id])
        XCTAssertTrue(store.sessionOrder.isEmpty)
        XCTAssertNil(store.activeLogFilterID)
    }

    func testSessionLogStoreMergesLiveDetectedRunningItemIDs() {
        let store = SessionLogStore()
        let steamID = UUID()
        let gameID = UUID()

        store.syncLiveRunningItemIDs([steamID])
        XCTAssertTrue(store.isItemRunning(steamID))
        XCTAssertEqual(store.runningSessionCount, 1)

        store.startSession(id: gameID, title: "Game")
        XCTAssertTrue(store.isItemRunning(steamID))
        XCTAssertTrue(store.isItemRunning(gameID))
        XCTAssertEqual(store.runningSessionCount, 2)

        store.syncLiveRunningItemIDs([])
        XCTAssertFalse(store.isItemRunning(steamID))
        XCTAssertTrue(store.isItemRunning(gameID))
        XCTAssertEqual(store.runningSessionCount, 1)
    }
}
