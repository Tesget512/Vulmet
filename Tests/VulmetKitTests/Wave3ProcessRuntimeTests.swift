import Darwin
import Foundation
import XCTest
@testable import VulmetKit

final class Wave3ProcessRuntimeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-wave3-track2-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeSyntheticPE(totalBytes: Int = 90_000, wineBuiltin: Bool = false) -> Data {
        var data = Data(repeating: 0, count: max(512, totalBytes))
        // DOS MZ magic
        data[0] = 0x4D
        data[1] = 0x5A
        // e_lfanew = 0x100
        data[60] = 0x00
        data[61] = 0x01
        if wineBuiltin {
            let marker = Data("Wine builtin DLL".utf8)
            data.replaceSubrange(64..<(64 + marker.count), with: marker)
        }
        // PE\0\0 signature at 0x100
        data[0x100] = 0x50
        data[0x101] = 0x45
        data[0x102] = 0x00
        data[0x103] = 0x00
        return data
    }

    private func makeSyntheticTTF(size: Int = 4096) -> Data {
        var data = Data(repeating: 0, count: max(64, size))
        // TrueType SFNT magic: 00 01 00 00
        data[0] = 0x00
        data[1] = 0x01
        data[2] = 0x00
        data[3] = 0x00
        return data
    }

    private func makeWineProcess(
        pid: Int32,
        exeName: String,
        commandLine: String,
        prefix: String,
        isWineService: Bool = false,
        isSteamProcess: Bool = false
    ) -> WineRunningProcess {
        WineRunningProcess(
            pid: pid,
            windowsExecutableName: exeName,
            commandSummary: exeName,
            fullCommandLine: commandLine,
            winePrefix: prefix,
            elapsedSeconds: 5,
            isWineService: isWineService,
            isSteamProcess: isSteamProcess
        )
    }

    // MARK: - 1. Pipe Drain Deadlock & Inherited FD Tests (P1-6)

    func testSaveBackupPipeDrainHandlesOver128KBStderrWithoutDeadlock() throws {
        // Emit 192KB to stderr (>3x macOS 64KB pipe buffer) to verify concurrent draining
        // completes cleanly without blocking waitUntilExit().
        let script = """
        python3 -c 'import sys; sys.stderr.write("E" * (192 * 1024)); sys.stderr.flush()'
        """
        let start = Date()
        let res = try SaveBackupManager.runProcessCapturingStderr(
            executable: "/bin/sh",
            arguments: ["-c", script],
            drainGraceSeconds: 2.0
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(res.exitCode, 0)
        XCTAssertGreaterThanOrEqual(res.stderr.utf8.count, 192 * 1024)
        XCTAssertLessThan(elapsed, 10.0, "Pipe draining must not stall or deadlock on >128KB stderr")
    }

    func testSaveBackupPipeDrainBoundsInheritedFDChildWithoutHanging() throws {
        // Parent writes stderr and spawns a detached sleeper that inherits stderr FD, then exits immediately.
        // The bounded post-exit drain grace window must prevent waiting for the detached child.
        let pidFile = tempRoot.appendingPathComponent("detached.pid")
        let script = """
        echo "parent-error" >&2
        sleep 8 &
        echo $! > "\(pidFile.path)"
        exit 0
        """
        defer {
            if let raw = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let childPID = Int32(raw), childPID > 0 {
                _ = Darwin.kill(childPID, SIGKILL)
            }
        }
        let start = Date()
        let res = try SaveBackupManager.runProcessCapturingStderr(
            executable: "/bin/sh",
            arguments: ["-c", script],
            drainGraceSeconds: 0.3
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(res.exitCode, 0)
        XCTAssertTrue(res.stderr.contains("parent-error"))
        XCTAssertLessThan(elapsed, 3.0, "Inherited stderr FD must not block past bounded drain grace window")
    }

    // MARK: - 2. ProcessGroupHandle PID-Reuse Safety Tests (P1-10)

    func testProcessGroupHandleDoesNotSignalAfterMarkExited() {
        final class SignalRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var calls: [(pid: pid_t, sig: Int32)] = []
            func record(_ pid: pid_t, _ sig: Int32) -> Int32 {
                lock.lock()
                calls.append((pid, sig))
                lock.unlock()
                return 0
            }
            func snapshot() -> [(pid: pid_t, sig: Int32)] {
                lock.lock()
                defer { lock.unlock() }
                return calls
            }
        }

        // Case A: Already exited before terminateProcessGroup is called -> zero signals.
        let recorderA = SignalRecorder()
        let handleA = ProcessGroupHandle(pid: 42424) { target, sig in
            recorderA.record(target, sig)
        }
        handleA.markExited(status: 0)
        handleA.terminateProcessGroup(graceSeconds: 0.05)
        handleA.terminateProcessGroupSync(graceSeconds: 0.05)
        Thread.sleep(forTimeInterval: 0.12)
        XCTAssertTrue(recorderA.snapshot().isEmpty, "Exited handle must never signal reaped/reused PID")

        // Case B: Exits during grace window -> SIGTERM to -pgid only, NO SIGKILL and never +pid.
        let recorderB = SignalRecorder()
        let handleB = ProcessGroupHandle(pid: 42425) { target, sig in
            recorderB.record(target, sig)
        }
        handleB.terminateProcessGroup(graceSeconds: 0.15)
        Thread.sleep(forTimeInterval: 0.03)
        handleB.markExited(status: 0)
        Thread.sleep(forTimeInterval: 0.25)

        let callsB = recorderB.snapshot()
        XCTAssertEqual(callsB.count, 1)
        XCTAssertEqual(callsB.first?.pid, -42425)
        XCTAssertEqual(callsB.first?.sig, SIGTERM)
        XCTAssertFalse(callsB.contains(where: { $0.sig == SIGKILL }), "SIGKILL must not be sent after process exits")
        XCTAssertFalse(callsB.contains(where: { $0.pid > 0 }), "Must only signal negative process group (-pgid), never bare +pid")

        // Case C: Still running past grace deadline -> escalates to SIGKILL on -pgid only.
        let recorderC = SignalRecorder()
        let handleC = ProcessGroupHandle(pid: 42426) { target, sig in
            recorderC.record(target, sig)
        }
        handleC.terminateProcessGroupSync(graceSeconds: 0.06)
        let callsC = recorderC.snapshot()
        XCTAssertTrue(callsC.contains(where: { $0.pid == -42426 && $0.sig == SIGTERM }))
        XCTAssertTrue(callsC.contains(where: { $0.pid == -42426 && $0.sig == SIGKILL }))
        XCTAssertFalse(callsC.contains(where: { $0.pid > 0 }))
    }

    // MARK: - 3. Steam Session Tracker Grace Window & Strict Matching (P1-12)

    func testSteamSessionGraceWindowSurvivesSelfUpdateAndEndsOnSustainedAbsence() {
        let prefix = "/tmp/vulmet-steam-prefix"
        let start = Date()
        var machine = SteamGameSessionStateMachine(
            prefixPath: prefix,
            installDirName: "MyGame",
            steamAbsenceGracePolls: 4,
            emptyAfterLaunchGracePolls: 2,
            startupTimeoutSeconds: 60.0,
            startedAt: start
        )

        let steamProc = makeWineProcess(
            pid: 1001,
            exeName: "steam.exe",
            commandLine: #"C:\Program Files (x86)\Steam\steam.exe"#,
            prefix: prefix,
            isSteamProcess: true
        )

        // Initial poll: Steam alive.
        let p0 = machine.processPoll(snapshot: [steamProc], now: start.addingTimeInterval(1.5))
        XCTAssertEqual(p0, .continueTracking(newlyDetected: [], activePIDs: []))
        XCTAssertEqual(machine.consecutiveSteamAbsentPolls, 0)

        // Steam restarts for self-update: 3 consecutive absent polls (< grace of 4) must NOT end session.
        for idx in 1...3 {
            let outcome = machine.processPoll(snapshot: [], now: start.addingTimeInterval(Double(idx + 1) * 1.5))
            XCTAssertEqual(
                outcome,
                .continueTracking(newlyDetected: [], activePIDs: []),
                "Missed poll \(idx) of 4 must remain within Steam self-update grace window"
            )
            XCTAssertEqual(machine.consecutiveSteamAbsentPolls, idx)
        }

        // Steam comes back alive -> absence counter resets cleanly.
        let recovered = machine.processPoll(snapshot: [steamProc], now: start.addingTimeInterval(8.0))
        XCTAssertEqual(recovered, .continueTracking(newlyDetected: [], activePIDs: []))
        XCTAssertEqual(machine.consecutiveSteamAbsentPolls, 0)

        // Sustained absence across 4 consecutive polls -> ends session with .finishedSteamExited.
        for idx in 1...3 {
            let outcome = machine.processPoll(snapshot: [], now: start.addingTimeInterval(8.0 + Double(idx) * 1.5))
            XCTAssertEqual(outcome, .continueTracking(newlyDetected: [], activePIDs: []))
        }
        let finalOutcome = machine.processPoll(snapshot: [], now: start.addingTimeInterval(15.0))
        XCTAssertEqual(finalOutcome, .finishedSteamExited)
    }

    func testSteamSessionStrictPathBoundariesAndRedistributableExclusion() {
        let prefix = "/tmp/vulmet-shared-prefix"
        let start = Date()
        var machine = SteamGameSessionStateMachine(
            prefixPath: prefix,
            installDirName: "game",
            steamAbsenceGracePolls: 4,
            emptyAfterLaunchGracePolls: 2,
            startupTimeoutSeconds: 60.0,
            startedAt: start
        )

        let steamProc = makeWineProcess(
            pid: 2001,
            exeName: "steam.exe",
            commandLine: #"C:\Program Files (x86)\Steam\steam.exe"#,
            prefix: prefix,
            isSteamProcess: true
        )
        let neighborGame2 = makeWineProcess(
            pid: 2002,
            exeName: "app.exe",
            commandLine: #"C:\Program Files (x86)\Steam\steamapps\common\game2\app.exe"#,
            prefix: prefix
        )
        let vcRedist = makeWineProcess(
            pid: 2003,
            exeName: "vc_redist.x64.exe",
            commandLine: #"C:\Program Files (x86)\Steam\steamapps\common\game\_CommonRedist\vcredist\2022\vc_redist.x64.exe"#,
            prefix: prefix
        )
        let dxSetup = makeWineProcess(
            pid: 2004,
            exeName: "DXSETUP.exe",
            commandLine: #"C:\Program Files (x86)\Steam\steamapps\common\game\DXSETUP.exe"#,
            prefix: prefix
        )
        let crashHandler = makeWineProcess(
            pid: 2005,
            exeName: "UnityCrashHandler64.exe",
            commandLine: #"C:\Program Files (x86)\Steam\steamapps\common\game\UnityCrashHandler64.exe"#,
            prefix: prefix
        )
        let unrelatedSiblingApp = makeWineProcess(
            pid: 2006,
            exeName: "notepad++.exe",
            commandLine: #"C:\Program Files\Notepad++\notepad++.exe"#,
            prefix: prefix
        )
        let realGame = makeWineProcess(
            pid: 2007,
            exeName: "MyTitle.exe",
            commandLine: #"C:\Program Files (x86)\Steam\steamapps\common\game\Binaries\MyTitle.exe"#,
            prefix: prefix
        )

        // Path boundary check directly: "game" must NOT match "game2"
        XCTAssertFalse(LibraryItemProcessMatcher.matchesSteamInstallDirectory(
            commandLine: neighborGame2.fullCommandLine,
            installDirName: "game"
        ))
        XCTAssertTrue(LibraryItemProcessMatcher.matchesSteamInstallDirectory(
            commandLine: realGame.fullCommandLine,
            installDirName: "game"
        ))

        // Poll with Steam + game2 + vc_redist + DXSETUP + crash handler + unrelated app -> NONE bound!
        let noisePoll = machine.processPoll(
            snapshot: [steamProc, neighborGame2, vcRedist, dxSetup, crashHandler, unrelatedSiblingApp],
            now: start.addingTimeInterval(2.0)
        )
        XCTAssertEqual(noisePoll, .continueTracking(newlyDetected: [], activePIDs: []))
        XCTAssertFalse(machine.sawGameProcess)
        XCTAssertTrue(machine.activeGamePIDs.isEmpty)

        // Real game appears alongside all noise processes -> ONLY realGame (2007) is bound.
        let detectedPoll = machine.processPoll(
            snapshot: [steamProc, neighborGame2, vcRedist, unrelatedSiblingApp, realGame],
            now: start.addingTimeInterval(4.0)
        )
        XCTAssertEqual(detectedPoll, .continueTracking(newlyDetected: [realGame], activePIDs: [2007]))
        XCTAssertTrue(machine.sawGameProcess)

        // Real game exits while sibling apps remain alive -> ends cleanly after 2 empty polls.
        let exit1 = machine.processPoll(
            snapshot: [steamProc, neighborGame2, unrelatedSiblingApp],
            now: start.addingTimeInterval(6.0)
        )
        XCTAssertEqual(exit1, .continueTracking(newlyDetected: [], activePIDs: []))
        let exit2 = machine.processPoll(
            snapshot: [steamProc, neighborGame2, unrelatedSiblingApp],
            now: start.addingTimeInterval(7.5)
        )
        XCTAssertEqual(exit2, .finishedGameExited)
    }

    // MARK: - 4. NativeRuntimeInstaller 64/32-bit Fixes (P1-15)

    func testXACTPackageIncludes64BitAnd32BitCABPatternsAndArchMatchedRegsvr32() throws {
        let pkg = NativeRuntimeInstaller.xactPackage
        guard case let .directXRedistExtract(cabX86, cabX64, dllPatterns, overrides, registerXACT) = pkg.strategy else {
            XCTFail("Expected .directXRedistExtract strategy for xact")
            return
        }
        XCTAssertEqual(cabX86, ["*_xact_*x86*", "*_x3daudio_*x86*", "*_xaudio_*x86*"])
        XCTAssertEqual(cabX64, ["*_xact_*x64*", "*_x3daudio_*x64*", "*_xaudio_*x64*"])
        XCTAssertTrue(dllPatterns.contains("xactengine*.dll"))
        XCTAssertTrue(dllPatterns.contains("xaudio*.dll"))
        XCTAssertEqual(overrides["xaudio2_7"], "native,builtin")
        XCTAssertEqual(overrides["xactengine3_7"], "native,builtin")
        XCTAssertTrue(registerXACT)

        let verifyPaths = pkg.artifacts.first?.verifyRelativePaths ?? []
        XCTAssertTrue(verifyPaths.contains("drive_c/windows/system32/xactengine3_7.dll"))
        XCTAssertTrue(verifyPaths.contains("drive_c/windows/syswow64/xactengine3_7.dll"))

        // Verify arch-matched regsvr32 command builder distinguishes system32 (64-bit) vs syswow64 (32-bit)
        // and skips unsupported xaudio2_8.dll.
        let prefix = tempRoot.appendingPathComponent("xact-prefix", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try FileManager.default.createDirectory(at: sys32, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syswow64, withIntermediateDirectories: true)

        for dir in [sys32, syswow64] {
            try Data().write(to: dir.appendingPathComponent("xactengine3_7.dll"))
            try Data().write(to: dir.appendingPathComponent("xaudio2_7.dll"))
            try Data().write(to: dir.appendingPathComponent("xaudio2_8.dll"))
            try Data().write(to: dir.appendingPathComponent("x3daudio1_7.dll"))
        }

        let cmds = NativeRuntimeInstaller.xactRegistrationCommands(prefixPath: prefix.path)
        XCTAssertEqual(cmds.count, 4)
        XCTAssertTrue(cmds.contains(NativeRuntimeInstaller.XACTRegistrationCommand(
            architecture: "x64",
            regsvr32Path: #"C:\windows\system32\regsvr32.exe"#,
            dllWindowsPath: #"C:\windows\system32\xactengine3_7.dll"#
        )))
        XCTAssertTrue(cmds.contains(NativeRuntimeInstaller.XACTRegistrationCommand(
            architecture: "x64",
            regsvr32Path: #"C:\windows\system32\regsvr32.exe"#,
            dllWindowsPath: #"C:\windows\system32\xaudio2_7.dll"#
        )))
        XCTAssertTrue(cmds.contains(NativeRuntimeInstaller.XACTRegistrationCommand(
            architecture: "x86",
            regsvr32Path: #"C:\windows\syswow64\regsvr32.exe"#,
            dllWindowsPath: #"C:\windows\syswow64\xactengine3_7.dll"#
        )))
        XCTAssertTrue(cmds.contains(NativeRuntimeInstaller.XACTRegistrationCommand(
            architecture: "x86",
            regsvr32Path: #"C:\windows\syswow64\regsvr32.exe"#,
            dllWindowsPath: #"C:\windows\syswow64\xaudio2_7.dll"#
        )))
        XCTAssertFalse(cmds.contains(where: { $0.dllWindowsPath.lowercased().contains("xaudio2_8") }))
    }

    func testHasValidVCRun2022RequiresBothSystem32AndSyswow64NonBuiltinDLLs() throws {
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent("vcrun2022-wow64", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
        try fm.createDirectory(at: syswow64, withIntermediateDirectories: true)

        let nativePE = makeSyntheticPE(totalBytes: 120_000, wineBuiltin: false)
        let builtinPE = makeSyntheticPE(totalBytes: 120_000, wineBuiltin: true)

        // 1. Only 64-bit native DLLs present, syswow64 empty -> false.
        try nativePE.write(to: sys32.appendingPathComponent("vcruntime140.dll"))
        try nativePE.write(to: sys32.appendingPathComponent("msvcp140.dll"))
        XCTAssertFalse(NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: prefix.path))

        // 2. syswow64 has one native + one Wine builtin stub -> still false!
        try nativePE.write(to: syswow64.appendingPathComponent("vcruntime140.dll"))
        try builtinPE.write(to: syswow64.appendingPathComponent("msvcp140.dll"))
        XCTAssertFalse(NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: prefix.path))

        // 3. system32 has one builtin stub while syswow64 is native -> false!
        try nativePE.write(to: syswow64.appendingPathComponent("msvcp140.dll"))
        try builtinPE.write(to: sys32.appendingPathComponent("msvcp140.dll"))
        XCTAssertFalse(NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: prefix.path))

        // 4. Both system32 and syswow64 have native vcruntime140.dll AND msvcp140.dll -> true!
        try nativePE.write(to: sys32.appendingPathComponent("msvcp140.dll"))
        XCTAssertTrue(NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: prefix.path))

        // 5. Pure win32 prefix (no syswow64 directory) with valid native pair in system32 -> true!
        let win32Prefix = tempRoot.appendingPathComponent("vcrun2022-win32", isDirectory: true)
        let win32Sys = win32Prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try fm.createDirectory(at: win32Sys, withIntermediateDirectories: true)
        try nativePE.write(to: win32Sys.appendingPathComponent("vcruntime140.dll"))
        try nativePE.write(to: win32Sys.appendingPathComponent("msvcp140.dll"))
        XCTAssertTrue(NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: win32Prefix.path))
    }

    // MARK: - 5. Font Registry Command Plans, Active Wineserver Routing & Staged Reset (P1-16)

    func testFontRegistryCommandPlansAndOnlineRouting() throws {
        // 1. Verify font smoothing command plan structure.
        let smoothPlan = try WineFontManager.fontSmoothingRegistryPlan(mode: "bgr")
        XCTAssertFalse(smoothPlan.flushWithWineserver)
        XCTAssertEqual(smoothPlan.wineInvocations.count, 4)
        XCTAssertEqual(
            smoothPlan.wineInvocations[0],
            ["reg", "add", #"HKCU\Control Panel\Desktop"#, "/v", "FontSmoothing", "/t", "REG_SZ", "/d", "2", "/f"]
        )
        XCTAssertEqual(
            smoothPlan.wineInvocations[2],
            ["reg", "add", #"HKCU\Control Panel\Desktop"#, "/v", "FontSmoothingOrientation", "/t", "REG_DWORD", "/d", "0", "/f"]
        )

        // 2. Verify custom font add/remove plans & Windows Reg v5 UTF-16LE document generation.
        let addPlan = WineFontManager.customFontsRegistryPlan(entries: [
            .init(name: "Custom Sans (TrueType)", value: "CustomSans.ttf"),
        ])
        XCTAssertEqual(
            addPlan.wineInvocations,
            [["reg", "add", #"HKLM\Software\Microsoft\Windows NT\CurrentVersion\Fonts"#, "/v", "Custom Sans (TrueType)", "/t", "REG_SZ", "/d", "CustomSans.ttf", "/f"]]
        )
        let delPlan = WineFontManager.removeFontsRegistryPlan(registryNames: ["Custom Sans (TrueType)"])
        XCTAssertEqual(
            delPlan.wineInvocations,
            [["reg", "delete", #"HKLM\Software\Microsoft\Windows NT\CurrentVersion\Fonts"#, "/v", "Custom Sans (TrueType)", "/f"]]
        )

        let batch = FontRegistryMutationBatch(
            fontsUpdates: [.init(name: "Source Han Sans CN (TrueType)", value: "SourceHanSansCN-Regular.ttc")],
            fontsRemovals: ["Port86Legacy (TrueType)"],
            substitutesUpdates: [.init(name: "SimSun", value: "Source Han Sans CN")],
            substitutesRemovals: ["Tahoma"],
            systemLinkUpdates: [.init(name: "Tahoma", values: ["SourceHanSansCN-Regular.ttc"])],
            deleteWineReplacementsSection: true,
            wineReplacementsUpdates: [.init(name: "MS Gothic", value: "Source Han Sans CN")]
        )
        let reg5 = WineFontManager.buildWindowsReg5Document(for: batch)
        XCTAssertTrue(reg5.hasPrefix("Windows Registry Editor Version 5.00\r\n"))
        XCTAssertTrue(reg5.contains(#""Port86Legacy (TrueType)"=-"#))
        XCTAssertTrue(reg5.contains(#""Source Han Sans CN (TrueType)"="SourceHanSansCN-Regular.ttc""#))
        XCTAssertTrue(reg5.contains(#""Tahoma"=hex(7):"#))
        XCTAssertTrue(reg5.contains(#"[-HKEY_CURRENT_USER\Software\Wine\Fonts\Replacements]"#))
        XCTAssertTrue(reg5.contains(#""MS Gothic"="Source Han Sans CN""#))

        let utf16 = WineFontManager.encodeWindowsReg5UTF16LE(reg5)
        XCTAssertEqual(Array(utf16.prefix(2)), [0xFF, 0xFE], "Windows .reg v5 payload must start with UTF-16LE BOM")

        // 3. Verify online execution routes through WineRegistryCommandRunner (fake wine stub)
        //    and NEVER clobbers user.reg / system.reg directly on disk while online.
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent("online-font-prefix", isDirectory: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true), withIntermediateDirectories: true)
        let userRegURL = prefix.appendingPathComponent("user.reg")
        let sysRegURL = prefix.appendingPathComponent("system.reg")
        let initialUserReg = "WINE REGISTRY Version 2\n\n[Control Panel\\\\Desktop] 1\n\"FontSmoothing\"=\"0\"\n"
        let initialSysReg = "WINE REGISTRY Version 2\n\n[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\Fonts] 1\n"
        try initialUserReg.write(to: userRegURL, atomically: true, encoding: .utf8)
        try initialSysReg.write(to: sysRegURL, atomically: true, encoding: .utf8)

        // Online without an engine must fail explicitly rather than writing `.reg` directly.
        XCTAssertThrowsError(try WineFontManager.applyFontSmoothing(
            prefixPath: prefix.path,
            mode: "rgb",
            wineEngine: nil,
            isPrefixOnline: { _ in true }
        )) { error in
            XCTAssertEqual(error as? WineFontError, .activeWineserverRequiresEngine(prefix.standardizedFileURL.path))
        }

        // Create fake wine stub that logs invocations to a file and exits 0.
        let stubLog = tempRoot.appendingPathComponent("fake-wine.log")
        let fakeWine = tempRoot.appendingPathComponent("fake-wine.sh")
        let stubScript = """
        #!/bin/sh
        printf '%s\n' "$*" >> "\(stubLog.path)"
        exit 0
        """
        try stubScript.write(to: fakeWine, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeWine.path)
        let engine = WineRegistryEngineConfig(wineBinaryPath: fakeWine.path)

        try WineFontManager.applyFontSmoothing(
            prefixPath: prefix.path,
            mode: "rgb",
            wineEngine: engine,
            isPrefixOnline: { _ in true }
        )
        // Direct user.reg file on disk must remain untouched because update went through live Wine command runner.
        XCTAssertEqual(try String(contentsOf: userRegURL, encoding: .utf8), initialUserReg)
        let invoked = try String(contentsOf: stubLog, encoding: .utf8)
        XCTAssertTrue(invoked.contains("reg add HKCU\\Control Panel\\Desktop /v FontSmoothing /t REG_SZ /d 2 /f"))

        // Online custom font add routes through `reg import C:\windows\temp\vulmet-fonts-*.reg`.
        let customFont = tempRoot.appendingPathComponent("TestUI.ttf")
        try makeSyntheticTTF().write(to: customFont)
        _ = try WineFontManager.addCustomFonts(
            prefixPath: prefix.path,
            urls: [customFont],
            wineEngine: engine,
            isPrefixOnline: { _ in true }
        )
        XCTAssertEqual(try String(contentsOf: sysRegURL, encoding: .utf8), initialSysReg)
        let invokedAfterAdd = try String(contentsOf: stubLog, encoding: .utf8)
        XCTAssertTrue(invokedAfterAdd.contains(#"reg import C:\windows\temp\vulmet-fonts-"#))

        // 4. Verify staged CJK apply failure preserves existing fonts & reset removes managed raw .ttf too.
        let offlinePrefix = tempRoot.appendingPathComponent("offline-font-prefix", isDirectory: true)
        let offlineFontsDir = offlinePrefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try fm.createDirectory(at: offlineFontsDir, withIntermediateDirectories: true)
        let managedRawTTF = offlineFontsDir.appendingPathComponent(FontCatalog.sansAsset.filename)
        try makeSyntheticTTF().write(to: managedRawTTF)

        let badFont = tempRoot.appendingPathComponent("corrupt.ttf")
        try Data("NOT_A_TTF".utf8).write(to: badFont)
        XCTAssertThrowsError(try WineFontManager.applyCJKFontConfiguration(
            prefixPath: offlinePrefix.path,
            mode: "lxgw",
            panCJKFontSource: badFont,
            isPrefixOnline: { _ in false }
        ))
        // Existing managed font must NOT have been deleted before the failing font was validated/staged.
        XCTAssertTrue(fm.fileExists(atPath: managedRawTTF.path))

        // Reset mode cleans up both managed `.ttc` and raw managed `.ttf` files.
        _ = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: offlinePrefix.path,
            mode: "reset",
            panCJKFontSource: nil,
            isPrefixOnline: { _ in false }
        )
        XCTAssertFalse(fm.fileExists(atPath: managedRawTTF.path))
    }

    // MARK: - 6. ExternalPrefixRegistry CrossOver Protection (Wave 2 Cleanup)

    func testExternalPrefixRegistryFiltersProtectedCrossOverPathsViaLegacyMigration() throws {
        let fm = FileManager.default
        let validPrefix = tempRoot.appendingPathComponent("StandaloneWine", isDirectory: true)
        try fm.createDirectory(at: validPrefix.appendingPathComponent("drive_c", isDirectory: true), withIntermediateDirectories: true)

        let registryURL = tempRoot.appendingPathComponent("external-prefixes.json")
        let seededPaths = [
            "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/share/wine",
            "/Users/tester/Library/Application Support/CrossOver/Bottles/Steam",
            "/Users/tester/library/application support/crossover/bottles/UpperLower",
            validPrefix.path,
        ]
        let encoded = try JSONEncoder().encode(seededPaths)
        try encoded.write(to: registryURL)

        let loaded = ExternalPrefixRegistry.load(from: registryURL)
        XCTAssertEqual(loaded, [ExternalPrefixRegistry.normalizePath(validPrefix.path)])
        XCTAssertTrue(LegacyCrossOverMigration.isProtectedCrossOverPath(seededPaths[0]))
        XCTAssertTrue(LegacyCrossOverMigration.isProtectedCrossOverPath(seededPaths[1]))
        XCTAssertTrue(LegacyCrossOverMigration.isProtectedCrossOverPath(seededPaths[2]))
        XCTAssertFalse(LegacyCrossOverMigration.isProtectedCrossOverPath(validPrefix.path))

        XCTAssertThrowsError(try ExternalPrefixRegistry.validateExternalPrefix(
            at: "/Users/tester/Library/Application Support/CrossOver/Bottles/MyBottle"
        )) { error in
            guard case ExternalPrefixError.protectedPath = error else {
                XCTFail("Expected ExternalPrefixError.protectedPath, got \(error)")
                return
            }
        }
    }
}
