import Foundation
import VulmetKit
import XCTest

final class WineEngineCatalogTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-catalog-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMockCrossOverBundle(in parentDir: URL, version: String = "26.3", createWineBinary: Bool = true) throws -> URL {
        let fm = FileManager.default
        let appURL = parentDir.appendingPathComponent("CrossOver.app", isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let wineRoot = contentsURL.appendingPathComponent("SharedSupport/CrossOver", isDirectory: true)
        let binDir = wineRoot.appendingPathComponent("bin", isDirectory: true)
        let unixLibDir = wineRoot.appendingPathComponent("lib/wine/x86_64-unix", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: unixLibDir, withIntermediateDirectories: true)

        let plist: [String: Any] = ["CFBundleShortVersionString": version]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        if createWineBinary {
            for name in ["wine", "wineserver"] {
                let bin = binDir.appendingPathComponent(name)
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: bin)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
            }
        }
        return appURL
    }

    func testRecommendedWineCXEntryHasPinnedOpenSourceChecksums() {
        let entry = WineEngineCatalog.recommendedWineCX
        XCTAssertEqual(entry.flavor, .winecx)
        XCTAssertEqual(entry.license, "LGPL-2.1+")
        XCTAssertTrue(entry.recommended)
        XCTAssertEqual(entry.archiveSha256.count, 64)
        XCTAssertEqual(entry.frameworksSha256?.count, 64)
        XCTAssertFalse(entry.archiveUrl.contains("/Applications/CrossOver.app"))
        XCTAssertTrue(entry.archiveUrl.hasPrefix("https://github.com/"))
        XCTAssertGreaterThan(entry.totalDownloadSize, entry.archiveSize)
    }

    func testFlavorClassificationDistinguishesWineCXAndGcenx() {
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: "winecx",
                name: "Any",
                wineRoot: "/tmp/any",
                appPath: nil
            ),
            .winecx
        )
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: nil,
                name: "WineCX 26.3 (CrossOver-FOSS)",
                wineRoot: "/Users/me/Engines/winecx-26.3-r35/engine",
                appPath: nil
            ),
            .winecx
        )
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: nil,
                name: "11.21 (Wine Devel)",
                wineRoot: "/Users/me/Engines/11.21/Wine Devel.app/Contents/Resources/wine",
                appPath: "/Users/me/Engines/11.21/Wine Devel.app"
            ),
            .gcenx
        )
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: nil,
                name: "my-build",
                wineRoot: "/opt/custom-wine",
                appPath: nil
            ),
            .custom
        )
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: nil,
                name: "CrossOver 26.3",
                wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
                appPath: "/Applications/CrossOver.app"
            ),
            .crossoverReadOnly
        )
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: "crossover-readonly",
                name: "CrossOver",
                wineRoot: "/tmp/custom",
                appPath: nil
            ),
            .crossoverReadOnly
        )
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: "crossover",
                name: "CrossOver",
                wineRoot: "/tmp/custom",
                appPath: nil
            ),
            .crossoverReadOnly
        )
    }

    func testPreferredWineSelectionPrioritizesExplicitDefaultThenWineCX() {
        let engines: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            ("/Engines/11.21/wine", .gcenx, false),
            ("/Engines/winecx-26.3-r35/engine", .winecx, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: engines, savedDefault: nil),
            "/Engines/winecx-26.3-r35/engine"
        )
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: engines, savedDefault: "/Engines/11.21/wine"),
            "/Engines/11.21/wine"
        )
        let explicitDefaultEngines: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            ("/Engines/11.21/wine", .gcenx, true),
            ("/Engines/winecx-26.3-r35/engine", .winecx, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: explicitDefaultEngines, savedDefault: nil),
            "/Engines/11.21/wine"
        )
    }

    func testDetectReadOnlyCrossOverEngineFromMockAppBundle() throws {
        let tmp = try makeTempDir("mock-crossover")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let mockApp = try makeMockCrossOverBundle(in: tmp, version: "26.3", createWineBinary: true)
        let detected = try XCTUnwrap(WineEngineCatalog.detectReadOnlyCrossOverEngine(atAppPath: mockApp.path))

        XCTAssertEqual(detected.name, "CrossOver 26.3")
        XCTAssertEqual(detected.version, "26.3")
        XCTAssertEqual(detected.appPath, mockApp.standardizedFileURL.path)
        XCTAssertEqual(
            detected.wineRoot,
            mockApp.appendingPathComponent("Contents/SharedSupport/CrossOver").standardizedFileURL.path
        )
        XCTAssertTrue(detected.runner.hasSuffix("/bin/wine"))
        XCTAssertTrue(detected.hasWineserver)
        XCTAssertTrue(detected.hasUnixLibs)
        XCTAssertTrue(detected.isReadOnly)
        XCTAssertEqual(detected.source, WineEngineCatalog.crossOverReadOnlySource)
        XCTAssertEqual(detected.flavor, .crossoverReadOnly)

        let incompleteDir = try makeTempDir("mock-crossover-incomplete")
        defer { try? FileManager.default.removeItem(at: incompleteDir) }
        let brokenApp = try makeMockCrossOverBundle(in: incompleteDir, version: "26.3", createWineBinary: false)
        XCTAssertNil(WineEngineCatalog.detectReadOnlyCrossOverEngine(atAppPath: brokenApp.path))
    }

    func testCanDeleteEngineGuardProtectsReadOnlyCrossOverAndSystemApps() {
        XCTAssertFalse(WineEngineCatalog.canDeleteEngine(
            source: WineEngineCatalog.crossOverReadOnlySource,
            wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
            isReadOnly: true
        ))
        XCTAssertFalse(WineEngineCatalog.canDeleteEngine(
            source: "port86",
            wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
            isReadOnly: false
        ))
        XCTAssertFalse(WineEngineCatalog.canDeleteEngine(
            source: "applications",
            wineRoot: "/Applications/Wine Devel.app/Contents/Resources/wine",
            isReadOnly: true
        ))
        XCTAssertTrue(WineEngineCatalog.canDeleteEngine(
            source: "port86",
            wineRoot: "/Users/me/Library/Application Support/Port86/Engines/winecx-26.3-r35/engine",
            isReadOnly: false
        ))
        XCTAssertTrue(WineEngineCatalog.canDeleteEngine(
            source: "imported",
            wineRoot: "/Users/me/Library/Application Support/Port86/Engines/custom-wine/engine",
            isReadOnly: false
        ))
    }

    func testRequiresIsolatedAccelVKRuntimeForReadOnlyCrossOver() {
        XCTAssertTrue(WineEngineCatalog.requiresIsolatedAccelVKRuntime(
            wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
            isReadOnly: true
        ))
        XCTAssertTrue(WineEngineCatalog.requiresIsolatedAccelVKRuntime(
            wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
            isReadOnly: false
        ))
        XCTAssertTrue(WineEngineCatalog.requiresIsolatedAccelVKRuntime(
            wineRoot: "/Users/me/Library/Application Support/Port86/Engines/locked/engine",
            isReadOnly: true
        ))
        XCTAssertFalse(WineEngineCatalog.requiresIsolatedAccelVKRuntime(
            wineRoot: "/Users/me/Library/Application Support/Port86/Engines/winecx-26.3-r35/engine",
            isReadOnly: false
        ))
    }

    func testPreferredWineSelectionSupportsReadOnlyCrossOverAndFallbacks() {
        let cxRoot = "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"
        let gcenxRoot = "/Engines/11.21/Wine Staging.app/Contents/Resources/wine"
        let winecxRoot = "/Engines/winecx-26.3-r35/engine"
        let customRoot = "/Engines/custom/engine"

        let allEngines: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            (customRoot, .custom, false),
            (cxRoot, .crossoverReadOnly, false),
            (gcenxRoot, .gcenx, false),
            (winecxRoot, .winecx, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: allEngines, savedDefault: cxRoot),
            cxRoot
        )
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: allEngines, savedDefault: nil),
            winecxRoot
        )

        let withoutWineCX: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            (customRoot, .custom, false),
            (cxRoot, .crossoverReadOnly, false),
            (gcenxRoot, .gcenx, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: withoutWineCX, savedDefault: nil),
            gcenxRoot
        )

        let onlyCrossOverAndCustom: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            (customRoot, .custom, false),
            (cxRoot, .crossoverReadOnly, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: onlyCrossOverAndCustom, savedDefault: nil),
            cxRoot
        )
    }

    func testDefaultEngineConfigStoreAllowsReadOnlyCrossOverWhenOptedIn() throws {
        let tmp = try makeTempDir("default-cx-store")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let supportDir = tmp.appendingPathComponent("Support", isDirectory: true)
        let mockApp = try makeMockCrossOverBundle(in: tmp, version: "26.3", createWineBinary: true)
        let detected = try XCTUnwrap(WineEngineCatalog.detectReadOnlyCrossOverEngine(atAppPath: mockApp.path))

        XCTAssertThrowsError(try DefaultEngineConfigStore.writeDefaultWineRoot(
            detected.wineRoot,
            supportDir: supportDir
        ))

        let saved = try DefaultEngineConfigStore.writeDefaultWineRoot(
            detected.wineRoot,
            supportDir: supportDir,
            allowReadOnlyCrossOver: true
        )
        XCTAssertEqual(saved, detected.wineRoot)
        XCTAssertEqual(DefaultEngineConfigStore.readDefaultWineRoot(supportDir: supportDir), detected.wineRoot)
    }
}
