import Foundation
import XCTest
@testable import VulmetKit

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

    func testMainSteamWebHelperIdentificationAndStartCountParsing() {
        let prefix = "/Users/tester/Prefixes/DefaultApps"
        let mainBrowser = WineRunningProcess(
            pid: 501,
            windowsExecutableName: "steamwebhelper.exe",
            commandSummary: "steamwebhelper.exe -nocrashdialog -steampid=32 -startcount=2",
            fullCommandLine: #"C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.exe -nocrashdialog -steampid=32 -startcount=2"#,
            winePrefix: prefix,
            elapsedSeconds: 10,
            isWineService: false,
            isSteamProcess: true
        )
        let gpuChild = WineRunningProcess(
            pid: 502,
            windowsExecutableName: "steamwebhelper.exe",
            commandSummary: "steamwebhelper.exe --type=gpu-process",
            fullCommandLine: #"C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.exe --type=gpu-process --enable-chrome-runtime"#,
            winePrefix: prefix,
            elapsedSeconds: 10,
            isWineService: false,
            isSteamProcess: true
        )
        XCTAssertTrue(ContainerProcessMonitor.isMainSteamWebHelperProcess(mainBrowser))
        XCTAssertEqual(ContainerProcessMonitor.steamWebHelperStartCount(mainBrowser), 2)
        XCTAssertFalse(ContainerProcessMonitor.isMainSteamWebHelperProcess(gpuChild))
        XCTAssertNil(ContainerProcessMonitor.steamWebHelperStartCount(gpuChild))
    }

    func testLibraryItemProcessMatcherHandlesSteamSelfRelaunchAndLauncherChildIsolation() {
        let prefix = "/Users/tester/Prefixes/DefaultApps"
        let procs: [WineRunningProcess] = [
            WineRunningProcess(
                pid: 601,
                windowsExecutableName: "Steam.exe",
                commandSummary: "Steam.exe",
                fullCommandLine: #"C:\Program Files (x86)\Steam\Steam.exe -forcedesktopscaling 1.5"#,
                winePrefix: prefix,
                elapsedSeconds: 45,
                isWineService: false,
                isSteamProcess: true
            ),
            WineRunningProcess(
                pid: 602,
                windowsExecutableName: "steamwebhelper.exe",
                commandSummary: "steamwebhelper.exe",
                fullCommandLine: #"C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.exe -nocrashdialog -steampid=32 -startcount=0"#,
                winePrefix: prefix,
                elapsedSeconds: 40,
                isWineService: false,
                isSteamProcess: true
            ),
            WineRunningProcess(
                pid: 603,
                windowsExecutableName: "GravityMark.exe",
                commandSummary: "GravityMark.exe",
                fullCommandLine: #"C:\Program Files\GravityMark\bin\GravityMark.exe -d3d12"#,
                winePrefix: prefix,
                elapsedSeconds: 20,
                isWineService: false,
                isSteamProcess: false
            ),
            WineRunningProcess(
                pid: 604,
                windowsExecutableName: "OtherApp.exe",
                commandSummary: "OtherApp.exe",
                fullCommandLine: #"C:\Program Files\OtherApp\OtherApp.exe"#,
                winePrefix: prefix,
                elapsedSeconds: 15,
                isWineService: false,
                isSteamProcess: false
            ),
        ]

        let steamItem = LibraryItemProcessMatchInput(
            id: UUID(),
            prefixPath: prefix,
            exePath: #"C:\Program Files (x86)\Steam\Steam.exe"#,
            workingDir: #"C:\Program Files (x86)\Steam"#
        )
        let gravityItem = LibraryItemProcessMatchInput(
            id: UUID(),
            prefixPath: prefix,
            exePath: #"C:\Program Files\GravityMark\bin\Browser.exe"#,
            workingDir: #"C:\Program Files\GravityMark\bin\"#
        )
        let genericRootApp = LibraryItemProcessMatchInput(
            id: UUID(),
            prefixPath: prefix,
            exePath: #"C:\Program Files\StoppedTool.exe"#,
            workingDir: #"C:\Program Files"#
        )

        XCTAssertEqual(
            LibraryItemProcessMatcher.matchProcesses(for: steamItem, in: procs).map(\.pid),
            [601, 602]
        )
        XCTAssertEqual(
            LibraryItemProcessMatcher.matchProcesses(for: gravityItem, in: procs).map(\.pid),
            [603]
        )
        XCTAssertEqual(
            LibraryItemProcessMatcher.matchProcesses(for: genericRootApp, in: procs).map(\.pid),
            []
        )
    }

    func testSteamGameMatcherStrictlyExcludesAllSteamHostAndHelperProcesses() {
        let now = Date(timeIntervalSince1970: 1_700_000_900)
        let prefix = "/Users/tester/Prefixes/DefaultApps"

        let records: [RawProcessRecord] = [
            RawProcessRecord(
                pid: 701,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: [#"C:\Program Files (x86)\Steam\bin\steamservice.exe"#],
                environment: ["WINEPREFIX": prefix],
                startTime: now.addingTimeInterval(-60)
            ),
            RawProcessRecord(
                pid: 702,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: [#"C:\Program Files (x86)\Steam\Steam.exe"#, "-silent", "-applaunch", "3132990"],
                environment: ["WINEPREFIX": prefix],
                startTime: now.addingTimeInterval(-55)
            ),
            RawProcessRecord(
                pid: 703,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: [#"C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.exe"#, "-startcount=0"],
                environment: ["WINEPREFIX": prefix],
                startTime: now.addingTimeInterval(-50)
            ),
            RawProcessRecord(
                pid: 704,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: [#"C:\Program Files (x86)\Steam\gameoverlayui64.exe"#],
                environment: ["WINEPREFIX": prefix],
                startTime: now.addingTimeInterval(-40)
            ),
            RawProcessRecord(
                pid: 705,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: [#"C:\Program Files (x86)\Steam\bin\hardwareupdater\hardwareupdater.exe"#, "--check-for-updates"],
                environment: ["WINEPREFIX": prefix],
                startTime: now.addingTimeInterval(-35)
            ),
            RawProcessRecord(
                pid: 706,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: [#"C:\Program Files (x86)\Steam\bin\steamsysinfo.exe"#],
                environment: ["WINEPREFIX": prefix],
                startTime: now.addingTimeInterval(-30)
            ),
            RawProcessRecord(
                pid: 707,
                executablePath: "/opt/wine/bin/wine64-preloader",
                arguments: [#"C:\Program Files (x86)\Steam\steamapps\common\Black Myth Wukong Benchmark Tool\b1\Binaries\Win64\b1-Win64-Shipping.exe"#],
                environment: ["WINEPREFIX": prefix],
                startTime: now.addingTimeInterval(-20)
            ),
        ]

        let filtered = ContainerProcessMonitor.filterProcesses(from: records, prefixPath: prefix, now: now)
        for steamPID: Int32 in [701, 702, 703, 704, 705, 706] {
            let proc = filtered.first(where: { $0.pid == steamPID })
            XCTAssertEqual(proc?.isSteamProcess, true, "PID \(steamPID) must be classified as a Steam host/helper process")
        }
        let gameProc = filtered.first(where: { $0.pid == 707 })
        XCTAssertEqual(gameProc?.isSteamProcess, false)

        // Steam game item (whose exePath points to Steam.exe) must match ONLY PID 707
        let gameItem = LibraryItemProcessMatchInput(
            id: UUID(),
            prefixPath: prefix,
            exePath: #"C:\Program Files (x86)\Steam\Steam.exe"#,
            workingDir: #"C:\Program Files (x86)\Steam"#,
            isSteamClient: false,
            isSteamGame: true,
            steamGameInstallDirName: "Black Myth Wukong Benchmark Tool"
        )
        XCTAssertEqual(
            LibraryItemProcessMatcher.matchProcesses(for: gameItem, in: filtered).map(\.pid),
            [707]
        )

        // When the game exits while Steam & steamservice remain alive, game item matches []
        let withoutGame = filtered.filter { $0.pid != 707 }
        XCTAssertEqual(
            LibraryItemProcessMatcher.matchProcesses(for: gameItem, in: withoutGame).map(\.pid),
            []
        )

        // Steam client item must rank Steam.exe ahead of steamwebhelper.exe and steamservice.exe
        let steamItem = LibraryItemProcessMatchInput(
            id: UUID(),
            prefixPath: prefix,
            exePath: #"C:\Program Files (x86)\Steam\Steam.exe"#,
            workingDir: #"C:\Program Files (x86)\Steam"#,
            isSteamClient: true,
            isSteamGame: false
        )
        let matchedSteam = LibraryItemProcessMatcher.matchProcesses(for: steamItem, in: withoutGame)
        XCTAssertEqual(matchedSteam.first?.pid, 702)
        XCTAssertEqual(matchedSteam.last?.pid, 701)

        // Orphan steamservice.exe alone (after Steam.exe & steamwebhelper.exe exit) must NOT keep Steam running
        let onlySteamService = filtered.filter { $0.pid == 701 }
        XCTAssertTrue(LibraryItemProcessMatcher.matchProcesses(for: steamItem, in: onlySteamService).isEmpty)
    }
}
