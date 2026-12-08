import Foundation
import XCTest
@testable import Port86Kit

final class WineCXRebasedCatalogTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-rebased-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func createExecutable(_ url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho wine-11.19\n".utf8).write(to: url)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testRepositoryConstantAndDirectoryNameSanitization() {
        XCTAssertEqual(WineEngineCatalog.wineCXRebasedRepository, "dappermint/winecx-gptk")
        XCTAssertEqual(WineCXRebasedCatalog.repository, "dappermint/winecx-gptk")
        XCTAssertEqual(
            WineCXRebasedCatalog.engineDirectoryName(forTag: "runtime-v4.9.0"),
            "winecx-rebased-runtime-v4.9.0"
        )
        XCTAssertEqual(
            WineCXRebasedCatalog.engineDirectoryName(forTag: " runtime/v4.7.4 "),
            "winecx-rebased-runtime-v4.7.4"
        )
    }

    func testParsesGitHubReleasesFiltersAssetsAndExtractsWineVersionHints() throws {
        let payload = """
        [
          {
            "tag_name": "runtime-v4.9.0",
            "name": "runtime 4.9.0",
            "draft": false,
            "prerelease": false,
            "published_at": "2026-12-01T08:31:01Z",
            "body": "wine 11.23 with the crossover 26.3 macOS patches and GPTK support",
            "assets": [
              {
                "name": "WhiskyWineVersion.plist",
                "size": 555,
                "browser_download_url": "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/WhiskyWineVersion.plist"
              },
              {
                "name": "Libraries.tar.gz.sha256",
                "size": 83,
                "browser_download_url": "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/Libraries.tar.gz.sha256"
              },
              {
                "name": "Libraries.tar.gz",
                "size": 478481396,
                "browser_download_url": "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/Libraries.tar.gz"
              }
            ]
          },
          {
            "tag_name": "runtime-v4.7.4",
            "name": "runtime 4.7.4",
            "draft": false,
            "prerelease": false,
            "published_at": "2026-10-25T20:09:00Z",
            "body": "| sha256 | `618c18dbcf4835438956024047fa4ab0a55ea0e0760ba59228e1a1ac6e180497` |\\nRebased on Wine 11.19",
            "assets": [
              {
                "name": "winecx-11.19-macos-x64.tar.xz",
                "size": 410000000,
                "browser_download_url": "https://example.invalid/winecx-11.19-macos-x64.tar.xz"
              }
            ]
          },
          {
            "tag_name": "runtime-v4.5.0",
            "name": "Wine 11.17 Rebased",
            "draft": false,
            "prerelease": true,
            "published_at": "2026-08-01T00:00:00Z",
            "body": "",
            "assets": [
              {
                "name": "wine-11.17-x86_64.tar.zst",
                "size": 390000000,
                "browser_download_url": "https://example.invalid/wine-11.17-x86_64.tar.zst"
              }
            ]
          },
          {
            "tag_name": "draft-release",
            "name": "Draft",
            "draft": true,
            "prerelease": true,
            "published_at": null,
            "body": "wine 11.99",
            "assets": [
              {
                "name": "Libraries.tar.gz",
                "size": 100,
                "browser_download_url": "https://example.invalid/draft.tar.gz"
              }
            ]
          },
          {
            "tag_name": "notes-only",
            "name": "Notes Only",
            "draft": false,
            "prerelease": false,
            "published_at": "2026-07-01T00:00:00Z",
            "body": "No binary assets",
            "assets": [
              {
                "name": "WhiskyWineVersion.plist",
                "size": 500,
                "browser_download_url": "https://example.invalid/WhiskyWineVersion.plist"
              }
            ]
          }
        ]
        """

        let releases = try WineCXRebasedCatalog.parseReleases(from: Data(payload.utf8))
        XCTAssertEqual(releases.count, 3)

        let first = releases[0]
        XCTAssertEqual(first.tagName, "runtime-v4.9.0")
        XCTAssertEqual(first.upstreamWineVersionHint, "11.23")
        XCTAssertEqual(first.assets.count, 1)
        XCTAssertEqual(first.primaryAsset?.name, "Libraries.tar.gz")
        XCTAssertEqual(first.primaryAsset?.size, 478_481_396)
        XCTAssertEqual(
            first.primaryAsset?.sha256AssetUrl,
            "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/Libraries.tar.gz.sha256"
        )
        XCTAssertEqual(first.capabilities.channel, .winecxPatched)
        XCTAssertTrue(first.capabilities.badgeLabels.contains("WineCX Rebased"))
        XCTAssertTrue(first.capabilities.badgeLabels.contains("msync"))
        XCTAssertTrue(first.capabilities.badgeLabels.contains("D3DMetal"))

        let second = releases[1]
        XCTAssertEqual(second.tagName, "runtime-v4.7.4")
        XCTAssertEqual(second.upstreamWineVersionHint, "11.19")
        XCTAssertEqual(
            second.expectedSha256,
            "618c18dbcf4835438956024047fa4ab0a55ea0e0760ba59228e1a1ac6e180497"
        )
        XCTAssertEqual(second.primaryAsset?.name, "winecx-11.19-macos-x64.tar.xz")

        let third = releases[2]
        XCTAssertEqual(third.tagName, "runtime-v4.5.0")
        XCTAssertEqual(third.upstreamWineVersionHint, "11.17")
        XCTAssertTrue(third.prerelease)
        XCTAssertEqual(third.primaryAsset?.name, "wine-11.17-x86_64.tar.zst")

        XCTAssertEqual(
            WineCXRebasedCatalog.parseSha256SidecarText(
                "9842da3ec082536a8b872dced01575eeb67fab42a2834bf9b00db82bdeba1717  Libraries.tar.gz\n"
            ),
            "9842da3ec082536a8b872dced01575eeb67fab42a2834bf9b00db82bdeba1717"
        )
        XCTAssertEqual(WineCXRebasedCatalog.parseVersionOutput("wine-11.23\n"), "wine-11.23")
        XCTAssertEqual(WineCXRebasedCatalog.parseVersionOutput("wine-11.19 (Staging)\n"), "wine-11.19 (Staging)")
    }

    func testResolveExtractedWineRootSupportsAllThreeLayouts() throws {
        let tmp = try makeTempDir("layouts")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Port86 standard layout: engine/bin/wine
        let standardStage = tmp.appendingPathComponent("standard", isDirectory: true)
        try createExecutable(standardStage.appendingPathComponent("engine/bin/wine"))
        let resolvedStandard = try XCTUnwrap(WineCXRebasedCatalog.resolveExtractedWineRoot(in: standardStage))
        XCTAssertEqual(
            resolvedStandard.path,
            standardStage.appendingPathComponent("engine", isDirectory: true).standardizedFileURL.path
        )
        XCTAssertEqual(WineCXRebasedCatalog.relativeSubdir(of: resolvedStandard, inside: standardStage), "engine")

        // 2a. Whisky direct layout: Wine/bin/wine
        let whiskyDirectStage = tmp.appendingPathComponent("whisky-direct", isDirectory: true)
        try createExecutable(whiskyDirectStage.appendingPathComponent("Wine/bin/wine"))
        let resolvedWhiskyDirect = try XCTUnwrap(WineCXRebasedCatalog.resolveExtractedWineRoot(in: whiskyDirectStage))
        XCTAssertEqual(
            resolvedWhiskyDirect.path,
            whiskyDirectStage.appendingPathComponent("Wine", isDirectory: true).standardizedFileURL.path
        )
        XCTAssertEqual(WineCXRebasedCatalog.relativeSubdir(of: resolvedWhiskyDirect, inside: whiskyDirectStage), "Wine")

        // 2b. Whisky Libraries layout: Libraries/Wine/bin/wine
        let whiskyNestedStage = tmp.appendingPathComponent("whisky-nested", isDirectory: true)
        try createExecutable(whiskyNestedStage.appendingPathComponent("Libraries/Wine/bin/wine"))
        let resolvedWhiskyNested = try XCTUnwrap(WineCXRebasedCatalog.resolveExtractedWineRoot(in: whiskyNestedStage))
        XCTAssertEqual(
            resolvedWhiskyNested.path,
            whiskyNestedStage.appendingPathComponent("Libraries/Wine", isDirectory: true).standardizedFileURL.path
        )
        XCTAssertEqual(
            WineCXRebasedCatalog.relativeSubdir(of: resolvedWhiskyNested, inside: whiskyNestedStage),
            "Libraries/Wine"
        )

        // 3. Top-level layout: bin/wine64
        let topLevelStage = tmp.appendingPathComponent("top-level", isDirectory: true)
        try createExecutable(topLevelStage.appendingPathComponent("bin/wine64"))
        let resolvedTopLevel = try XCTUnwrap(WineCXRebasedCatalog.resolveExtractedWineRoot(in: topLevelStage))
        XCTAssertEqual(resolvedTopLevel.path, topLevelStage.standardizedFileURL.path)
        XCTAssertEqual(WineCXRebasedCatalog.relativeSubdir(of: resolvedTopLevel, inside: topLevelStage), ".")
    }

    func testEngineMetadataAndCapabilitiesSupportWineCXPatchedAndLaunchAdaptation() throws {
        let tmp = try makeTempDir("capabilities")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let engineDir = tmp.appendingPathComponent("winecx-rebased-runtime-v4.9.0", isDirectory: true)
        let wineRoot = engineDir.appendingPathComponent("Libraries/Wine", isDirectory: true)
        try createExecutable(wineRoot.appendingPathComponent("bin/wine"))
        try FileManager.default.createDirectory(
            at: wineRoot.appendingPathComponent("lib/wine/x86_64-unix", isDirectory: true),
            withIntermediateDirectories: true
        )

        let metaJSON = """
        {
          "channel": "winecx-patched",
          "display_name": "WineCX Rebased (runtime-v4.9.0)",
          "flavor": "winecx",
          "has_gstreamer": true,
          "id": "winecx-rebased-runtime-v4.9.0",
          "license": "LGPL-2.1+",
          "source_repo": "dappermint/winecx-gptk",
          "supports_d3dmetal": true,
          "supports_msync": true,
          "version": "wine-11.23",
          "wine_subdir": "Libraries/Wine"
        }
        """
        try Data(metaJSON.utf8).write(to: engineDir.appendingPathComponent("port86-engine.json"))

        let caps = WineEngineCapabilities.detect(
            name: "WineCX Rebased (runtime-v4.9.0)",
            version: "wine-11.23",
            wineRoot: wineRoot.path,
            explicitFlavor: "winecx"
        )
        XCTAssertEqual(caps.channel, .winecxPatched)
        XCTAssertEqual(caps.parsedVersion, "11.23")
        XCTAssertTrue(caps.supportsMsync)
        XCTAssertTrue(caps.supportsD3DMetalABI)
        XCTAssertTrue(caps.hasGStreamer)
        XCTAssertTrue(caps.supportsVulkanPortability)
        XCTAssertFalse(caps.isPrereleaseRC)
        XCTAssertTrue(caps.badgeLabels.contains("WineCX Rebased"))
        XCTAssertTrue(caps.badgeLabels.contains("msync"))
        XCTAssertTrue(caps.badgeLabels.contains("D3DMetal"))
        XCTAssertTrue(caps.badgeLabels.contains("GStreamer"))
        XCTAssertTrue(caps.badgeLabels.contains("Vulkan Portability"))

        let d3dmetalBuilt = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
            backend: .d3dmetal,
            wineRoot: wineRoot.path,
            prefixPath: "/tmp/prefix",
            syncMode: .msync,
            engineCapabilities: caps
        ))
        XCTAssertEqual(d3dmetalBuilt.adaptation.effectiveSyncMode, .msync)
        XCTAssertFalse(d3dmetalBuilt.adaptation.msyncDowngradedToEsync)
        XCTAssertEqual(d3dmetalBuilt.env["WINEMSYNC"], "1")
        XCTAssertNil(d3dmetalBuilt.env["WINEESYNC"])
        XCTAssertNil(d3dmetalBuilt.adaptation.d3dMetalAdvisoryZH)
        XCTAssertNil(d3dmetalBuilt.adaptation.d3dMetalAdvisoryEN)

        let accelvkBuilt = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: wineRoot.path,
            prefixPath: "/tmp/prefix",
            syncMode: .msync,
            engineCapabilities: caps
        ))
        XCTAssertEqual(accelvkBuilt.adaptation.effectiveSyncMode, .msync)
        XCTAssertFalse(accelvkBuilt.adaptation.msyncDowngradedToEsync)
        XCTAssertEqual(accelvkBuilt.env["WINEMSYNC"], "1")
        XCTAssertNil(accelvkBuilt.env["WINEESYNC"])
    }
}
