import Foundation
import XCTest
@testable import VulmetKit

final class WineEngineCapabilitiesTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-engine-caps-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testVersionParsingExtractsCXUpstreamAndRCTags() {
        XCTAssertEqual(
            WineEngineCapabilities.parseVersion(from: ["WineCX 26.3 (11.0-cx26.3-r35)"]),
            "11.0-cx26.3-r35"
        )
        XCTAssertEqual(
            WineEngineCapabilities.parseVersion(from: ["wine-12.0-rc1-macos-x64.tar.xz"]),
            "12.0-rc1"
        )
        XCTAssertEqual(
            WineEngineCapabilities.parseVersion(from: ["v11.23", "Wine Devel 11.23"]),
            "11.23"
        )
        XCTAssertEqual(
            WineEngineCapabilities.parseVersion(from: ["wine-staging-12.0-rc2-osx64.tar.zst"]),
            "12.0-rc2"
        )
    }

    func testChannelClassificationCoversAllSevenChannels() {
        XCTAssertEqual(
            WineEngineCapabilities.classifyChannel(
                name: "WineCX 26.3",
                version: "11.0-cx26.3",
                explicitFlavor: "winecx"
            ),
            .winecx
        )
        XCTAssertEqual(
            WineEngineCapabilities.classifyChannel(
                name: "WineCX Patched 12.0-rc1",
                version: "12.0-rc1",
                wineRoot: "/Engines/winecx-patched-12.0-rc1/engine"
            ),
            .winecxPatched
        )
        XCTAssertEqual(
            WineEngineCapabilities.classifyChannel(
                name: "Wine Staging 11.23",
                version: "11.23",
                tagName: "v11.23-staging",
                explicitFlavor: "gcenx"
            ),
            .gcenxStaging
        )
        XCTAssertEqual(
            WineEngineCapabilities.classifyChannel(
                name: "Wine Devel 11.23",
                version: "11.23",
                tagName: "v11.23-devel",
                explicitFlavor: "gcenx"
            ),
            .gcenxDevel
        )
        XCTAssertEqual(
            WineEngineCapabilities.classifyChannel(
                name: "Wine 12.0-rc1",
                version: "12.0-rc1",
                tagName: "v12.0-rc1",
                explicitFlavor: "gcenx",
                prerelease: true
            ),
            .wine12RC
        )
        XCTAssertEqual(
            WineEngineCapabilities.classifyChannel(
                name: "CrossOver 26.3",
                version: "26.3",
                wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
            ),
            .crossoverReadOnly
        )
        XCTAssertEqual(
            WineEngineCapabilities.classifyChannel(
                name: "Local Build",
                version: "10.0",
                wineRoot: "/opt/my-wine"
            ),
            .custom
        )
    }

    func testGcenxAssetMatchingAndChannelFilters() {
        XCTAssertTrue(WineEngineCapabilities.matchesGcenxAssetName("wine-devel-11.23-osx64.tar.xz"))
        XCTAssertTrue(WineEngineCapabilities.matchesGcenxAssetName("wine-12.0-rc1-macos-x64.tar.zst"))
        XCTAssertTrue(WineEngineCapabilities.matchesGcenxAssetName("wine-staging-11.23-macos-x64.tar.gz"))
        XCTAssertFalse(WineEngineCapabilities.matchesGcenxAssetName("wine-12.0-rc1-macos-x64.tar.xz.sha256"))
        XCTAssertFalse(WineEngineCapabilities.matchesGcenxAssetName("notes.txt"))

        XCTAssertTrue(WineEngineCapabilities.matchesGcenxFilter(
            .wine12RC,
            tagName: "v12.0-rc1",
            name: "Wine 12.0-rc1",
            assetNames: ["wine-12.0-rc1-macos-x64.tar.xz"],
            prerelease: true
        ))
        XCTAssertFalse(WineEngineCapabilities.matchesGcenxFilter(
            .staging,
            tagName: "v12.0-rc1",
            name: "Wine Devel 12.0-rc1",
            assetNames: ["wine-devel-12.0-rc1-osx64.tar.xz"],
            prerelease: true
        ))
        XCTAssertTrue(WineEngineCapabilities.matchesGcenxFilter(
            .staging,
            tagName: "v11.23",
            name: "Wine Staging 11.23",
            assetNames: ["wine-staging-11.23-osx64.tar.xz"],
            prerelease: false
        ))
        XCTAssertTrue(WineEngineCapabilities.matchesGcenxFilter(
            .devel,
            tagName: "v11.23",
            name: "Wine Devel 11.23",
            assetNames: ["wine-devel-11.23-osx64.tar.xz"],
            prerelease: false
        ))
    }

    func testFilesystemCapabilityMatrixProbesLocalEngineMarkers() throws {
        let tmp = try makeTempDir("matrix")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let rcRoot = tmp.appendingPathComponent("wine-12.0-rc1", isDirectory: true)
        let rcUnix = rcRoot.appendingPathComponent("lib/wine/x86_64-unix", isDirectory: true)
        let rcI386Win = rcRoot.appendingPathComponent("lib/wine/i386-windows", isDirectory: true)
        try FileManager.default.createDirectory(at: rcUnix, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rcI386Win, withIntermediateDirectories: true)
        try Data("upstream ntdll binary".utf8).write(to: rcUnix.appendingPathComponent("ntdll.so"))
        try Data("stub".utf8).write(to: rcUnix.appendingPathComponent("winegstreamer.so"))
        try Data("stub".utf8).write(to: rcUnix.appendingPathComponent("winevulkan.so"))

        let rcCaps = WineEngineCapabilities.detect(
            name: "Wine 12.0-rc1",
            version: "12.0-rc1",
            wineRoot: rcRoot.path,
            explicitFlavor: "gcenx",
            prerelease: true
        )
        XCTAssertEqual(rcCaps.parsedVersion, "12.0-rc1")
        XCTAssertEqual(rcCaps.channel, .wine12RC)
        XCTAssertFalse(rcCaps.supportsMsync)
        XCTAssertFalse(rcCaps.supportsD3DMetalABI)
        XCTAssertTrue(rcCaps.supportsNewWoW64)
        XCTAssertTrue(rcCaps.hasGStreamer)
        XCTAssertTrue(rcCaps.supportsVulkanPortability)
        XCTAssertTrue(rcCaps.isPrereleaseRC)
        XCTAssertTrue(rcCaps.badgeLabels.contains("RC"))
        XCTAssertFalse(rcCaps.badgeLabels.contains("msync"))

        let customRoot = tmp.appendingPathComponent("custom-patched", isDirectory: true)
        let customUnix = customRoot.appendingPathComponent("lib/wine/x86_64-unix", isDirectory: true)
        try FileManager.default.createDirectory(at: customUnix, withIntermediateDirectories: true)
        try Data("ELF...WINEMSYNC...msync_init".utf8).write(to: customUnix.appendingPathComponent("ntdll.so"))
        try Data("MACHO...macdrv_create_metal_device".utf8).write(to: customUnix.appendingPathComponent("winemac.so"))

        let customCaps = WineEngineCapabilities.detect(
            name: "Local Build",
            version: "11.23",
            wineRoot: customRoot.path
        )
        XCTAssertTrue(customCaps.supportsMsync)
        XCTAssertTrue(customCaps.supportsD3DMetalABI)
        XCTAssertTrue(customCaps.supportsNewWoW64)
        XCTAssertFalse(customCaps.hasGStreamer)
        XCTAssertFalse(customCaps.isPrereleaseRC)
    }

    func testMsyncGracefullyDowngradesToEsyncForUpstreamEnginesAndWarnsOnD3DMetal() {
        let upstreamCaps = WineEngineCapabilities(
            parsedVersion: "12.0-rc1",
            channel: .wine12RC,
            supportsMsync: false,
            supportsD3DMetalABI: false,
            supportsNewWoW64: true,
            hasGStreamer: true,
            supportsVulkanPortability: true,
            isPrereleaseRC: true
        )

        let built = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
            backend: .d3dmetal,
            wineRoot: "/Engines/wine-12.0-rc1",
            prefixPath: "/tmp/prefix",
            syncMode: .msync,
            engineCapabilities: upstreamCaps
        ))
        XCTAssertEqual(built.adaptation.effectiveSyncMode, .esync)
        XCTAssertTrue(built.adaptation.msyncDowngradedToEsync)
        XCTAssertNotNil(built.adaptation.msyncDowngradeLogMessage)
        XCTAssertNotNil(built.adaptation.d3dMetalAdvisoryZH)
        XCTAssertNotNil(built.adaptation.d3dMetalAdvisoryEN)
        XCTAssertNil(built.env["WINEMSYNC"])
        XCTAssertEqual(built.env["WINEESYNC"], "1")

        let legacyBuilt = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/Engines/wine-11.23-devel",
            prefixPath: "/tmp/prefix",
            syncMode: .auto,
            msync: true,
            engineCapabilities: upstreamCaps
        ))
        XCTAssertTrue(legacyBuilt.adaptation.msyncDowngradedToEsync)
        XCTAssertNil(legacyBuilt.env["WINEMSYNC"])
        XCTAssertEqual(legacyBuilt.env["WINEESYNC"], "1")
        XCTAssertNil(legacyBuilt.adaptation.d3dMetalAdvisoryZH)

        let wineCXCaps = WineEngineCapabilities(
            parsedVersion: "11.0-cx26.3",
            channel: .winecx,
            supportsMsync: true,
            supportsD3DMetalABI: true,
            supportsNewWoW64: true,
            hasGStreamer: true,
            supportsVulkanPortability: true,
            isPrereleaseRC: false
        )
        let cxBuilt = WineLaunchEnvironment.buildWithAdaptation(WineDirectLaunchInput(
            backend: .d3dmetal,
            wineRoot: "/Engines/winecx-26.3-r35/engine",
            prefixPath: "/tmp/prefix",
            syncMode: .msync,
            engineCapabilities: wineCXCaps
        ))
        XCTAssertEqual(cxBuilt.adaptation.effectiveSyncMode, .msync)
        XCTAssertFalse(cxBuilt.adaptation.msyncDowngradedToEsync)
        XCTAssertEqual(cxBuilt.env["WINEMSYNC"], "1")
        XCTAssertNil(cxBuilt.env["WINEESYNC"])
        XCTAssertNil(cxBuilt.adaptation.d3dMetalAdvisoryZH)
    }
}
