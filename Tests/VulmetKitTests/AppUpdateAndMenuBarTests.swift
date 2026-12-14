import Foundation
import XCTest
@testable import VulmetKit

final class AppUpdateAndMenuBarTests: XCTestCase {
    func testAppVersionSemanticComparison() throws {
        let v010Preview = try XCTUnwrap(AppVersion(parsing: "v0.1.0-preview-5d426ab"))
        let v010Stable = try XCTUnwrap(AppVersion(parsing: "v0.1.0"))
        let v020 = try XCTUnwrap(AppVersion(parsing: "0.2.0"))
        let v100 = try XCTUnwrap(AppVersion(parsing: "v1.0.0"))

        XCTAssertTrue(v010Preview < v010Stable)
        XCTAssertTrue(v010Stable < v020)
        XCTAssertTrue(v020 < v100)
        XCTAssertFalse(v020 < v010Stable)
        XCTAssertNil(AppVersion(parsing: "not-a-version"))
    }

    func testUpdateCheckerDetectsNewReleaseSkipsDraftsAndSelectsAsset() throws {
        XCTAssertEqual(AppUpdateChecker.repository, "Tesget512/Vulmet")
        XCTAssertEqual(
            AppUpdateChecker.apiURL.absoluteString,
            "https://api.github.com/repos/Tesget512/Vulmet/releases?per_page=10"
        )
        XCTAssertEqual(
            AppUpdateChecker.releasesPageURL.absoluteString,
            "https://github.com/Tesget512/Vulmet/releases"
        )

        let json = """
        [
          {
            "tag_name": "v9.9.9",
            "html_url": "https://github.com/Tesget512/Vulmet/releases/tag/v9.9.9",
            "draft": true,
            "prerelease": false,
            "assets": []
          },
          {
            "tag_name": "v0.2.0",
            "name": "Vulmet v0.2.0",
            "html_url": "https://github.com/Tesget512/Vulmet/releases/tag/v0.2.0",
            "published_at": "2026-12-08T00:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "Vulmet-v0.2.0-macos-x86_64.zip",
                "browser_download_url": "https://github.com/Tesget512/Vulmet/releases/download/v0.2.0/Vulmet-v0.2.0-macos-x86_64.zip"
              }
            ]
          }
        ]
        """
        let releases = try AppUpdateChecker.parseReleasesJSON(Data(json.utf8))
        let status = AppUpdateChecker.evaluate(currentVersion: "v0.1.0-preview-5d426ab", releases: releases)
        guard case let .updateAvailable(_, latest, releaseURL, downloadURL, _, _, _, _) = status else {
            XCTFail("Expected updateAvailable, got \(status)")
            return
        }
        XCTAssertEqual(latest, "v0.2.0")
        XCTAssertEqual(releaseURL.absoluteString, "https://github.com/Tesget512/Vulmet/releases/tag/v0.2.0")
        XCTAssertEqual(downloadURL?.lastPathComponent, "Vulmet-v0.2.0-macos-x86_64.zip")

        let upToDate = AppUpdateChecker.evaluate(currentVersion: "v0.2.0", releases: releases)
        guard case let .upToDate(_, upLatest, _) = upToDate else {
            XCTFail("Expected upToDate, got \(upToDate)")
            return
        }
        XCTAssertEqual(upLatest, "v0.2.0")

        let empty = AppUpdateChecker.evaluate(currentVersion: "0.1.0", releases: [])
        guard case .noReleasesYet = empty else {
            XCTFail("Expected noReleasesYet, got \(empty)")
            return
        }
    }

    func testMenuBarStateBuilderLimitsRecentToFiveSeparatesRunningAndTruncatesTitles() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let longTitle = "Super Long Game Title That Definitely Exceeds Thirty Characters Edition"
        let inputs: [MenuBarItemInput] = [
            MenuBarItemInput(id: UUID(), title: "Running Game", lastLaunchedAt: base.addingTimeInterval(900), isRunning: true),
            MenuBarItemInput(id: UUID(), title: longTitle, lastLaunchedAt: base.addingTimeInterval(600), isRunning: false),
            MenuBarItemInput(id: UUID(), title: "Recent 2", lastLaunchedAt: base.addingTimeInterval(500), isRunning: false),
            MenuBarItemInput(id: UUID(), title: "Recent 3", lastLaunchedAt: base.addingTimeInterval(400), isRunning: false),
            MenuBarItemInput(id: UUID(), title: "Recent 4", lastLaunchedAt: base.addingTimeInterval(300), isRunning: false),
            MenuBarItemInput(id: UUID(), title: "Recent 5", lastLaunchedAt: base.addingTimeInterval(200), isRunning: false),
            MenuBarItemInput(id: UUID(), title: "Recent 6 (Should Drop)", lastLaunchedAt: base.addingTimeInterval(100), isRunning: false),
        ]

