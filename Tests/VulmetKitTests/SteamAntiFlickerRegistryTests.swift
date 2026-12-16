import Foundation
import XCTest
@testable import VulmetKit

final class SteamAntiFlickerRegistryTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-steam-antiflicker-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    private func makeFakePE() -> Data {
        var fakePE = Data(repeating: 0xAA, count: 128)
        fakePE[0] = 0x4D
        fakePE[1] = 0x5A
        fakePE.replaceSubrange(0x40..<(0x40 + 16), with: Data("Wine builtin DLL".utf8))
        return fakePE
    }

    func testSteamHostEnvironmentFingerprintTracksGraphicsAndOverlayEnvironment() throws {
        let original: [String: String] = [
            "VKD3D_CONFIG": "allow_fl_without_sparse",
            "VK_ADD_LAYER_PATH": "/layers/base",
            "MANGOHUD": "0",
            "PATH": "/usr/bin"
        ]
        var changed = original
        changed["VKD3D_CONFIG"] = "allow_fl_without_sparse,emulate_tiled_resources"

        let initialFingerprint = SteamHostEnvironmentFingerprint.make(environment: original)
        XCTAssertNotEqual(initialFingerprint, SteamHostEnvironmentFingerprint.make(environment: changed))
        var changedDiagnostics = original
        changedDiagnostics["VKD3D_DEBUG"] = "warn"
        XCTAssertNotEqual(initialFingerprint, SteamHostEnvironmentFingerprint.make(environment: changedDiagnostics))
        changedDiagnostics = original
        changedDiagnostics["WINEDEBUG"] = "+seh,+err"
        XCTAssertNotEqual(initialFingerprint, SteamHostEnvironmentFingerprint.make(environment: changedDiagnostics))
        XCTAssertFalse(SteamHostEnvironmentFingerprint.needsRefresh(
            recordedFingerprint: initialFingerprint,
            environment: original
        ))
        XCTAssertTrue(SteamHostEnvironmentFingerprint.needsRefresh(
            recordedFingerprint: initialFingerprint,
            environment: changed
        ))
        XCTAssertTrue(SteamHostEnvironmentFingerprint.needsRefresh(
            recordedFingerprint: nil,
            environment: original
        ), "An existing host without a Vulmet record cannot be assumed to have the current environment.")
    }

    func testSteamHostEnvironmentFingerprintPersistsOnlyTheDigest() throws {
        let prefix = tempRoot.appendingPathComponent("SteamFingerprintPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let environment = [
            "VKD3D_CONFIG": "allow_fl_without_sparse,emulate_tiled_resources",
            "MANGOHUD_CONFIG": "fps,frametime",
            "UNRELATED_SECRET": "must-not-be-written"
        ]

        XCTAssertTrue(SteamHostEnvironmentFingerprint.record(environment: environment, prefixPath: prefix.path))
        XCTAssertEqual(
            SteamHostEnvironmentFingerprint.read(prefixPath: prefix.path),
            SteamHostEnvironmentFingerprint.make(environment: environment)
        )
        let marker = try String(
            contentsOf: SteamHostEnvironmentFingerprint.markerURL(prefixPath: prefix.path),
            encoding: .utf8
        )
        XCTAssertFalse(marker.contains("allow_fl_without_sparse"))
        XCTAssertFalse(marker.contains("must-not-be-written"))
    }

    func testSteamHostFingerprintIgnoresCacheDirsAndMinorVars() {
        let base: [String: String] = [
            "VK_ICD_FILENAMES": "/accelvk/accelvk_icd.json",
            "VKD3D_CONFIG": "allow_fl_without_sparse,emulate_tiled_resources",
            "MANGOHUD": "1",
            "MANGOHUD_CONFIGFILE": "/Users/test/Config/MangoHud.conf",
            "WINEDLLPATH": "/amdshim/x86_64-windows",
            "WINEDLLOVERRIDES": "amd_ags_x64=b",
            "DYLD_INSERT_LIBRARIES": "/shim/libvulmet_macdrv_input.dylib",
            "MESA_SHADER_CACHE_DIR": "/cache/appA",
            "VKD3D_SHADER_CACHE_PATH": "/cache/vkd3dA",
            "ACCELVK_INFO_LOG": "0",
            "VKD3D_DEBUG": "",
        ]
        var variant = base
        variant["MESA_SHADER_CACHE_DIR"] = "/cache/appB"
        variant["VKD3D_SHADER_CACHE_PATH"] = "/cache/vkd3dB"
        variant["MESA_SHADER_CACHE_MAX_SIZE"] = "8G"
        variant["ACCELVK_INFO_LOG"] = "1"
        variant["DXVK_FRAME_RATE"] = "60"
        variant["VKD3D_DEBUG"] = nil

        XCTAssertEqual(
            SteamHostEnvironmentFingerprint.make(environment: base),
            SteamHostEnvironmentFingerprint.make(environment: variant)
        )
    }

    func testSteamHostEvaluateIPCHandoffDistinguishesDirectAutoRestartAndBlocked() {
        let envA = [
            "VKD3D_CONFIG": "allow_fl_without_sparse",
            "MANGOHUD": "1",
            "MANGOHUD_CONFIGFILE": "/tmp/MangoHud.conf",
        ]
        let envB = [
            "VKD3D_CONFIG": "allow_fl_without_sparse,emulate_tiled_resources",
            "MANGOHUD": "1",
            "MANGOHUD_CONFIGFILE": "/tmp/MangoHud.conf",
        ]
        let fpA = SteamHostEnvironmentFingerprint.make(environment: envA)

        let steamProc = WineRunningProcess(
            pid: 1001,
            windowsExecutableName: "Steam.exe",
            commandSummary: "Steam.exe",
            fullCommandLine: "Steam.exe",
            winePrefix: "/tmp/pfx",
            elapsedSeconds: 30,
            isWineService: false,
            isSteamProcess: true
        )
        let wineService = WineRunningProcess(
            pid: 1002,
            windowsExecutableName: "services.exe",
            commandSummary: "services.exe",
            fullCommandLine: "services.exe",
            winePrefix: "/tmp/pfx",
            elapsedSeconds: 30,
            isWineService: true,
            isSteamProcess: false
        )
        let runningGame = WineRunningProcess(
            pid: 1003,
            windowsExecutableName: "MonsterHunterWilds.exe",
            commandSummary: "MonsterHunterWilds.exe",
            fullCommandLine: "MonsterHunterWilds.exe",
            winePrefix: "/tmp/pfx",
            elapsedSeconds: 120,
            isWineService: false,
            isSteamProcess: false
        )

        XCTAssertEqual(
            SteamHostEnvironmentFingerprint.evaluateIPCHandoff(
                recordedFingerprint: fpA,
                targetEnvironment: envA,
                runningPrefixProcesses: [steamProc, wineService]
            ),
            .directIPC
        )
        XCTAssertEqual(
            SteamHostEnvironmentFingerprint.evaluateIPCHandoff(
                recordedFingerprint: fpA,
                targetEnvironment: envB,
                runningPrefixProcesses: [steamProc, wineService]
            ),
            .autoRestartSteam
        )
        XCTAssertEqual(
            SteamHostEnvironmentFingerprint.evaluateIPCHandoff(
                recordedFingerprint: fpA,
                targetEnvironment: envB,
                runningPrefixProcesses: [steamProc, wineService, runningGame]
            ),
            .blockedByRunningGames(["MonsterHunterWilds.exe"])
        )
    }

    func testApplyGPUAccelWebViewsPolicyWritesAndTogglesWhilePreservingExistingKeys() throws {
        let prefix = tempRoot.appendingPathComponent("SteamRegPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let userRegURL = prefix.appendingPathComponent("user.reg")
        let initialUserReg = """
        WINE REGISTRY Version 2

        [Software\\\\Valve\\\\Steam] 1700000000
        #time=1da000000000000
        "AutoLoginUser"="pilot"
        "Language"="schinese"

        """
        try initialUserReg.write(to: userRegURL, atomically: true, encoding: .utf8)

        let disabledResult = try SteamIsolationManager.applyGPUAccelWebViewsPolicy(
            prefixPath: prefix.path,
            disableGPUAccel: true
        )
        XCTAssertTrue(disabledResult)
        XCTAssertTrue(SteamIsolationManager.isGPUAccelWebViewsDisabled(prefixPath: prefix.path))

        let disabledReg = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertTrue(SteamIsolationManager.parseGPUAccelWebViewsDisabled(userReg: disabledReg))
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: disabledReg,
                section: SteamIsolationManager.valveSteamSection,
                key: SteamIsolationManager.gpuAccelWebViewsKey
            ),
            "dword:00000000"
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: disabledReg,
                section: SteamIsolationManager.valveSteamSection,
                key: "\"AutoLoginUser\""
            ),
            "\"pilot\""
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: disabledReg,
                section: SteamIsolationManager.valveSteamSection,
                key: "\"Language\""
            ),
            "\"schinese\""
        )

        // Flip back to enabled (dword:00000001) and confirm existing keys remain intact.
        let enabledResult = try SteamIsolationManager.applyGPUAccelWebViewsPolicy(
            prefixPath: prefix.path,
            disableGPUAccel: false
        )
        XCTAssertFalse(enabledResult)
        XCTAssertFalse(SteamIsolationManager.isGPUAccelWebViewsDisabled(prefixPath: prefix.path))

        let enabledReg = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertFalse(SteamIsolationManager.parseGPUAccelWebViewsDisabled(userReg: enabledReg))
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: enabledReg,
                section: SteamIsolationManager.valveSteamSection,
                key: SteamIsolationManager.gpuAccelWebViewsKey
            ),
            "dword:00000001"
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: enabledReg,
                section: SteamIsolationManager.valveSteamSection,
                key: "\"AutoLoginUser\""
            ),
            "\"pilot\""
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: enabledReg,
                section: SteamIsolationManager.valveSteamSection,
                key: "\"Language\""
            ),
            "\"schinese\""
        )
    }

    func testApplyGPUAccelWebViewsPolicyCreatesUserRegWhenAbsent() throws {
        let prefix = tempRoot.appendingPathComponent("SteamFreshUserRegPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)

        XCTAssertFalse(SteamIsolationManager.isGPUAccelWebViewsDisabled(prefixPath: prefix.path))
        let applied = try SteamIsolationManager.applyGPUAccelWebViewsPolicy(
            prefixPath: prefix.path,
            disableGPUAccel: true
        )
        XCTAssertTrue(applied)
        XCTAssertTrue(SteamIsolationManager.isGPUAccelWebViewsDisabled(prefixPath: prefix.path))

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertTrue(userReg.hasPrefix("WINE REGISTRY Version 2\n"))
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: userReg,
                section: SteamIsolationManager.valveSteamSection,
                key: SteamIsolationManager.gpuAccelWebViewsKey
            ),
            "dword:00000000"
        )
    }

    func testPatchSteamWebHelperWritesGPUAccelWebViewsZeroAndNeverDeploysWinmmProxy() throws {
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent("SteamPatchPfx", isDirectory: true)
        let steamRoot = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        let cefDir = steamRoot.appendingPathComponent("bin/cef/cef.win7x64", isDirectory: true)
        let dxvkSrc = tempRoot.appendingPathComponent("dxvk-src", isDirectory: true)
        try fm.createDirectory(at: cefDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dxvkSrc, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: steamRoot.appendingPathComponent("steam.exe"))
        try Data("MZ".utf8).write(to: steamRoot.appendingPathComponent("steamui.dll"))
        try Data("MZ".utf8).write(to: cefDir.appendingPathComponent("steamwebhelper.exe"))

        let fakePE = makeFakePE()
        for dll in ["d3d10core.dll", "d3d11.dll", "dxgi.dll"] {
            try fakePE.write(to: dxvkSrc.appendingPathComponent(dll))
        }
        let sources = SteamDXVKSources(
            d3d11: dxvkSrc.appendingPathComponent("d3d11.dll"),
            d3d10core: dxvkSrc.appendingPathComponent("d3d10core.dll"),
            dxgi: dxvkSrc.appendingPathComponent("dxgi.dll")
        )

        let result = try SteamIsolationManager.patchSteamWebHelper(
            prefixPath: prefix.path,
            mode: .inProcessDisableGPU,
            resumeUpdates: false,
            dxvkSources: sources
        )
        XCTAssertTrue(result.dxvkIsolated)
        XCTAssertTrue(result.registryUpdated)
        XCTAssertTrue(result.gpuAccelWebViewsDisabled)
        XCTAssertTrue(SteamIsolationManager.isGPUAccelWebViewsDisabled(prefixPath: prefix.path))

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: userReg,
                section: SteamIsolationManager.valveSteamSection,
                key: SteamIsolationManager.gpuAccelWebViewsKey
            ),
            "dword:00000000"
        )

        // Never deploy any winmm proxy DLL into bin/cef/cef.win*64* or Steam root.
        XCTAssertFalse(fm.fileExists(atPath: cefDir.appendingPathComponent("winmm.dll").path))
        XCTAssertFalse(fm.fileExists(atPath: steamRoot.appendingPathComponent("winmm.dll").path))
        let cefFiles = try fm.contentsOfDirectory(atPath: cefDir.path).map { $0.lowercased() }
        XCTAssertFalse(cefFiles.contains("winmm.dll"))
        XCTAssertFalse(cefFiles.contains(where: { $0.contains("steam-helper") }))

        // Explicit disableGPUAccelWebViews: false sets dword:00000001.
        let reenabled = try SteamIsolationManager.patchSteamWebHelper(
            prefixPath: prefix.path,
            mode: .inProcessDisableGPU,
            resumeUpdates: false,
            dxvkSources: sources,
            disableGPUAccelWebViews: false
        )
        XCTAssertFalse(reenabled.gpuAccelWebViewsDisabled)
        XCTAssertFalse(SteamIsolationManager.isGPUAccelWebViewsDisabled(prefixPath: prefix.path))
    }

    func testBuildSteamLaunchArgumentsOmitsCefDisableGPUFlagsAcrossAllBackends() {
        let backends: [GraphicsBackendKind] = [.accelvk, .dxvk, .d3dmetal, .wine]
        for backend in backends {
            for isolated in [false, true] {
                let args = SteamIsolationManager.buildSteamLaunchArguments(
                    mode: .inProcessDisableGPU,
                    language: .simplifiedChinese,
                    appID: "570",
                    antiFlickerEnabled: true,
                    retinaEnabled: true,
                    prefixDPI: 144,
                    dxvkIsolated: isolated,
                    backend: backend
                )
                XCTAssertFalse(
                    args.contains("-cef-disable-gpu"),
                    "Backend \(backend.rawValue) (isolated=\(isolated)) must not pass -cef-disable-gpu"
                )
                XCTAssertFalse(
                    args.contains("-cef-disable-gpu-compositing"),
                    "Backend \(backend.rawValue) (isolated=\(isolated)) must not pass -cef-disable-gpu-compositing"
                )
                XCTAssertEqual(
                    args,
                    ["-forcedesktopscaling", "1.5", "-cef-disable-hevc", "-language", "schinese", "-silent", "-applaunch", "570"]
                )
            }
        }
    }

    func testApplyGPUAccelWebViewsPolicyRejectsProtectedCrossOverPath() {
        XCTAssertThrowsError(
            try SteamIsolationManager.applyGPUAccelWebViewsPolicy(
                prefixPath: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
                disableGPUAccel: true
            )
        ) { error in
            guard case WineRegistryError.invalidPrefixPath = error else {
                XCTFail("Expected WineRegistryError.invalidPrefixPath, got \(error)")
                return
            }
        }
    }

    func testApplyGPUAccelWebViewsPolicyUsesWineRegAddWhenEngineProvidedAndFallsBackOnError() throws {
        let binDir = tempRoot.appendingPathComponent("mock-wine/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let logFile = tempRoot.appendingPathComponent("steam-reg.log")
        let mockWine = binDir.appendingPathComponent("wine")
        let mockWineserver = binDir.appendingPathComponent("wineserver")

        let wineScript = """
        #!/bin/sh
        printf 'WINE|%s\\n' "$*" >> "\(logFile.path)"
        exit 0
        """
        let wsScript = """
        #!/bin/sh
        printf 'WINESERVER|%s\\n' "$*" >> "\(logFile.path)"
        exit 0
        """
        try wineScript.write(to: mockWine, atomically: true, encoding: .utf8)
        try wsScript.write(to: mockWineserver, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockWine.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockWineserver.path)

        let prefix = tempRoot.appendingPathComponent("SteamRuntimeRegPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)

        let disabled = try SteamIsolationManager.applyGPUAccelWebViewsPolicy(
            prefixPath: prefix.path,
            disableGPUAccel: true,
            wineBinaryPath: mockWine.path,
            wineserverPath: mockWineserver.path
        )
        XCTAssertTrue(disabled)
        let enabled = try SteamIsolationManager.applyGPUAccelWebViewsPolicy(
            prefixPath: prefix.path,
            disableGPUAccel: false,
            wineBinaryPath: mockWine.path,
            wineserverPath: mockWineserver.path
        )
        XCTAssertFalse(enabled)

        let lines = try String(contentsOf: logFile, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        XCTAssertEqual(lines, [
            #"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViews /t REG_DWORD /d 0 /f"#,
            #"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViewsV3 /t REG_DWORD /d 0 /f"#,
            #"WINE|reg add HKCU\Software\Valve\Steam /v H264HWAccel /t REG_DWORD /d 0 /f"#,
            "WINESERVER|-w",
            #"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViews /t REG_DWORD /d 1 /f"#,
            #"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViewsV3 /t REG_DWORD /d 1 /f"#,
            #"WINE|reg add HKCU\Software\Valve\Steam /v H264HWAccel /t REG_DWORD /d 0 /f"#,
            "WINESERVER|-w",
        ])

        // When mock wine fails, applyGPUAccelWebViewsPolicy falls back to user.reg text write.
        let failingWine = binDir.appendingPathComponent("wine-fail")
        try "#!/bin/sh\nexit 1\n".write(to: failingWine, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failingWine.path)

        let fallbackResult = try SteamIsolationManager.applyGPUAccelWebViewsPolicy(
            prefixPath: prefix.path,
            disableGPUAccel: true,
            wineBinaryPath: failingWine.path
        )
        XCTAssertTrue(fallbackResult)
        XCTAssertTrue(SteamIsolationManager.isGPUAccelWebViewsDisabled(prefixPath: prefix.path))
    }

    func testPatchSteamWebHelperNeverWritesBuiltinAppDefaultsWhenGPUAccelEnabled() throws {
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent("SteamAccelVKFreshPfx", isDirectory: true)
        let steamRoot = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        try fm.createDirectory(at: steamRoot, withIntermediateDirectories: true)
        // Simulate freshly installed SteamSetup.exe before first-launch self-update (no bin/cef yet)
        try Data("MZ".utf8).write(to: steamRoot.appendingPathComponent("steam.exe"))
        // Pre-seed stale poisoned builtin entries to ensure patchSteamWebHelper actively strips them.
        let userRegURL = prefix.appendingPathComponent("user.reg")
        let poisoned = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides] 1700000000
        "d3d10core"="builtin"
        "d3d11"="builtin"
        "dxgi"="builtin"
        "custom_keep"="native"

        """
        try poisoned.write(to: userRegURL, atomically: true, encoding: .utf8)

        let res = try SteamIsolationManager.patchSteamWebHelper(
            prefixPath: prefix.path,
            mode: .inProcessDisableGPU,
            resumeUpdates: true,
            dxvkSources: nil,
            disableGPUAccelWebViews: false
        )
        XCTAssertFalse(res.dxvkIsolated)
        XCTAssertFalse(res.gpuAccelWebViewsDisabled)

        let updated = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(SteamIsolationManager.staleBuiltinSteamWebHelperOverrideKeys(in: updated), [])
        let appOverrides = WineRegistryEditor.readSectionValues(
            in: updated,
            section: SteamIsolationManager.appDefaultsSection
        )
        XCTAssertNil(appOverrides["d3d11"])
        XCTAssertNil(appOverrides["d3d10core"])
        XCTAssertNil(appOverrides["dxgi"])
        XCTAssertEqual(appOverrides["custom_keep"], "native")
        XCTAssertFalse(SteamIsolationManager.parseGPUAccelWebViewsDisabled(userReg: updated))
    }

    func testClearStaleBuiltinSteamWebHelperOverridesOfflineAndOnlinePreservesNativeBuiltin() throws {
        let prefix = tempRoot.appendingPathComponent("SteamHealPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let userRegURL = prefix.appendingPathComponent("user.reg")
        let poisoned = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides] 1700000000
        "d3d10core"="builtin"
        "d3d11"="b"
        "dxgi"="native,builtin"
        "winmm"="native"

        """
        try poisoned.write(to: userRegURL, atomically: true, encoding: .utf8)

        let detected = SteamIsolationManager.staleBuiltinSteamWebHelperOverrideKeys(in: poisoned)
        XCTAssertEqual(detected, ["d3d10core", "d3d11"])

        // 1. Online path via mock wine reg delete
        let binDir = tempRoot.appendingPathComponent("mock-bin-heal", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let logFile = tempRoot.appendingPathComponent("heal-reg.log")
        let mockWine = binDir.appendingPathComponent("wine")
        let mockWS = binDir.appendingPathComponent("wineserver")
        try "#!/bin/sh\nprintf 'WINE|%s\\n' \"$*\" >> \"\(logFile.path)\"\nexit 0\n"
            .write(to: mockWine, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nprintf 'WINESERVER|%s\\n' \"$*\" >> \"\(logFile.path)\"\nexit 0\n"
            .write(to: mockWS, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockWine.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockWS.path)

        let clearedOnline = try SteamIsolationManager.clearStaleBuiltinSteamWebHelperOverrides(
            prefixPath: prefix.path,
            wineBinaryPath: mockWine.path,
            wineserverPath: mockWS.path
        )
        XCTAssertEqual(clearedOnline, ["d3d10core", "d3d11"])
        let cmdLines = try String(contentsOf: logFile, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        XCTAssertEqual(cmdLines, [
            #"WINE|reg delete HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides /v d3d10core /f"#,
            #"WINE|reg delete HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides /v d3d11 /f"#,
            "WINESERVER|-w",
        ])

        // 2. Offline user.reg text cleanup strips builtin/b while preserving native,builtin and winmm
        let clearedOffline = try SteamIsolationManager.clearStaleBuiltinSteamWebHelperOverrides(
            prefixPath: prefix.path
        )
        XCTAssertEqual(clearedOffline, ["d3d10core", "d3d11"])
        let afterText = try String(contentsOf: userRegURL, encoding: .utf8)
        let remaining = WineRegistryEditor.readSectionValues(
            in: afterText,
            section: SteamIsolationManager.appDefaultsSection
        )
        XCTAssertNil(remaining["d3d10core"])
        XCTAssertNil(remaining["d3d11"])
        XCTAssertEqual(remaining["dxgi"], "native,builtin")
        XCTAssertEqual(remaining["winmm"], "native")

        // 3. Idempotent second pass is a no-op
        let secondPass = try SteamIsolationManager.clearStaleBuiltinSteamWebHelperOverrides(
            prefixPath: prefix.path
        )
        XCTAssertEqual(secondPass, [])
    }
}
