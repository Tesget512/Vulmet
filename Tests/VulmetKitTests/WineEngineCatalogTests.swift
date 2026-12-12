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
                explicit: "crossover-readonly",
                name: "Legacy",
                wineRoot: "/tmp/custom",
                appPath: nil
            ),
            .custom
        )
        XCTAssertEqual(
            WineEngineCatalog.classifyFlavor(
                explicit: "crossover",
                name: "Legacy",
                wineRoot: "/tmp/custom",
                appPath: nil
            ),
            .custom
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

    func testCanDeleteEngineGuardProtectsReadOnlyAndSystemApps() {
        XCTAssertFalse(WineEngineCatalog.canDeleteEngine(
            source: "crossover-readonly",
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

    func testRequiresIsolatedAccelVKRuntimeForReadOnlyEngines() {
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

    func testPreferredWineSelectionPrioritizesWineCXThenGcenxThenCustom() {
        let gcenxRoot = "/Engines/11.21/Wine Staging.app/Contents/Resources/wine"
        let winecxRoot = "/Engines/winecx-26.3-r35/engine"
        let customRoot = "/Engines/custom/engine"

        let allEngines: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            (customRoot, .custom, false),
            (gcenxRoot, .gcenx, false),
            (winecxRoot, .winecx, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: allEngines, savedDefault: customRoot),
            customRoot
        )
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: allEngines, savedDefault: nil),
            winecxRoot
        )

        let withoutWineCX: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            (customRoot, .custom, false),
            (gcenxRoot, .gcenx, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: withoutWineCX, savedDefault: nil),
            gcenxRoot
        )

        let onlyCustom: [(wineRoot: String, flavor: WineEngineFlavor, isDefault: Bool)] = [
            (customRoot, .custom, false),
        ]
        XCTAssertEqual(
            WineEngineCatalog.selectPreferredWineRoot(engines: onlyCustom, savedDefault: nil),
            customRoot
        )
    }

    func testDefaultEngineConfigStoreAlwaysRejectsCrossOverBundlePath() throws {
        let tmp = try makeTempDir("default-cx-store")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let supportDir = tmp.appendingPathComponent("Support", isDirectory: true)
        let cxWineRoot = "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver"

        XCTAssertThrowsError(try DefaultEngineConfigStore.writeDefaultWineRoot(
            cxWineRoot,
            supportDir: supportDir
        ))
    }
}
