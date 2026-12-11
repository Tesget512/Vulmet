import Foundation
import XCTest
@testable import VulmetKit

final class SteamModelsTests: XCTestCase {
    func testDecodesScanResponse() throws {
        let json = """
        {
          "ok": true,
          "apps": [{
            "appid": "100",
            "name": "Game A",
            "installdir": "GameA",
            "library_path": "/tmp/library",
            "install_path": "/tmp/library/steamapps/common/GameA",
            "state_flags": 4,
            "installed": true,
            "manifest_path": "/tmp/library/steamapps/appmanifest_100.acf"
          }],
          "libraries": [],
          "skipped": []
        }
        """.data(using: .utf8)!
        let response = try JSONDecoder().decode(SteamScanResponse.self, from: json)
        XCTAssertEqual(response.apps.map(\.appid), ["100"])
        XCTAssertEqual(response.apps[0].name, "Game A")
    }

    func testSteamCommandBuilderUsesManagedPrefixAndMode() {
        XCTAssertEqual(SteamCEFMode.allCases.first, .inProcessDisableGPU)

        let command = SteamCommand.scanGames(
            prefix: "/tmp/Port86/Prefixes/Steam"
        ).arguments
        XCTAssertEqual(
            command
                ,
            ["steam", "scan-games", "--prefix", "/tmp/Port86/Prefixes/Steam", "--json"]
        )

        let launch = SteamCommand.launch(
            prefix: "/tmp/Port86/Prefixes/Steam",
            appid: "100",
            mode: .disableGPUCompositing,
            language: .simplifiedChinese,
            dryRun: true
        ).arguments
        XCTAssertTrue(launch.contains("--dry-run"))
        XCTAssertTrue(launch.contains("disable-gpu-compositing"))
        XCTAssertTrue(launch.contains("--language"))
        XCTAssertTrue(launch.contains("schinese"))

        let combined = SteamCommand.launch(
            prefix: "/tmp/Port86/Prefixes/Steam",
            appid: nil,
            mode: .inProcessDisableGPU,
            language: .english,
            dryRun: true
        ).arguments
        XCTAssertTrue(combined.contains("in-process-disable-gpu"))
    }
}
