import XCTest
@testable import Port86Kit

final class SteamLibraryMergerTests: XCTestCase {
    func testMergesNewGamesAndSkipsExistingAppID() {
        let existing = [
            LibraryMergeRecord(appID: "100", name: "Existing", executablePath: "/old")
        ]
        let incoming = [
            SteamGame(
                appid: "100", name: "Game A", installdir: "GameA",
                libraryPath: "/lib", installPath: "/lib/GameA",
                stateFlags: 4, installed: true,
                manifestPath: "/lib/appmanifest_100.acf"
            ),
            SteamGame(
                appid: "200", name: "Game B", installdir: "GameB",
                libraryPath: "/lib", installPath: "/lib/GameB",
                stateFlags: 4, installed: true,
                manifestPath: "/lib/appmanifest_200.acf"
            ),
        ]
        let result = SteamLibraryMerger.merge(existing: existing, incoming: incoming)
        XCTAssertEqual(result.map(\.appID), ["200"])
    }

    func testFiltersNonGameRedistributablesAndSteamTools() {
        let incoming = [
            SteamGame(
                appid: "228980",
                name: "Steamworks Common Redistributables",
                installdir: "Steamworks Shared",
                libraryPath: "/lib",
                installPath: "/lib/Steamworks Shared",
                stateFlags: 4,
                installed: true,
                manifestPath: "/lib/appmanifest_228980.acf"
            ),
            SteamGame(
                appid: "1493710",
                name: "Proton Experimental",
                installdir: "Proton - Experimental",
                libraryPath: "/lib",
                installPath: "/lib/Proton - Experimental",
                stateFlags: 4,
                installed: true,
                manifestPath: "/lib/appmanifest_1493710.acf"
            ),
            SteamGame(
                appid: "1628350",
                name: "Steam Linux Runtime 3.0 (sniper)",
                installdir: "SteamLinuxRuntime_sniper",
                libraryPath: "/lib",
                installPath: "/lib/SteamLinuxRuntime_sniper",
                stateFlags: 4,
                installed: true,
                manifestPath: "/lib/appmanifest_1628350.acf"
            ),
            SteamGame(
                appid: "250820",
                name: "SteamVR",
                installdir: "SteamVR",
                libraryPath: "/lib",
                installPath: "/lib/SteamVR",
                stateFlags: 4,
                installed: true,
                manifestPath: "/lib/appmanifest_250820.acf"
            ),
            SteamGame(
                appid: "9999999",
                name: "Proton 10.0",
                installdir: "Proton 10.0",
                libraryPath: "/lib",
                installPath: "/lib/Proton 10.0",
                stateFlags: 4,
                installed: true,
                manifestPath: "/lib/appmanifest_9999999.acf"
            ),
            SteamGame(
                appid: "231350",
                name: "3DMark Demo",
                installdir: "3DMark Demo",
                libraryPath: "/lib",
                installPath: "/lib/3DMark Demo",
                stateFlags: 4,
                installed: true,
                manifestPath: "/lib/appmanifest_231350.acf"
            ),
            SteamGame(
                appid: "3132990",
                name: "Black Myth: Wukong Benchmark Tool",
                installdir: "Black Myth Wukong Benchmark Tool",
                libraryPath: "/lib",
                installPath: "/lib/Black Myth Wukong Benchmark Tool",
                stateFlags: 4,
                installed: true,
                manifestPath: "/lib/appmanifest_3132990.acf"
            ),
        ]

        XCTAssertTrue(SteamLibraryMerger.isNonGameTool(appID: "228980"))
        XCTAssertTrue(SteamLibraryMerger.isNonGameTool(appID: "999999", name: "Steam Linux Runtime 5.0"))
        XCTAssertTrue(SteamLibraryMerger.isNonGameTool(appID: "999998", name: "Custom", installDir: "Steamworks Shared"))
        XCTAssertFalse(SteamLibraryMerger.isNonGameTool(appID: "231350", name: "3DMark Demo", installDir: "3DMark Demo"))

        let merged = SteamLibraryMerger.merge(existing: [], incoming: incoming)
        XCTAssertEqual(merged.map(\.appID), ["231350", "3132990"])
    }
}