        let snap = MenuBarStateBuilder.buildSnapshot(items: inputs, hudMode: .compact, recentLimit: 5)
        XCTAssertEqual(snap.hudMode, .compact)
        XCTAssertEqual(snap.runningItems.map(\.fullTitle), ["Running Game"])
        XCTAssertEqual(snap.recentItems.count, 5)
        XCTAssertEqual(snap.recentItems[0].fullTitle, longTitle)
        XCTAssertLessThanOrEqual(snap.recentItems[0].displayTitle.count, 30)
        XCTAssertTrue(snap.recentItems[0].displayTitle.hasSuffix("…"))
        XCTAssertFalse(snap.recentItems.contains(where: { $0.fullTitle == "Recent 6 (Should Drop)" }))
    }

    func testAppTerminationPolicyRespectsMenuBarKeepAliveAndActiveWork() {
        // Menu bar enabled always keeps app alive on last window close.
        XCTAssertFalse(AppTerminationPolicy.shouldTerminateAfterLastWindowClosed(
            menuBarEnabled: true,
            hasActiveOperations: false,
            hasActiveDownloads: false,
            hasRunningSessions: false
        ))
        XCTAssertFalse(AppTerminationPolicy.shouldTerminateAfterLastWindowClosed(
            menuBarEnabled: true,
            hasActiveOperations: true,
            hasActiveDownloads: true,
            hasRunningSessions: true
        ))

        // Menu bar disabled still keeps app alive while any operation, download, or session is active.
        XCTAssertFalse(AppTerminationPolicy.shouldTerminateAfterLastWindowClosed(
            menuBarEnabled: false,
            hasActiveOperations: true,
            hasActiveDownloads: false,
            hasRunningSessions: false
        ))
        XCTAssertFalse(AppTerminationPolicy.shouldTerminateAfterLastWindowClosed(
            menuBarEnabled: false,
            hasActiveOperations: false,
            hasActiveDownloads: true,
            hasRunningSessions: false
        ))
        XCTAssertFalse(AppTerminationPolicy.shouldTerminateAfterLastWindowClosed(
            menuBarEnabled: false,
            hasActiveOperations: false,
            hasActiveDownloads: false,
            hasRunningSessions: true
        ))

        // Only terminate when menu bar keep-alive is disabled AND completely idle.
        XCTAssertTrue(AppTerminationPolicy.shouldTerminateAfterLastWindowClosed(
            menuBarEnabled: false,
            hasActiveOperations: false,
            hasActiveDownloads: false,
            hasRunningSessions: false
        ))
    }

    func testAppTerminationPolicyMenuBarDefaultMatchesAppStorage() throws {
        let suiteName = "org.vulmet.tests.termination.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Unset UserDefaults key must default to true (matching @AppStorage in VulmetApp/GeneralSettingsView).
        XCTAssertTrue(AppTerminationPolicy.isMenuBarEnabled(in: defaults))

        // Legacy key fallback is respected when canonical key is unset.
        defaults.set(false, forKey: VulmetDefaults.Keys.legacyMenuBarEnabled)
        XCTAssertFalse(AppTerminationPolicy.isMenuBarEnabled(in: defaults))

        // Canonical key takes precedence.
        defaults.set(true, forKey: VulmetDefaults.Keys.menuBarEnabled)
        XCTAssertTrue(AppTerminationPolicy.isMenuBarEnabled(in: defaults))
        defaults.set(false, forKey: VulmetDefaults.Keys.menuBarEnabled)
        XCTAssertFalse(AppTerminationPolicy.isMenuBarEnabled(in: defaults))
    }
}
