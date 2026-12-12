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

    func testCollectAllPIDsTreatsReturnValueAsPIDCountNotByteCount() {
        let expectedPIDs: [Int32] = [101, 202, 303, 404]
        var observedByteSizes: [Int32] = []

        let collected = ContainerProcessMonitor.collectAllPIDs(
            maxAttempts: 3,
            initialPadding: 4,
            probeCount: { Int32(expectedPIDs.count) },
            fillBuffer: { buffer, byteSize in
                observedByteSizes.append(byteSize)
                let slotCapacity = Int(byteSize) / MemoryLayout<Int32>.stride
                let countToWrite = min(slotCapacity, expectedPIDs.count)
                for idx in 0..<countToWrite {
                    buffer[idx] = expectedPIDs[idx]
                }
                return Int32(countToWrite)
            }
        )

        XCTAssertEqual(observedByteSizes, [Int32(8 * MemoryLayout<Int32>.stride)])
        XCTAssertEqual(collected, expectedPIDs)
    }

    func testCollectAllPIDsRetriesWithExpandedBufferWhenFilled() {
        let allPIDs: [Int32] = (1...300).map { Int32(1000 + $0) }
        var probeCalls = 0
        var observedCapacities: [Int] = []

        let collected = ContainerProcessMonitor.collectAllPIDs(
            maxAttempts: 4,
            initialPadding: 0,
            probeCount: {
                probeCalls += 1
                // Simulate stale initial probe returning far fewer PIDs than currently active.
                return probeCalls == 1 ? 4 : 4
            },
            fillBuffer: { buffer, byteSize in
                let slotCapacity = Int(byteSize) / MemoryLayout<Int32>.stride
                observedCapacities.append(slotCapacity)
                let countToWrite = min(slotCapacity, allPIDs.count)
                for idx in 0..<countToWrite {
                    buffer[idx] = allPIDs[idx]
                }
                return Int32(countToWrite)
            }
        )

        XCTAssertEqual(collected, allPIDs)
        XCTAssertEqual(observedCapacities.count, 3)
        XCTAssertEqual(observedCapacities[0], 4)
        XCTAssertGreaterThan(observedCapacities[1], observedCapacities[0])
        XCTAssertGreaterThan(observedCapacities[2], observedCapacities[1])
        XCTAssertGreaterThan(observedCapacities[2], allPIDs.count)
    }

    func testCollectAllPIDsLiveIncludesCurrentProcess() {
        let livePIDs = ContainerProcessMonitor.collectAllPIDs()
        XCTAssertFalse(livePIDs.isEmpty)
        XCTAssertTrue(
            livePIDs.contains(getpid()),
            "Current process PID \(getpid()) should be discovered by collectAllPIDs()"
        )
    }

    func testParseKernProcArgs2HandlesUnalignedDataSlice() {
        var payload = Data()
        var argc: Int32 = 2
        withUnsafeBytes(of: &argc) { payload.append(contentsOf: $0) }
        payload.append(contentsOf: "/opt/wine/bin/wine64\0\0".utf8)
        payload.append(contentsOf: "C:\\Games\\Sample.exe\0".utf8)
        payload.append(contentsOf: "-fullscreen\0".utf8)
        payload.append(contentsOf: "WINEPREFIX=/Users/tester/Prefixes/Main\0\0".utf8)

        for misalignment in [1, 2, 3] {
            var padded = Data(repeating: 0xAB, count: misalignment)
            padded.append(payload)
            let slice = padded.dropFirst(misalignment)

            let parsed = ContainerProcessMonitor.parseKernProcArgs2(slice)
            XCTAssertNotNil(parsed, "Failed to parse unaligned Data slice at offset \(misalignment)")
            XCTAssertEqual(parsed?.executablePath, "/opt/wine/bin/wine64")
            XCTAssertEqual(parsed?.arguments, ["C:\\Games\\Sample.exe", "-fullscreen"])
            XCTAssertEqual(parsed?.environment["WINEPREFIX"], "/Users/tester/Prefixes/Main")
        }
    }

    func testMapByNormalizedPrefixPathDeduplicatesSymlinkCollisionsKeepingFirst() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("vulmet-prefix-map-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let realPrefix = tempRoot.appendingPathComponent("RealContainer", isDirectory: true)
        try fm.createDirectory(at: realPrefix, withIntermediateDirectories: true)
        let symlinkPrefix = tempRoot.appendingPathComponent("AliasContainer", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkPrefix, withDestinationURL: realPrefix)

        struct DummyPrefix: Equatable {
            let label: String
            let path: String
        }

        let entries = [
            DummyPrefix(label: "first-symlink", path: symlinkPrefix.path),
            DummyPrefix(label: "second-real", path: realPrefix.path),
            DummyPrefix(label: "third-trailing-slash", path: realPrefix.path + "/"),
            DummyPrefix(label: "empty-ignored", path: "   "),
        ]

        let mapped = ContainerProcessMonitor.mapByNormalizedPrefixPath(entries, path: \.path)
        let canonicalKey = ContainerProcessMonitor.normalizePrefixPath(realPrefix.path)

        XCTAssertEqual(mapped.count, 1)
        XCTAssertEqual(mapped[canonicalKey]?.label, "first-symlink")
    }

    func testSteamInstallDirectoryCacheHitsWhenUnchangedAndRefreshesOnMtimeOrContentChange() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("vulmet-steam-cache-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let prefix = tempRoot.appendingPathComponent("SteamPrefix", isDirectory: true)
        let steamRoot = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        let steamApps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        let commonDir = steamApps.appendingPathComponent("common", isDirectory: true)
        let initialGameDir = commonDir.appendingPathComponent("Hollow Knight", isDirectory: true)
        try fm.createDirectory(at: initialGameDir, withIntermediateDirectories: true)
        try Data().write(to: steamRoot.appendingPathComponent("Steam.exe"))

        let vdfURL = steamApps.appendingPathComponent("libraryfolders.vdf")
        try "\"libraryfolders\"\n{\n}\n".write(to: vdfURL, atomically: true, encoding: .utf8)

        let manifestURL = steamApps.appendingPathComponent("appmanifest_367520.acf")
        let initialManifest = """
        "AppState"
        {
            "appid" "367520"
            "name" "Hollow Knight"
            "installdir" "Hollow Knight"
        }
        """
        try initialManifest.write(to: manifestURL, atomically: true, encoding: .utf8)

        let prefixAlias = tempRoot.appendingPathComponent("SteamPrefixAlias", isDirectory: true)
        try fm.createSymbolicLink(at: prefixAlias, withDestinationURL: prefix)

        let cache = SteamInstallDirectoryCache()

        // 1) Initial lookup resolves from disk.
        XCTAssertEqual(
            cache.resolveInstallDirName(appID: "367520", prefixPath: prefix.path),
            "Hollow Knight"
        )
        XCTAssertEqual(cache.diskResolutionCount, 1)

        // 2) Repeat lookup with unchanged mtime hits cache (including via symlinked prefix alias).
        XCTAssertEqual(
            cache.resolveInstallDirName(appID: "367520", prefixPath: prefix.path),
            "Hollow Knight"
        )
        XCTAssertEqual(
            cache.resolveInstallDirName(appID: "367520", prefixPath: prefixAlias.path),
            "Hollow Knight"
        )
        XCTAssertEqual(cache.diskResolutionCount, 1)

        // 3) Manifest content + mtime update invalidates cache and returns new installdir.
        let updatedGameDir = commonDir.appendingPathComponent("Hollow Knight Silksong", isDirectory: true)
        try fm.createDirectory(at: updatedGameDir, withIntermediateDirectories: true)
        let updatedManifest = """
        "AppState"
        {
            "appid" "367520"
            "name" "Hollow Knight"
            "installdir" "Hollow Knight Silksong"
        }
        """
        try updatedManifest.write(to: manifestURL, atomically: true, encoding: .utf8)
        let bumpedTime1 = Date().addingTimeInterval(10)
        try fm.setAttributes([.modificationDate: bumpedTime1], ofItemAtPath: manifestURL.path)

        XCTAssertEqual(
            cache.resolveInstallDirName(appID: "367520", prefixPath: prefix.path),
            "Hollow Knight Silksong"
        )
        XCTAssertEqual(cache.diskResolutionCount, 2)

        // 4) Pure mtime touch without content change triggers refresh, then subsequent lookup caches again.
        let bumpedTime2 = Date().addingTimeInterval(20)
        try fm.setAttributes([.modificationDate: bumpedTime2], ofItemAtPath: manifestURL.path)

        XCTAssertEqual(
            cache.resolveInstallDirName(appID: "367520", prefixPath: prefix.path),
            "Hollow Knight Silksong"
        )
        XCTAssertEqual(cache.diskResolutionCount, 3)
        XCTAssertEqual(
            cache.resolveInstallDirName(appID: "367520", prefixPath: prefix.path),
            "Hollow Knight Silksong"
        )
        XCTAssertEqual(cache.diskResolutionCount, 3)

        // 5) Missing game caches negative result until libraryfolders.vdf is updated to point to an extra library.
        XCTAssertNil(cache.resolveInstallDirName(appID: "999999", prefixPath: prefix.path))
        XCTAssertEqual(cache.diskResolutionCount, 4)
        XCTAssertNil(cache.resolveInstallDirName(appID: "999999", prefixPath: prefix.path))
        XCTAssertEqual(cache.diskResolutionCount, 4)

        let extraLib = tempRoot.appendingPathComponent("ExtraSteamLib", isDirectory: true)
        let extraSteamApps = extraLib.appendingPathComponent("steamapps", isDirectory: true)
        let extraGameDir = extraSteamApps.appendingPathComponent("common/ExtraGame", isDirectory: true)
        try fm.createDirectory(at: extraGameDir, withIntermediateDirectories: true)
        let extraManifest = """
        "AppState"
        {
            "appid" "999999"
            "installdir" "ExtraGame"
        }
        """
        try extraManifest.write(
            to: extraSteamApps.appendingPathComponent("appmanifest_999999.acf"),
            atomically: true,
            encoding: .utf8
        )
        let updatedVDF = """
        "libraryfolders"
        {
            "0"
            {
                "path" "\(extraLib.path)"
            }
        }
        """
        try updatedVDF.write(to: vdfURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(30)], ofItemAtPath: vdfURL.path)

        XCTAssertEqual(
            cache.resolveInstallDirName(appID: "999999", prefixPath: prefix.path),
            "ExtraGame"
        )
        XCTAssertEqual(cache.diskResolutionCount, 5)
    }
}
