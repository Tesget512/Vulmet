import Foundation
import XCTest
@testable import Port86Kit

final class ContainerProcessMonitorTests: XCTestCase {
    func testParseKernProcArgs2ParsesExecArgvAndEnvWithSpaces() {
        var data = Data()
        var argc: Int32 = 3
        withUnsafeBytes(of: &argc) { data.append(contentsOf: $0) }
        data.append(contentsOf: "/opt/wine/bin/wine64-preloader\0\0\0".utf8)
        data.append(contentsOf: "C:\\Program Files (x86)\\Steam\\steam.exe\0".utf8)
        data.append(contentsOf: "-silent\0".utf8)
        data.append(contentsOf: "-no-browser\0".utf8)
        data.append(contentsOf: "HOME=/Users/tester\0".utf8)
        data.append(contentsOf: "WINEPREFIX=/Users/tester/Library/Application Support/Port86/Prefixes/My Games\0".utf8)
        data.append(contentsOf: "DXVK_HUD=fps\0\0".utf8)

        let parsed = ContainerProcessMonitor.parseKernProcArgs2(data)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.executablePath, "/opt/wine/bin/wine64-preloader")
        XCTAssertEqual(parsed?.arguments, [
            "C:\\Program Files (x86)\\Steam\\steam.exe",
            "-silent",
            "-no-browser",
        ])
        XCTAssertEqual(
            parsed?.environment["WINEPREFIX"],
            "/Users/tester/Library/Application Support/Port86/Prefixes/My Games"
        )
        XCTAssertEqual(parsed?.environment["DXVK_HUD"], "fps")
    }

    func testFilterProcessesIsolatesPrefixAndExcludesHostProcesses() {
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let targetPrefix = "/Users/tester/Prefixes/SteamBox"
        let otherPrefix = "/Users/tester/Prefixes/OtherBox"

        let records: [RawProcessRecord] = [
            // Host shell that inherited WINEPREFIX -> MUST be filtered out
            RawProcessRecord(
                pid: 101,
                executablePath: "/bin/zsh",
                arguments: ["/bin/zsh", "-c", "echo hi"],
                environment: ["WINEPREFIX": targetPrefix],
                startTime: now.addingTimeInterval(-30)
            ),
            // Port86 itself -> MUST be filtered out
            RawProcessRecord(
                pid: 102,
                executablePath: "/Applications/Port86.app/Contents/MacOS/Port86",
                arguments: ["Port86"],
                environment: ["WINEPREFIX": targetPrefix],
                startTime: now.addingTimeInterval(-120)
            ),
            // Process from ANOTHER container -> MUST be filtered out
            RawProcessRecord(
                pid: 103,
                executablePath: "/opt/wine/bin/wine64",
                arguments: ["wine64", "/games/OtherGame.exe"],
                environment: ["WINEPREFIX": otherPrefix],
                startTime: now.addingTimeInterval(-90)
            ),
            // Wine background service in target prefix (with trailing slash)
            RawProcessRecord(
                pid: 201,
                executablePath: "/opt/wine/bin/wineserver",
                arguments: ["wineserver"],
                environment: ["WINEPREFIX": targetPrefix + "/"],
                startTime: now.addingTimeInterval(-300)
            ),
            // Steam process in target prefix
            RawProcessRecord(
                pid: 202,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: ["C:\\Program Files (x86)\\Steam\\steam.exe", "-no-cef-sandbox"],
                environment: ["WINEPREFIX": targetPrefix],
                startTime: now.addingTimeInterval(-185)
            ),
            // User game launched via explorer virtual desktop wrapper
            RawProcessRecord(
                pid: 203,
                executablePath: "/opt/wine/bin/wine",
                arguments: ["wine", "explorer", "/desktop=Port86,1920x1080", "/Games/HollowKnight.exe", "-windowed"],
                environment: ["WINEPREFIX": targetPrefix],
                startTime: now.addingTimeInterval(-42)
            ),
        ]

        let filtered = ContainerProcessMonitor.filterProcesses(
            from: records,
            prefixPath: targetPrefix,
            now: now
        )

        XCTAssertEqual(filtered.map(\.pid), [203, 202, 201])

        let game = filtered[0]
        XCTAssertEqual(game.windowsExecutableName, "HollowKnight.exe")
        XCTAssertFalse(game.isWineService)
        XCTAssertFalse(game.isSteamProcess)
        XCTAssertEqual(Int(game.elapsedSeconds), 42)

        let steam = filtered[1]
        XCTAssertEqual(steam.windowsExecutableName, "steam.exe")
        XCTAssertFalse(steam.isWineService)
        XCTAssertTrue(steam.isSteamProcess)

        let server = filtered[2]
        XCTAssertEqual(server.windowsExecutableName, "wineserver")
        XCTAssertTrue(server.isWineService)
        XCTAssertFalse(server.isSteamProcess)
    }

    func testFormatElapsedDuration() {
        XCTAssertEqual(ContainerProcessMonitor.formatElapsedDuration(0), "00:00")
        XCTAssertEqual(ContainerProcessMonitor.formatElapsedDuration(42), "00:42")
        XCTAssertEqual(ContainerProcessMonitor.formatElapsedDuration(725), "12:05")
        XCTAssertEqual(ContainerProcessMonitor.formatElapsedDuration(3900), "1h 05m")
    }

    func testTerminateSingleProcessRefusesPrefixMismatch() async {
        let result = await ContainerProcessMonitor.terminateSingleProcess(
            pid: getpid(),
            expectedPrefixPath: "/nonexistent/port86/prefix"
        )
        XCTAssertEqual(result, .prefixMismatch)
    }
}
