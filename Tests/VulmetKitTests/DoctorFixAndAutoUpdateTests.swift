import Combine
import CryptoKit
import Foundation
import XCTest
@testable import VulmetKit

final class DoctorFixAndAutoUpdateTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-track-ab-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Track A: RouteActivityController Anti-Self-Excitation

    @MainActor
    func testRouteActivityControllerDoesNotReplayOnSubscribeAndEmitsOnlyOnTransitions() {
        let controller = RouteActivityController(isActive: true)
        var received: [Bool] = []

        // Subscribing to `transitions` must NEVER synchronously replay current `isActive == true`.
        let c1 = controller.transitions.sink { received.append($0) }
        XCTAssertTrue(received.isEmpty, "Subscribing to RouteActivityController.transitions must not replay current state")

        // Re-subscribing (simulating SwiftUI body re-evaluation) must also emit zero events.
        let c2 = controller.transitions.sink { received.append($0) }
        XCTAssertTrue(received.isEmpty)

        // Setting the same active state must be a no-op.
        XCTAssertFalse(controller.setActive(true))
        XCTAssertTrue(received.isEmpty)

        // Real transition true -> false emits once per active subscriber.
        c2.cancel()
        XCTAssertTrue(controller.setActive(false))
        XCTAssertEqual(received, [false])
        XCTAssertFalse(controller.isActive)

        // Redundant false -> false must be a no-op.
        XCTAssertFalse(controller.setActive(false))
        XCTAssertEqual(received, [false])

        // Real transition false -> true emits once.
        XCTAssertTrue(controller.setActive(true))
        XCTAssertEqual(received, [false, true])
        XCTAssertTrue(controller.isActive)
        c1.cancel()
    }

    // MARK: - Track A: PrefixAudioHealth Equality-Guarded Idempotency

    func testPrefixAudioHealthUpdatePolicySkipsUnchangedWrites() {
        var current: PrefixAudioHealth? = nil

        // nil -> nil must NOT trigger state change (prevents empty-prefix invalidation loop).
        XCTAssertFalse(PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &current, next: nil))
        XCTAssertNil(current)

        let healthy = PrefixAudioHealth(
            prefixPath: "/tmp/p1",
            driverSetting: "coreaudio",
            hasDisabledOrInvalidDriver: false,
            brokenNativeAudioOverrides: []
        )
        XCTAssertTrue(PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &current, next: healthy))
        XCTAssertEqual(current, healthy)

        // Identical value must NOT re-publish.
        let identical = PrefixAudioHealth(
            prefixPath: "/tmp/p1",
            driverSetting: "coreaudio",
            hasDisabledOrInvalidDriver: false,
            brokenNativeAudioOverrides: []
        )
        XCTAssertFalse(PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &current, next: identical))

        // Distinct health status must publish.
        let broken = PrefixAudioHealth(
            prefixPath: "/tmp/p1",
            driverSetting: "disabled",
            hasDisabledOrInvalidDriver: true,
            brokenNativeAudioOverrides: ["xaudio2_7"]
        )
        XCTAssertTrue(PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &current, next: broken))
        XCTAssertEqual(current, broken)

        // Clearing non-nil -> nil publishes once, then becomes idempotent.
        XCTAssertTrue(PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &current, next: nil))
        XCTAssertNil(current)
        XCTAssertFalse(PrefixAudioHealthUpdatePolicy.applyIfChanged(current: &current, next: nil))
    }

    // MARK: - Track B: Non-Caching GitHub Acceleration & No-Cache Policy

    func testDownloadSourceResolverRemovesJsDelivrAndEnforcesNoCachePolicy() {
        for prefix in DownloadSourceResolver.githubMirrorPrefixes {
            XCTAssertFalse(prefix.contains("jsdelivr"), "Edge-cached cdn.jsdelivr.net must not be present")
            XCTAssertTrue(prefix.hasPrefix("https://"))
            XCTAssertTrue(prefix.hasSuffix("/"))
        }
        XCTAssertEqual(
            DownloadSourceResolver.githubMirrorPrefixes,
            [
                "https://gh-proxy.org/",
                "https://cdn.gh-proxy.com/",
                "https://v6.gh-proxy.com/",
            ]
        )

        let rawURL = URL(string: "https://raw.githubusercontent.com/Tesget512/Vulmet/main/Package.swift")!
        let validHash = String(repeating: "a", count: 64)
        let rawCandidates = DownloadSourceResolver.candidateURLs(
            for: rawURL,
            expectedSha256: validHash,
            preferMirrorsFirst: true
        )
        XCTAssertFalse(rawCandidates.contains(where: { $0.url.absoluteString.contains("jsdelivr") }))
        XCTAssertEqual(rawCandidates.last?.url, rawURL)
        XCTAssertEqual(rawCandidates.last?.isMirror, false)

        let apiURL = AppUpdateChecker.apiURL
        let apiCandidates = DownloadSourceResolver.metadataCandidateURLs(for: apiURL, preferOfficialFirst: true)
        XCTAssertEqual(apiCandidates.first?.url, apiURL)
        XCTAssertEqual(apiCandidates.first?.isMirror, false)
        XCTAssertEqual(apiCandidates.count, DownloadSourceResolver.githubMirrorPrefixes.count + 1)
        XCTAssertTrue(apiCandidates.dropFirst().allSatisfy { $0.isMirror && $0.url.absoluteString.hasSuffix(apiURL.absoluteString) })
        XCTAssertFalse(apiCandidates.contains(where: { $0.url.absoluteString.contains("jsdelivr") }))

        // Explicit no-cache URLRequest & URLSessionConfiguration policy.
        let req = DownloadSourceResolver.makeNoCacheURLRequest(
            url: apiURL,
            timeout: 12,
            additionalHeaders: ["Accept": "application/vnd.github+json"]
        )
        XCTAssertEqual(req.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertTrue((req.value(forHTTPHeaderField: "Cache-Control") ?? "").contains("no-cache"))
        XCTAssertEqual(req.value(forHTTPHeaderField: "Pragma"), "no-cache")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(req.timeoutInterval, 12)

        let cfg = URLSessionConfiguration.ephemeral
        DownloadSourceResolver.applyNoCachePolicy(to: cfg)
        XCTAssertEqual(cfg.requestCachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertNil(cfg.urlCache)
    }

    func testFailoverDiscardsMismatchedSha256AndSucceedsOnNextCandidate() throws {
        let tmp = try makeTempDir("failover")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let goodData = Data("authentic-vulmet-release-zip-bytes".utf8)
        let badData = Data("corrupted-mirror-payload".utf8)
        let expectedSha = SHA256.hash(data: goodData).map { String(format: "%02x", $0) }.joined()

        let url = URL(string: "https://github.com/Tesget512/Vulmet/releases/download/v0.2.1/Vulmet-v0.2.1-macos-x86_64.zip")!
        let candidates = DownloadSourceResolver.candidateURLs(
            for: url,
            expectedSha256: expectedSha,
            preferMirrorsFirst: true
        )
        XCTAssertGreaterThanOrEqual(candidates.count, 2)

        let destURL = tmp.appendingPathComponent("Vulmet-v0.2.1-macos-x86_64.zip")
        var succeededCandidate: DownloadSourceCandidate?
        for (idx, candidate) in candidates.enumerated() {
            let staged = tmp.appendingPathComponent("attempt-\(idx).tmp")
            let payload = idx == 0 ? badData : goodData
            try payload.write(to: staged)
            do {
                let verified = try DownloadSourceResolver.verifyFileSHA256(
                    at: staged,
                    expectedHex: expectedSha,
                    removeOnMismatch: true
                )
                XCTAssertEqual(verified, expectedSha)
                try DownloadSourceResolver.atomicReplaceFile(at: destURL, with: staged)
                succeededCandidate = candidate
                break
            } catch DownloadChecksumError.mismatch {
                XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
                continue
            }
        }
        XCTAssertEqual(succeededCandidate, candidates[1])
        XCTAssertEqual(try Data(contentsOf: destURL), goodData)
    }

    // MARK: - Track B: AppUpdateChecker Version Precedence, Auto-Check Throttle & Asset Matching

    func testCurrentAppVersionPrefersShortVersionOverFourSegmentBundleVersion() {
        let info: [String: Any] = [
            "CFBundleShortVersionString": "0.2.0",
            "CFBundleVersion": "0.2.0.97",
            "VulmetBuildVersion": "0.2.0-preview-abc1234",
        ]
        XCTAssertEqual(AppUpdateChecker.currentAppVersion(infoDictionary: info), "0.2.0")

        let fallbackToBuild: [String: Any] = [
            "CFBundleShortVersionString": "",
            "VulmetBuildVersion": "0.2.1",
            "CFBundleVersion": "0.2.1.102",
        ]
        XCTAssertEqual(AppUpdateChecker.currentAppVersion(infoDictionary: fallbackToBuild), "0.2.1")
    }

    func testAutomaticUpdateCheckDefaultsAnd24HourThrottling() throws {
        let suiteName = "org.vulmet.tests.autoupdate.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Keys must be dot-free for SwiftUI @AppStorage safety.
        XCTAssertFalse(VulmetDefaults.Keys.autoCheckUpdates.contains("."))
        XCTAssertFalse(VulmetDefaults.Keys.lastUpdateCheckAt.contains("."))
        XCTAssertEqual(VulmetDefaults.Keys.autoCheckUpdates, "vulmetAutoCheckUpdates")
        XCTAssertEqual(VulmetDefaults.Keys.lastUpdateCheckAt, "vulmetLastUpdateCheckAt")

        // Enabled by default when unset, and never checked yet -> should check.
        XCTAssertTrue(AppUpdateChecker.isAutoCheckEnabled(in: defaults))
        XCTAssertNil(AppUpdateChecker.lastCheckDate(in: defaults))
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(AppUpdateChecker.shouldPerformAutomaticCheck(
            autoCheckEnabled: AppUpdateChecker.isAutoCheckEnabled(in: defaults),
            lastCheckedAt: AppUpdateChecker.lastCheckDate(in: defaults),
            now: t0
        ))

        // After recording check at t0, throttled for < 24h and allowed at >= 24h.
        AppUpdateChecker.recordLastCheckDate(t0, in: defaults)
        let stored = try XCTUnwrap(AppUpdateChecker.lastCheckDate(in: defaults))
        XCTAssertEqual(stored.timeIntervalSince1970, t0.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertFalse(AppUpdateChecker.shouldPerformAutomaticCheck(
            autoCheckEnabled: true,
            lastCheckedAt: stored,
            now: t0.addingTimeInterval(23 * 3600)
        ))
        XCTAssertTrue(AppUpdateChecker.shouldPerformAutomaticCheck(
            autoCheckEnabled: true,
            lastCheckedAt: stored,
            now: t0.addingTimeInterval(24 * 3600)
        ))

        // Explicitly disabling auto-check suppresses check regardless of elapsed time.
        defaults.set(false, forKey: VulmetDefaults.Keys.autoCheckUpdates)
        XCTAssertFalse(AppUpdateChecker.isAutoCheckEnabled(in: defaults))
        XCTAssertFalse(AppUpdateChecker.shouldPerformAutomaticCheck(
            autoCheckEnabled: false,
            lastCheckedAt: nil,
            now: t0.addingTimeInterval(48 * 3600)
        ))
    }

    func testUpdateEvaluatorMatchesZipAndSha256SidecarAssets() throws {
        let json = """
        [
          {
            "tag_name": "v0.3.0",
            "name": "Vulmet v0.3.0",
            "html_url": "https://github.com/Tesget512/Vulmet/releases/tag/v0.3.0",
            "published_at": "2026-12-15T00:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "Vulmet-v0.3.0-macos-x86_64.zip",
                "browser_download_url": "https://github.com/Tesget512/Vulmet/releases/download/v0.3.0/Vulmet-v0.3.0-macos-x86_64.zip",
                "size": 10655914
              },
              {
                "name": "Vulmet-v0.3.0-macos-x86_64.zip.sha256",
                "browser_download_url": "https://github.com/Tesget512/Vulmet/releases/download/v0.3.0/Vulmet-v0.3.0-macos-x86_64.zip.sha256",
                "size": 97
              }
            ]
          }
        ]
        """
        let releases = try AppUpdateChecker.parseReleasesJSON(Data(json.utf8))
        let status = AppUpdateChecker.evaluate(currentVersion: "0.2.0", releases: releases)
        guard case let .updateAvailable(_, latest, _, downloadURL, _, sha256URL, assetName, assetSize) = status else {
            XCTFail("Expected updateAvailable, got \(status)")
            return
        }
        XCTAssertEqual(latest, "v0.3.0")
        XCTAssertEqual(assetName, "Vulmet-v0.3.0-macos-x86_64.zip")
        XCTAssertEqual(assetSize, 10_655_914)
        XCTAssertEqual(downloadURL?.lastPathComponent, "Vulmet-v0.3.0-macos-x86_64.zip")
        XCTAssertEqual(sha256URL?.lastPathComponent, "Vulmet-v0.3.0-macos-x86_64.zip.sha256")
    }

    // MARK: - Track B: AppUpdateInstaller Bundle Validation & Atomic Replacement

    private func createMockAppBundle(
        in parentDir: URL,
        name: String = "Vulmet.app",
        bundleID: String = "org.vulmet.app",
        shortVersion: String = "0.3.0",
        createExecutable: Bool = true
    ) throws -> URL {
        let fm = FileManager.default
        let appURL = parentDir.appendingPathComponent(name, isDirectory: true)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": shortVersion,
            "CFBundleVersion": "\(shortVersion).100",
            "CFBundleExecutable": "Vulmet",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: appURL.appendingPathComponent("Contents/Info.plist"))

        if createExecutable {
            let execURL = macOSDir.appendingPathComponent("Vulmet")
            try Data("#!/bin/sh\necho \(shortVersion)\n".utf8).write(to: execURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
        }
        return appURL
    }

    func testAppUpdateInstallerValidatesBundleIDExecutableAndSignature() throws {
        let tmp = try makeTempDir("bundle-validate")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Empty dir throws missingAppBundle
        XCTAssertThrowsError(try AppUpdateInstaller.findSingleAppBundle(in: tmp)) { error in
            guard case AppUpdateInstallError.missingAppBundle = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }

        let validApp = try createMockAppBundle(in: tmp, shortVersion: "0.3.0")
        XCTAssertEqual(try AppUpdateInstaller.findSingleAppBundle(in: tmp).standardizedFileURL, validApp.standardizedFileURL)

        let validated = try AppUpdateInstaller.validateExtractedAppBundle(
            at: validApp,
            verifyCodeSignature: { _ in }
        )
        XCTAssertEqual(validated.bundleIdentifier, "org.vulmet.app")
        XCTAssertEqual(validated.shortVersion, "0.3.0")

        // Signature failure is rejected
        XCTAssertThrowsError(
            try AppUpdateInstaller.validateExtractedAppBundle(
                at: validApp,
                verifyCodeSignature: { _ in throw AppUpdateInstallError.codeSignatureInvalid("tampered") }
            )
        ) { error in
            guard case AppUpdateInstallError.codeSignatureInvalid = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }

        // Wrong bundle ID is rejected
        let wrongIDDir = tmp.appendingPathComponent("wrong-id", isDirectory: true)
        let wrongIDApp = try createMockAppBundle(in: wrongIDDir, bundleID: "com.evil.spoof")
        XCTAssertThrowsError(
            try AppUpdateInstaller.validateExtractedAppBundle(at: wrongIDApp, verifyCodeSignature: { _ in })
        ) { error in
            guard case AppUpdateInstallError.bundleIdentifierMismatch = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }

        // Missing executable is rejected
        let noExecDir = tmp.appendingPathComponent("no-exec", isDirectory: true)
        let noExecApp = try createMockAppBundle(in: noExecDir, createExecutable: false)
        XCTAssertThrowsError(
            try AppUpdateInstaller.validateExtractedAppBundle(at: noExecApp, verifyCodeSignature: { _ in })
        ) { error in
            guard case AppUpdateInstallError.missingExecutable = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }

        // Multiple .app bundles in one extraction directory are rejected
        _ = try createMockAppBundle(in: tmp, name: "VulmetExtra.app")
        XCTAssertThrowsError(try AppUpdateInstaller.findSingleAppBundle(in: tmp)) { error in
            guard case AppUpdateInstallError.ambiguousAppBundles = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    func testAtomicReplaceAppBundleReplacesInPlaceWithZeroLeftoverApp() throws {
        let tmp = try makeTempDir("atomic-replace")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let appsDir = tmp.appendingPathComponent("Applications", isDirectory: true)
        let stagingDir = tmp.appendingPathComponent("Staging", isDirectory: true)
        let oldApp = try createMockAppBundle(in: appsDir, shortVersion: "0.2.0")
        let newApp = try createMockAppBundle(in: stagingDir, shortVersion: "0.3.0")

        try AppUpdateInstaller.atomicReplaceAppBundle(at: oldApp, with: newApp)

        // Verify destination now has v0.3.0 and is the ONLY entry in Applications/
        let entries = try FileManager.default.contentsOfDirectory(atPath: appsDir.path)
        XCTAssertEqual(entries, ["Vulmet.app"])
        let info = try AppUpdateInstaller.validateExtractedAppBundle(at: oldApp, verifyCodeSignature: { _ in })
        XCTAssertEqual(info.shortVersion, "0.3.0")

        // Verify post-exit install script enforces strict codesign, lsregister, and cleanup.
        let script = AppUpdateInstaller.buildPostExitInstallScript(
            stagedAppURL: newApp,
            targetAppURL: oldApp,
            stagingRootURL: stagingDir,
            waitForPID: 12345
        )
        XCTAssertTrue(script.contains("codesign --verify --deep --strict"))
        XCTAssertTrue(script.contains("lsregister"))
        XCTAssertTrue(script.contains("rm -rf \"$INSTALL_STAGE\" \"$STAGING_ROOT\""))
        XCTAssertTrue(script.contains("/usr/bin/open \"$TARGET_APP\""))
    }
}
