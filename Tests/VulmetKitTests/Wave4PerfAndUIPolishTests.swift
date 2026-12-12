import Combine
import Foundation
import XCTest
@testable import VulmetKit

final class Wave4PerfAndUIPolishTests: XCTestCase {
    // MARK: - 1. Version Formatting, Layer Badges & Graphics Stack Summary (P2-2)

    func testFormatEngineVersionPreventsDoublePrefix() {
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("wine-11.23"), "wine-11.23")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("  wine-11.23  "), "wine-11.23")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("Wine-10.0"), "Wine-10.0")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("wine 11.0"), "wine 11.0")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("WineCX 26.3"), "WineCX 26.3")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("v11.23"), "v11.23")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("V11.23"), "V11.23")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("11.23"), "v11.23")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("26.3.0"), "v26.3.0")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("runtime-v4.9.0"), "runtime-v4.9.0")
        XCTAssertEqual(DoctorPresentation.formatEngineVersion("   "), "")
    }

    func testFormatLayerVersionBadgeReplacesRawLocalImportStems() {
        XCTAssertEqual(
            DoctorPresentation.formatLayerVersionBadge("AccelVK-macos-x86_64", zhLocale: true),
            "本地导入"
        )
        XCTAssertEqual(
            DoctorPresentation.formatLayerVersionBadge("AccelVK-macos-x86_64", zhLocale: false),
            "Local Import"
        )
        XCTAssertEqual(
            DoctorPresentation.formatLayerVersionBadge("vkd3d-darwin-arm64", zhLocale: true),
            "本地导入"
        )
        // Semantic versions must be preserved even alongside platform tokens.
        XCTAssertEqual(
            DoctorPresentation.formatLayerVersionBadge("AccelVK-macos-x86_64-v1.4.2", zhLocale: true),
            "AccelVK-macos-x86_64-v1.4.2"
        )
        XCTAssertEqual(
            DoctorPresentation.formatLayerVersionBadge("v2.14.1", zhLocale: false),
            "v2.14.1"
        )
        XCTAssertNil(DoctorPresentation.formatLayerVersionBadge("   ", zhLocale: true))
        XCTAssertNil(DoctorPresentation.formatLayerVersionBadge(nil, zhLocale: false))
    }

    func testGraphicsStackSummarySeparatesAccelVKFromOptionalD3DMetal() {
        let ready = DoctorPresentation.graphicsStackSummary(
            accelVKInstalled: true,
            accelVKStackComplete: true,
            accelVKVersion: "AccelVK-macos-x86_64",
            d3dMetalInstalled: false,
            d3dMetalVersion: nil,
            airconvVersion: nil
        )
        XCTAssertTrue(ready.accelVKReady)
        XCTAssertEqual(ready.zhAccelVKStatus, "AccelVK (RADV) 已就绪")
        XCTAssertEqual(ready.enAccelVKStatus, "AccelVK (RADV) Ready")
        XCTAssertEqual(ready.zhAccelVKVersionBadge, "本地导入")
        XCTAssertEqual(ready.enAccelVKVersionBadge, "Local Import")
        XCTAssertFalse(ready.d3dMetalInstalled)
        XCTAssertTrue(ready.zhD3DMetalStatus.contains("D3DMetal-x86"))
        XCTAssertTrue(ready.zhD3DMetalStatus.contains("未安装"))
        XCTAssertTrue(ready.enD3DMetalStatus.contains("D3DMetal-x86"))

        let withD3DMetal = DoctorPresentation.graphicsStackSummary(
            accelVKInstalled: true,
            accelVKStackComplete: true,
            accelVKVersion: "v1.5.0",
            d3dMetalInstalled: true,
            d3dMetalVersion: "3.0",
            airconvVersion: 137
        )
        XCTAssertTrue(withD3DMetal.d3dMetalInstalled)
        XCTAssertEqual(withD3DMetal.zhAccelVKVersionBadge, "v1.5.0")
        XCTAssertEqual(withD3DMetal.zhD3DMetalStatus, "D3DMetal-x86 3.0 · AIRCONV v137")
        XCTAssertTrue(withD3DMetal.zhD3DMetalStatus.contains("137"))
    }

    // MARK: - 2. OnboardingState Cold-Start Short-Circuit (P0-6)

    private final class ProbeCountingFileManager: FileManager {
        private let lock = NSLock()
        private var _executableChecks = 0
        var executableChecks: Int {
            lock.lock()
            defer { lock.unlock() }
            return _executableChecks
        }

        override func isExecutableFile(atPath path: String) -> Bool {
            lock.lock()
            _executableChecks += 1
            lock.unlock()
            return false
        }
    }

    func testOnboardingDeriveForColdStartShortCircuitsBeforeDiskProbes() {
        let candidates = [
            OnboardingEngineCandidate(
                name: "Wine A",
                wineRoot: "/nonexistent/wine-a",
                runner: "/nonexistent/wine-a/bin/wine",
                flavor: .winecx
            ),
            OnboardingEngineCandidate(
                name: "Wine B",
                wineRoot: "/nonexistent/wine-b",
                runner: "/nonexistent/wine-b/bin/wine64",
                flavor: .gcenx
            ),
        ]

        // 1) Cached snapshot short-circuits with 0 disk checks
        let fmSnapshot = ProbeCountingFileManager()
        let snapshotState = OnboardingState.deriveForColdStart(
            loading: false,
            engines: candidates,
            containerCount: 0,
            hasCachedSnapshot: true,
            libraryItemCount: 0,
            hasLocalContainersOnDisk: false,
            fileManager: fmSnapshot
        )
        XCTAssertEqual(snapshotState, .ready)
        XCTAssertEqual(fmSnapshot.executableChecks, 0)

        // 2) Existing library items short-circuit with 0 disk checks
        let fmLibrary = ProbeCountingFileManager()
        let libraryState = OnboardingState.deriveForColdStart(
            loading: false,
            engines: candidates,
            containerCount: 0,
            hasCachedSnapshot: false,
            libraryItemCount: 2,
            hasLocalContainersOnDisk: false,
            fileManager: fmLibrary
        )
        XCTAssertEqual(libraryState, .ready)
        XCTAssertEqual(fmLibrary.executableChecks, 0)

        // 3) Loading state short-circuits with 0 disk checks
        let fmLoading = ProbeCountingFileManager()
        let loadingState = OnboardingState.deriveForColdStart(
            loading: true,
            engines: candidates,
            containerCount: 0,
            hasCachedSnapshot: false,
            libraryItemCount: 0,
            hasLocalContainersOnDisk: false,
            fileManager: fmLoading
        )
        XCTAssertEqual(loadingState, .loading)
        XCTAssertEqual(fmLoading.executableChecks, 0)

        // 4) Failure state short-circuits with 0 disk checks
        let fmFailure = ProbeCountingFileManager()
        let failureState = OnboardingState.deriveForColdStart(
            loading: false,
            engines: candidates,
            containerCount: 0,
            hasCachedSnapshot: false,
            libraryItemCount: 0,
            hasLocalContainersOnDisk: false,
            failure: "network timeout",
            fileManager: fmFailure
        )
        XCTAssertEqual(failureState, .failed("network timeout"))
        XCTAssertEqual(fmFailure.executableChecks, 0)

        // 5) Genuine cold start with no snapshot/containers/items actually probes disk
        let fmCold = ProbeCountingFileManager()
        let coldState = OnboardingState.deriveForColdStart(
            loading: false,
            engines: candidates,
            containerCount: 0,
            hasCachedSnapshot: false,
            libraryItemCount: 0,
            hasLocalContainersOnDisk: false,
            fileManager: fmCold
        )
        XCTAssertEqual(coldState, .needsEngine)
        XCTAssertGreaterThan(fmCold.executableChecks, 0)
    }

    // MARK: - 3. LibraryArtworkPolicy Bulk Deletion Cleanup & coverRevision (P1-5)

    func testLibraryArtworkPolicyBulkDeleteCleansIconsAndCoversSafely() {
        let base = URL(fileURLWithPath: "/tmp/vulmet-support-test", isDirectory: true)
        let iconsDir = base.appendingPathComponent("Icons", isDirectory: true)
        let coversDir = base.appendingPathComponent("Covers", isDirectory: true)

        let idA = UUID()
        let idB = UUID()
        let idKeep = UUID()

        let managedIconA = iconsDir.appendingPathComponent("\(idA.uuidString).png").path
        let managedCoverA = coversDir.appendingPathComponent("custom-\(idA.uuidString).jpg").path
        // Sibling prefix "/IconsExtra/..." must NOT be treated as managed inside "/Icons/".
        let externalIconB = base.appendingPathComponent("IconsExtra/user-icon.png").path
        let externalCoverB = "/Users/someone/Pictures/wallpaper.png"
        let keepIcon = iconsDir.appendingPathComponent("\(idKeep.uuidString).png").path
        let keepCover = coversDir.appendingPathComponent("custom-\(idKeep.uuidString).png").path

        let items = [
            LibraryItemArtworkRecord(id: idA, iconPath: managedIconA, customCoverPath: managedCoverA),
            LibraryItemArtworkRecord(id: idB, iconPath: externalIconB, customCoverPath: externalCoverB),
            LibraryItemArtworkRecord(id: idKeep, iconPath: keepIcon, customCoverPath: keepCover),
        ]

        let plan = LibraryArtworkPolicy.deletionCleanupPlan(
            items: items,
            deletingIDs: [idA, idB],
            iconsDirectory: iconsDir,
            coversDirectory: coversDir
        )

        XCTAssertEqual(Set(plan.managedFilesToRemove), Set([managedIconA, managedCoverA]))
        XCTAssertEqual(
            Set(plan.cachePathsToInvalidate),
            Set([managedIconA, managedCoverA, externalIconB, externalCoverB])
        )
        XCTAssertTrue(plan.shouldBumpRevision)
        XCTAssertFalse(plan.managedFilesToRemove.contains(keepIcon))
        XCTAssertFalse(plan.managedFilesToRemove.contains(keepCover))
    }

    func testLibraryArtworkPolicyCoverRevisionAndZeroIOCandidatePath() {
        // Same-path overwrite with forceRefresh bumps revision and invalidates the path.
        let overwrite = LibraryArtworkPolicy.nextCoverRevision(
            current: 4,
            oldPath: "/tmp/Covers/custom-1.png",
            newPath: "/tmp/Covers/custom-1.png",
            forceRefresh: true
        )
        XCTAssertTrue(overwrite.didChange)
        XCTAssertEqual(overwrite.nextRevision, 5)
        XCTAssertEqual(overwrite.invalidatedPaths, ["/tmp/Covers/custom-1.png"])

        // No-op when path unchanged and forceRefresh == false.
        let noop = LibraryArtworkPolicy.nextCoverRevision(
            current: 5,
            oldPath: "/tmp/Covers/custom-1.png",
            newPath: "/tmp/Covers/custom-1.png",
            forceRefresh: false
        )
        XCTAssertFalse(noop.didChange)
        XCTAssertEqual(noop.nextRevision, 5)
        XCTAssertTrue(noop.invalidatedPaths.isEmpty)

        // Clearing custom cover bumps revision and invalidates previous path.
        let cleared = LibraryArtworkPolicy.nextCoverRevision(
            current: 5,
            oldPath: "/tmp/Covers/custom-1.png",
            newPath: "",
            forceRefresh: true
        )
        XCTAssertTrue(cleared.didChange)
        XCTAssertEqual(cleared.nextRevision, 6)
        XCTAssertEqual(cleared.invalidatedPaths, ["/tmp/Covers/custom-1.png"])

        // Pure zero-I/O candidate cover path resolution.
        let coversDir = URL(fileURLWithPath: "/nonexistent/covers", isDirectory: true)
        XCTAssertEqual(
            LibraryArtworkPolicy.candidateCoverPath(
                customCoverPath: "/custom/art.webp",
                steamAppID: "570",
                coversDirectory: coversDir
            ),
            "/custom/art.webp"
        )
        XCTAssertEqual(
            LibraryArtworkPolicy.candidateCoverPath(
                customCoverPath: "",
                steamAppID: "570",
                coversDirectory: coversDir
            ),
            "/nonexistent/covers/steam-570.jpg"
        )
        XCTAssertNil(
            LibraryArtworkPolicy.candidateCoverPath(
                customCoverPath: "",
                steamAppID: "",
                coversDirectory: coversDir
            )
        )
    }

    // MARK: - 4. AsyncGenerationTracker (P1-4)

    func testAsyncGenerationTrackerRejectsStaleOutOfOrderCompletions() {
        enum TestDomain: Hashable, Sendable { case doctor, audio, steamScan }

        var tracker = AsyncGenerationTracker<TestDomain>()
        let d1 = tracker.begin(.doctor)
        let a1 = tracker.begin(.audio)
        XCTAssertTrue(tracker.isLatest(d1, for: .doctor))
        XCTAssertTrue(tracker.isLatest(a1, for: .audio))

        // Starting a newer audio refresh invalidates a1 without affecting doctor d1.
        let a2 = tracker.begin(.audio)
        XCTAssertGreaterThan(a2, a1)
        XCTAssertFalse(tracker.isLatest(a1, for: .audio))
        XCTAssertTrue(tracker.isLatest(a2, for: .audio))
        XCTAssertTrue(tracker.isLatest(d1, for: .doctor))

        // Explicit invalidate rejects in-flight token.
        let invalidated = tracker.invalidate(.audio)
        XCTAssertGreaterThan(invalidated, a2)
        XCTAssertFalse(tracker.isLatest(a2, for: .audio))
    }

    // MARK: - 5. Idle Polling Negative Cache, HUD Policy & Backoff (P1-2)

    func testProcessPIDNegativeCacheHandlesSteadyStatePIDReuseExecvePruneAndCap() {
        var cache = ProcessPIDNegativeCache(maxEntries: 16)
        let finder = ProcessIncarnationKey(pid: 101, startTimeSec: 1700000000, startTimeUsec: 123, comm: "Finder")
        XCTAssertFalse(cache.contains(finder))

        cache.insert(finder)
        XCTAssertTrue(cache.contains(finder))

        // PID reuse (different start time) invalidates cache hit.
        let reusedPID = ProcessIncarnationKey(pid: 101, startTimeSec: 1700000099, startTimeUsec: 456, comm: "Finder")
        XCTAssertFalse(cache.contains(reusedPID))

        // execve (same PID + start time, different comm) invalidates cache hit.
        let execved = ProcessIncarnationKey(pid: 101, startTimeSec: 1700000000, startTimeUsec: 123, comm: "wine64-preloader")
        XCTAssertFalse(cache.contains(execved))

        // Pruning drops exited PIDs while retaining live ones.
        let dock = ProcessIncarnationKey(pid: 102, startTimeSec: 1700000001, startTimeUsec: 10, comm: "Dock")
        cache.insert(dock)
        cache.prune(retaining: [102])
        XCTAssertFalse(cache.contains(finder))
        XCTAssertTrue(cache.contains(dock))

        // Capacity cap evicts oldest entries.
        for pid in Int32(200)..<Int32(230) {
            cache.insert(ProcessIncarnationKey(pid: pid, startTimeSec: 1700000000, startTimeUsec: pid, comm: "host"))
        }
        XCTAssertLessThanOrEqual(cache.count, 16)
    }

    func testScanProcessIncarnationsCachesHostSkipsWineAndTransientFailures() {
        var cache = ProcessPIDNegativeCache(maxEntries: 64)
        var inspectedCountByPID: [Int32: Int] = [:]

        let hostKey = ProcessIncarnationKey(pid: 500, startTimeSec: 1000, startTimeUsec: 1, comm: "Safari")
        let wineKey = ProcessIncarnationKey(pid: 501, startTimeSec: 1000, startTimeUsec: 2, comm: "wine64-preloader")
        let transientKey = ProcessIncarnationKey(pid: 502, startTimeSec: 1000, startTimeUsec: 3, comm: "helper")

        let inspector: (ProcessIncarnationKey) -> ProcessInspectionOutcome = { key in
            inspectedCountByPID[key.pid, default: 0] += 1
            switch key.pid {
            case 500:
                return .record(RawProcessRecord(
                    pid: 500,
                    executablePath: "/Applications/Safari.app/Contents/MacOS/Safari",
                    arguments: ["Safari"],
                    environment: ["HOME": "/Users/test"],
                    startTime: Date(timeIntervalSince1970: 1000)
                ))
            case 501:
                return .record(RawProcessRecord(
                    pid: 501,
                    executablePath: "/opt/wine/bin/wine64-preloader",
                    arguments: ["C:\\Program Files\\Game\\game.exe"],
                    environment: ["WINEPREFIX": "/tmp/prefix"],
                    startTime: Date(timeIntervalSince1970: 1000)
                ))
            default:
                return .transientFailure
            }
        }

        // First scan inspects all three processes.
        let pass1 = ContainerProcessMonitor.scanProcessIncarnations(
            [hostKey, wineKey, transientKey],
            cache: &cache,
            inspect: inspector
        )
        XCTAssertEqual(pass1.map(\.pid), [501])
        XCTAssertEqual(inspectedCountByPID[500], 1)
        XCTAssertEqual(inspectedCountByPID[501], 1)
        XCTAssertEqual(inspectedCountByPID[502], 1)

        // Second scan skips cached non-Wine host PID 500, but still inspects Wine PID 501 and transient PID 502.
        let pass2 = ContainerProcessMonitor.scanProcessIncarnations(
            [hostKey, wineKey, transientKey],
            cache: &cache,
            inspect: inspector
        )
        XCTAssertEqual(pass2.map(\.pid), [501])
        XCTAssertEqual(inspectedCountByPID[500], 1)
        XCTAssertEqual(inspectedCountByPID[501], 2)
        XCTAssertEqual(inspectedCountByPID[502], 2)

        // If PID 500 execve's into another binary, it must be re-inspected.
        let hostExecved = ProcessIncarnationKey(pid: 500, startTimeSec: 1000, startTimeUsec: 1, comm: "wine")
        _ = ContainerProcessMonitor.scanProcessIncarnations(
            [hostExecved],
            cache: &cache,
            inspect: inspector
        )
        XCTAssertEqual(inspectedCountByPID[500], 2)
    }

    func testHUDTargetKeyDeduplicationAndZeroIdleTrackingPolicy() {
        let a = HUDSessionTargetKey(pid: 42, prefixPath: "/tmp/Prefix///", executableName: " game.exe ")
        let b = HUDSessionTargetKey(pid: 42, prefixPath: " /tmp/Prefix ", executableName: "game.exe")
        let c = HUDSessionTargetKey(pid: 43, prefixPath: "/tmp/Prefix", executableName: "game.exe")
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)

        XCTAssertFalse(HUDTrackingPolicy.shouldRunWindowTracking(activeSessionCount: 0, effectiveMode: .fullCard))
        XCTAssertFalse(HUDTrackingPolicy.shouldRunWindowTracking(activeSessionCount: 1, effectiveMode: .off))
        XCTAssertTrue(HUDTrackingPolicy.shouldRunWindowTracking(activeSessionCount: 1, effectiveMode: .minimalFPS))
    }

    func testLiveProcessPollingBackoffProgressionAndImmediateReset() {
        var backoff = LiveProcessPollingBackoff(
            activeIntervalSeconds: 2.0,
            idleScheduleSeconds: [5.0, 10.0, 15.0]
        )
        XCTAssertEqual(backoff.currentIntervalSeconds, 2.0)

        XCTAssertEqual(backoff.recordPoll(hasActivity: false), 5.0)
        XCTAssertEqual(backoff.recordPoll(hasActivity: false), 10.0)
        XCTAssertEqual(backoff.recordPoll(hasActivity: false), 15.0)
        // Clamped at max idle interval.
        XCTAssertEqual(backoff.recordPoll(hasActivity: false), 15.0)

        // Any observed activity immediately restores active 2s cadence.
        XCTAssertEqual(backoff.recordPoll(hasActivity: true), 2.0)
        XCTAssertEqual(backoff.consecutiveIdlePolls, 0)

        // Manual resetToActive restores active cadence from deep idle.
        _ = backoff.recordPoll(hasActivity: false)
        _ = backoff.recordPoll(hasActivity: false)
        XCTAssertEqual(backoff.currentIntervalSeconds, 10.0)
        backoff.resetToActive()
        XCTAssertEqual(backoff.currentIntervalSeconds, 2.0)
    }

    // MARK: - 6. OperationCenter Coalesced Broadcasting (P2-3)

    @MainActor
    func testOperationCenterCoalescesUpdatesAndSkipsNoOpBroadcasts() {
        let center = OperationCenter()
        var emitCount = 0
        let cancellable = center.objectWillChange.sink { _ in
            emitCount += 1
        }
        defer { cancellable.cancel() }

        let id = center.start(kind: .engineInstall, title: "Download Wine", phase: "Init")
        XCTAssertEqual(emitCount, 1)

        // Multi-field update emits exactly once.
        center.update(id: id, phase: "Downloading", detail: "10%", progress: 0.1)
        XCTAssertEqual(emitCount, 2)

        // Identical update does not re-broadcast.
        center.update(id: id, phase: "Downloading", detail: "10%", progress: 0.1)
        XCTAssertEqual(emitCount, 2)

        // Regressing progress with same phase/detail is clamped and skipped.
        center.update(id: id, phase: "Downloading", detail: "10%", progress: 0.05)
        XCTAssertEqual(emitCount, 2)
    }
}
