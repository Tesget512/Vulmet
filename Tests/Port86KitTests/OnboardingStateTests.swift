import XCTest
@testable import Port86Kit

final class OnboardingStateTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-onboarding-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeExecutableBinary(at url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testLoadingTakesPrecedence() {
        XCTAssertEqual(
            OnboardingState.derive(
                loading: true,
                engineCount: 0,
                containerCount: 0
            ),
            .loading
        )
    }

    func testMissingEngineRequiresEngineStep() {
        XCTAssertEqual(
            OnboardingState.derive(
                loading: false,
                engineCount: 0,
                containerCount: 0
            ),
            .needsEngine
        )
        XCTAssertEqual(
            OnboardingState.derive(
                loading: false,
                engineCount: 0,
                containerCount: 1
            ),
            .needsEngine
        )
    }

    func testMissingContainerRequiresContainerStep() {
        XCTAssertEqual(
            OnboardingState.derive(
                loading: false,
                engineCount: 1,
                containerCount: 0
            ),
            .needsContainer
        )
    }

    func testReadyWhenCoreResourcesExist() {
        XCTAssertEqual(
            OnboardingState.derive(
                loading: false,
                engineCount: 1,
                containerCount: 1
            ),
            .ready
        )
    }

    func testFailureIsRecoverableAndVisible() {
        XCTAssertEqual(
            OnboardingState.derive(
                loading: false,
                engineCount: 0,
                containerCount: 0,
                failure: "gptk-x86 missing"
            ),
            .failed("gptk-x86 missing")
        )
    }

    func testReadOnlyCrossOverAloneStillRequiresStandaloneEngineStep() throws {
        let tmp = try makeTempDir("crossover-only")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let cxWineRoot = tmp.appendingPathComponent("CrossOver.app/Contents/SharedSupport/CrossOver", isDirectory: true)
        let cxRunner = cxWineRoot.appendingPathComponent("bin/wine")
        try makeExecutableBinary(at: cxRunner)

        let cxCandidate = OnboardingEngineCandidate(
            name: "CrossOver 26.3",
            wineRoot: cxWineRoot.path,
            runner: cxRunner.path,
            flavor: .crossoverReadOnly,
            isReadOnly: true,
            isDefault: true
        )

        let state = OnboardingState.deriveForColdStart(
            loading: false,
            engines: [cxCandidate],
            containerCount: 0,
            hasCachedSnapshot: false,
            libraryItemCount: 0,
            hasLocalContainersOnDisk: false
        )
        XCTAssertEqual(state, .needsEngine)

        let preflight = WineEngineReadiness.validateForWinebootInit(
            selectedEngine: cxCandidate,
            availableEngines: [cxCandidate]
        )
        XCTAssertFalse(preflight.isReady)
        if case let .incompatibleEngine(reasonZH, reasonEN) = preflight {
            XCTAssertTrue(reasonZH.contains("CrossOver"))
            XCTAssertTrue(reasonEN.contains("CrossOver"))
        } else {
            XCTFail("Expected incompatibleEngine for read-only CrossOver bundle, got \(preflight)")
        }
    }

    func testPrepareDefaultContainerWithoutUsableEngineNeverRunsWineboot() throws {
        let tmp = try makeTempDir("missing-engine")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Non-existent runner should also be rejected cleanly.
        let brokenEngine = OnboardingEngineCandidate(
            name: "Broken Wine",
            wineRoot: tmp.appendingPathComponent("missing-engine").path,
            runner: tmp.appendingPathComponent("missing-engine/bin/wine").path,
            flavor: .winecx
        )

        let manualAction = WineEngineReadiness.planDefaultContainerPreparation(
            availableEngines: [brokenEngine],
            savedDefault: nil,
            autoDownloadEngineIfMissing: false
        )
        if case let .requireUserAction(reasonZH, reasonEN) = manualAction {
            XCTAssertFalse(reasonZH.isEmpty)
            XCTAssertFalse(reasonEN.isEmpty)
        } else {
            XCTFail("Expected requireUserAction without a usable Wine binary, got \(manualAction)")
        }

        let chainedAction = WineEngineReadiness.planDefaultContainerPreparation(
            availableEngines: [],
            savedDefault: nil,
            autoDownloadEngineIfMissing: true
        )
        if case let .downloadEngineFirst(reasonZH, reasonEN) = chainedAction {
            XCTAssertFalse(reasonZH.isEmpty)
            XCTAssertFalse(reasonEN.isEmpty)
        } else {
            XCTFail("Expected downloadEngineFirst when auto-download is enabled, got \(chainedAction)")
        }

        let preflight = WineEngineReadiness.validateForWinebootInit(
            selectedEngine: brokenEngine,
            availableEngines: [brokenEngine]
        )
        XCTAssertFalse(preflight.isReady)
    }

    func testUsableLocalStandaloneEngineProceedsDirectlyToContainerStepAndWineboot() throws {
        let tmp = try makeTempDir("usable-engine")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let wineRoot = tmp.appendingPathComponent("WineCX/engine", isDirectory: true)
        let runner = wineRoot.appendingPathComponent("bin/wine")
        try makeExecutableBinary(at: runner)

        let winecx = OnboardingEngineCandidate(
            name: "WineCX 26.3",
            wineRoot: wineRoot.path,
            runner: runner.path,
            flavor: .winecx,
            isReadOnly: false,
            isDefault: true
        )

        let state = OnboardingState.deriveForColdStart(
            loading: false,
            engines: [winecx],
            containerCount: 0,
            hasCachedSnapshot: false,
            libraryItemCount: 0,
            hasLocalContainersOnDisk: false
        )
        XCTAssertEqual(state, .needsContainer)

        let preflight = WineEngineReadiness.validateForWinebootInit(
            selectedEngine: winecx,
            availableEngines: [winecx]
        )
        XCTAssertEqual(preflight, .ready(engine: winecx))

        let plan = WineEngineReadiness.planDefaultContainerPreparation(
            availableEngines: [winecx],
            savedDefault: nil,
            autoDownloadEngineIfMissing: true
        )
        XCTAssertEqual(plan, .runWineboot(engine: winecx))
    }

    func testOnboardingWineFamilySelectionAndLatestStableVersionBinding() {
        var state = OnboardingWineSelectionState()
        XCTAssertEqual(state.selectedFamily, .winecxFOSS)
        let fossOptions = OnboardingWineSelectionState.winecxFOSSOptions()
        XCTAssertFalse(fossOptions.isEmpty)
        XCTAssertEqual(
            state.selectedVersion(for: .winecxFOSS, options: fossOptions)?.id,
            WineEngineCatalog.recommendedWineCX.id
        )
        XCTAssertTrue(
            state.canTriggerDownloadAndPrepare(options: fossOptions, isFetchingList: false, isBusy: false)
        )

        // Switch to WineCX Rebased: prerelease listed first -> must default to latest stable
        state.selectFamily(.winecxRebased)
        XCTAssertFalse(
            state.canTriggerDownloadAndPrepare(options: [], isFetchingList: true, isBusy: false)
        )
        let rebasedReleases: [WineCXRebasedRelease] = [
            WineCXRebasedRelease(
                tagName: "runtime-v5.0.0-beta1",
                name: "Runtime v5.0.0 Beta 1",
                prerelease: true,
                publishedAt: "2026-12-09T00:00:00Z",
                body: nil,
                upstreamWineVersionHint: "11.20-rc1",
                expectedSha256: nil,
                assets: [
                    WineCXRebasedReleaseAsset(
                        name: "Libraries.tar.gz",
                        size: 320_000_000,
                        browserDownloadUrl: "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v5.0.0-beta1/Libraries.tar.gz"
                    ),
                ]
            ),
            WineCXRebasedRelease(
                tagName: "runtime-v4.9.0",
                name: "Runtime v4.9.0",
                prerelease: false,
                publishedAt: "2026-12-01T00:00:00Z",
                body: nil,
                upstreamWineVersionHint: "11.19",
                expectedSha256: nil,
                assets: [
                    WineCXRebasedReleaseAsset(
                        name: "Libraries.tar.gz",
                        size: 310_000_000,
                        browserDownloadUrl: "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/Libraries.tar.gz"
                    ),
                ]
            ),
        ]
        let rebasedOpts = OnboardingWineSelectionState.rebasedOptions(from: rebasedReleases)
        let chosenRebased = state.syncOptions(rebasedOpts, for: .winecxRebased)
        XCTAssertEqual(chosenRebased, "runtime-v4.9.0", "Must default to latest non-prerelease stable version")
        XCTAssertTrue(
            state.canTriggerDownloadAndPrepare(options: rebasedOpts, isFetchingList: false, isBusy: false)
        )

        // Explicit user choice of beta must persist across re-syncs
        state.selectVersion("runtime-v5.0.0-beta1", for: .winecxRebased)
        XCTAssertEqual(state.syncOptions(rebasedOpts, for: .winecxRebased), "runtime-v5.0.0-beta1")

        // Switch to Gcenx: all prereleases falls back cleanly to first item; stable preferred when present
        state.selectFamily(.gcenx)
        let gcenxInputs: [OnboardingGcenxReleaseInput] = [
            OnboardingGcenxReleaseInput(
                tagName: "wine-12.0-rc1",
                name: "Wine 12.0 RC1",
                prerelease: true,
                assetName: "wine-12.0-rc1-macos-x64.tar.xz",
                assetSize: 280_000_000
            ),
            OnboardingGcenxReleaseInput(
                tagName: "wine-11.18-staging",
                name: "Wine 11.18 Staging",
                prerelease: false,
                assetName: "wine-11.18-staging-macos-x64.tar.xz",
                assetSize: 275_000_000
            ),
        ]
        let gcenxOpts = OnboardingWineSelectionState.gcenxOptions(from: gcenxInputs)
        XCTAssertEqual(state.syncOptions(gcenxOpts, for: .gcenx), "wine-11.18-staging")
        XCTAssertTrue(
            state.canTriggerDownloadAndPrepare(options: gcenxOpts, isFetchingList: false, isBusy: false)
        )
        XCTAssertFalse(
            state.canTriggerDownloadAndPrepare(options: gcenxOpts, isFetchingList: false, isBusy: true)
        )

        // Switching back to WineCX Rebased keeps its bound version intact
        state.selectFamily(.winecxRebased)
        XCTAssertEqual(
            state.selectedVersion(for: .winecxRebased, options: rebasedOpts)?.tagName,
            "runtime-v5.0.0-beta1"
        )
    }
}
