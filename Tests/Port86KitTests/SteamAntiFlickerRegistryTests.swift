import Foundation
import XCTest
@testable import Port86Kit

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
                    ["-forcedesktopscaling", "1.5", "-language", "schinese", "-silent", "-applaunch", "570"]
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
            "WINESERVER|-w",
            #"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViews /t REG_DWORD /d 1 /f"#,
            #"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViewsV3 /t REG_DWORD /d 1 /f"#,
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
}
