import Foundation
import XCTest
@testable import VulmetKit

final class WineRegistryCommandTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-regcmd-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    private func makeExecutableScript(at url: URL, body: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testCommandPlanBuildersEmitExactWinecfgAndRegAddArguments() throws {
        for ver in ["win11", "win10", "win81", "win7", "winxp"] {
            let (spec, plan) = try WineRegistryCommandPlan.winverPlan(version: ver)
            XCTAssertEqual(spec.id, ver)
            XCTAssertEqual(plan.wineInvocations, [["winecfg", "-v", ver]])
            XCTAssertTrue(plan.flushWithWineserver)
        }
        XCTAssertThrowsError(try WineRegistryCommandPlan.winverPlan(version: "win95")) { err in
            guard case WineRegistryError.unsupportedWindowsVersion = err else {
                XCTFail("Expected unsupportedWindowsVersion, got \(err)")
                return
            }
        }

        let dpiPlan = WineRegistryCommandPlan.dpiPlan(dpi: 144)
        XCTAssertEqual(dpiPlan.wineInvocations, [
            ["reg", "add", #"HKCU\Control Panel\Desktop"#, "/v", "LogPixels", "/t", "REG_DWORD", "/d", "144", "/f"],
            ["reg", "add", #"HKLM\System\CurrentControlSet\Hardware Profiles\Current\Software\Fonts"#, "/v", "LogPixels", "/t", "REG_DWORD", "/d", "144", "/f"],
        ])
        XCTAssertTrue(dpiPlan.flushWithWineserver)

        // Clamping boundaries
        XCTAssertEqual(WineRegistryCommandPlan.dpiPlan(dpi: 32).wineInvocations[0][8], "72")
        XCTAssertEqual(WineRegistryCommandPlan.dpiPlan(dpi: 999).wineInvocations[0][8], "384")

        let retinaOn = WineRegistryCommandPlan.retinaModePlan(enabled: true, dpi: 144)
        XCTAssertEqual(retinaOn.wineInvocations, [
            ["reg", "add", #"HKCU\Software\Wine\Mac Driver"#, "/v", "RetinaMode", "/t", "REG_SZ", "/d", "Y", "/f"],
            ["reg", "add", #"HKCU\Control Panel\Desktop"#, "/v", "LogPixels", "/t", "REG_DWORD", "/d", "144", "/f"],
            ["reg", "add", #"HKLM\System\CurrentControlSet\Hardware Profiles\Current\Software\Fonts"#, "/v", "LogPixels", "/t", "REG_DWORD", "/d", "144", "/f"],
        ])
        let retinaOff = WineRegistryCommandPlan.retinaModePlan(enabled: false, dpi: 96)
        XCTAssertEqual(retinaOff.wineInvocations[0], [
            "reg", "add", #"HKCU\Software\Wine\Mac Driver"#, "/v", "RetinaMode", "/t", "REG_SZ", "/d", "N", "/f",
        ])

        let (parsed, overridesPlan) = try WineRegistryCommandPlan.dllOverridesPlan(
            specifications: "d3d11.dll=native,builtin;winevulkan="
        )
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(overridesPlan.wineInvocations, [
            ["reg", "add", #"HKCU\Software\Wine\DllOverrides"#, "/v", "d3d11", "/t", "REG_SZ", "/d", "native,builtin", "/f"],
            ["reg", "add", #"HKCU\Software\Wine\DllOverrides"#, "/v", "winevulkan", "/t", "REG_SZ", "/d", "", "/f"],
        ])

        XCTAssertEqual(
            WineRegistryCommandPlan.gpuAccelWebViewsPlan(disableGPUAccel: true).wineInvocations,
            [
                ["reg", "add", #"HKCU\Software\Valve\Steam"#, "/v", "GPUAccelWebViews", "/t", "REG_DWORD", "/d", "0", "/f"],
                ["reg", "add", #"HKCU\Software\Valve\Steam"#, "/v", "GPUAccelWebViewsV3", "/t", "REG_DWORD", "/d", "0", "/f"],
            ]
        )
        XCTAssertEqual(
            WineRegistryCommandPlan.gpuAccelWebViewsPlan(disableGPUAccel: false).wineInvocations,
            [
                ["reg", "add", #"HKCU\Software\Valve\Steam"#, "/v", "GPUAccelWebViews", "/t", "REG_DWORD", "/d", "1", "/f"],
                ["reg", "add", #"HKCU\Software\Valve\Steam"#, "/v", "GPUAccelWebViewsV3", "/t", "REG_DWORD", "/d", "1", "/f"],
            ]
        )
    }

    func testBuildCleanEnvironmentStripsMoltenVKAndAccelVKICD() {
        let dirtyBase: [String: String] = [
            "VK_ICD_FILENAMES": "/opt/Layers/AccelVK/accelvk_icd.json",
            "VK_DRIVER_FILES": "/opt/Layers/AccelVK/accelvk_icd.json",
            "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS": "0",
            "ACCELVK_WSI_STATS": "1",
            "WINEDLLPATH": "/opt/D3DMetal/x86_64-windows",
            "WINEMSYNC": "1",
            "DISPLAY": ":0",
            "DYLD_FALLBACK_LIBRARY_PATH": "/opt/fw/moltenvkcx:/opt/Layers/AccelVK/v1:/usr/local/lib",
        ]

        let env = WineRegistryCommandRunner.buildCleanEnvironment(
            prefixPath: "/tmp/port86-pfx",
            wineRoot: "/opt/winecx/engine",
            frameworksDir: "/opt/runtime/WineNoMVK-abc",
            baseEnv: dirtyBase
        )

        XCTAssertEqual(env["WINEPREFIX"], "/tmp/port86-pfx")
        XCTAssertEqual(env["WINEDLLOVERRIDES"], "mscoree,mshtml=")
        XCTAssertEqual(env["DISPLAY"], "")
        XCTAssertEqual(env["WINEDEBUG"], "-all")
        XCTAssertEqual(env["WINE_D3D_CONFIG"], "renderer=gl")
        XCTAssertNil(env["VK_ICD_FILENAMES"])
        XCTAssertNil(env["VK_DRIVER_FILES"])
        XCTAssertNil(env["MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"])
        XCTAssertNil(env["ACCELVK_WSI_STATS"])
        XCTAssertNil(env["WINEDLLPATH"])
        XCTAssertNil(env["WINEMSYNC"])

        let dyld = env["DYLD_FALLBACK_LIBRARY_PATH"] ?? ""
        XCTAssertTrue(dyld.contains("/opt/winecx/engine/lib64/wine/x86_64-unix"))
        XCTAssertTrue(dyld.contains("/opt/winecx/engine/lib"))
        XCTAssertTrue(dyld.contains("/opt/runtime/WineNoMVK-abc"))
        XCTAssertTrue(dyld.contains("/usr/local/lib"))
        XCTAssertTrue(dyld.contains("/usr/lib"))
        XCTAssertFalse(dyld.localizedCaseInsensitiveContains("moltenvk"))
        XCTAssertFalse(dyld.localizedCaseInsensitiveContains("accelvk"))
    }

    func testRuntimeCommandsExecuteMockWineAndWineserverFlush() throws {
        let engineRoot = tempRoot.appendingPathComponent("engine", isDirectory: true)
        let binDir = engineRoot.appendingPathComponent("bin", isDirectory: true)
        let fwDir = tempRoot.appendingPathComponent("frameworks-clean", isDirectory: true)
        let prefixDir = tempRoot.appendingPathComponent("prefix", isDirectory: true)
        let logFile = tempRoot.appendingPathComponent("invocations.log")
        try FileManager.default.createDirectory(at: fwDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefixDir, withIntermediateDirectories: true)

        // Seed legacy .port86-prefix.json to verify dual-read + single-write (.vulmet-prefix.json) sync on runtime path.
        let legacyMetaURL = prefixDir.appendingPathComponent(".port86-prefix.json")
        try #"{"winver":"win10"}"#.write(to: legacyMetaURL, atomically: true, encoding: .utf8)

        let wineBin = binDir.appendingPathComponent("wine")
        let wineserverBin = binDir.appendingPathComponent("wineserver")

        let mockWineScript = """
        #!/bin/sh
        printf 'WINE|PREFIX=%s|OVR=%s|DISP=%s|DBG=%s|ICD=%s|ARGS=%s\\n' \
          "$WINEPREFIX" "$WINEDLLOVERRIDES" "$DISPLAY" "$WINEDEBUG" "${VK_ICD_FILENAMES:-NONE}" "$*" >> "\(logFile.path)"
        exit 0
        """
        let mockWineserverScript = """
        #!/bin/sh
        printf 'WINESERVER|PREFIX=%s|ARGS=%s\\n' "$WINEPREFIX" "$*" >> "\(logFile.path)"
        exit 0
        """
        try makeExecutableScript(at: wineBin, body: mockWineScript)
        try makeExecutableScript(at: wineserverBin, body: mockWineserverScript)

        let spec = try WineRegistryEditor.applyWinver(
            prefixPath: prefixDir.path,
            version: "win11",
            wineBinaryPath: wineBin.path,
            wineserverPath: wineserverBin.path,
            frameworksDir: fwDir.path
        )
        XCTAssertEqual(spec.id, "win11")
        let vulmetMetaURL = prefixDir.appendingPathComponent(".vulmet-prefix.json")
        let metaData = try Data(contentsOf: vulmetMetaURL)
        let metaJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: metaData) as? [String: Any])
        XCTAssertEqual(metaJSON["winver"] as? String, "win11")
        XCTAssertEqual(WineFontManager.readPrefixMetadata(root: prefixDir)["winver"] as? String, "win11")

        try WineRegistryEditor.applyDPI(
            prefixPath: prefixDir.path,
            dpi: 144,
            wineBinaryPath: wineBin.path,
            wineserverPath: wineserverBin.path,
            frameworksDir: fwDir.path
        )
        try WineRegistryEditor.applyRetinaMode(
            prefixPath: prefixDir.path,
            enabled: true,
            dpi: 192,
            wineBinaryPath: wineBin.path,
            wineserverPath: wineserverBin.path,
            frameworksDir: fwDir.path
        )
        let applied = try WineRegistryEditor.applyDLLOverrides(
            prefixPath: prefixDir.path,
            specifications: "d3d12=native,builtin;dxgi=native,builtin",
            wineBinaryPath: wineBin.path,
            wineserverPath: wineserverBin.path,
            frameworksDir: fwDir.path
        )
        XCTAssertEqual(applied, ["d3d12": "native,builtin", "dxgi": "native,builtin"])

        let lines = try String(contentsOf: logFile, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }

        let expectedPrefix = prefixDir.standardizedFileURL.path
        let envTag = "PREFIX=\(expectedPrefix)|OVR=mscoree,mshtml=|DISP=|DBG=-all|ICD=NONE"
        XCTAssertEqual(lines, [
            "WINE|\(envTag)|ARGS=winecfg -v win11",
            "WINESERVER|PREFIX=\(expectedPrefix)|ARGS=-w",
            "WINE|\(envTag)|ARGS=reg add HKCU\\Control Panel\\Desktop /v LogPixels /t REG_DWORD /d 144 /f",
            "WINE|\(envTag)|ARGS=reg add HKLM\\System\\CurrentControlSet\\Hardware Profiles\\Current\\Software\\Fonts /v LogPixels /t REG_DWORD /d 144 /f",
            "WINESERVER|PREFIX=\(expectedPrefix)|ARGS=-w",
            "WINE|\(envTag)|ARGS=reg add HKCU\\Software\\Wine\\Mac Driver /v RetinaMode /t REG_SZ /d Y /f",
            "WINE|\(envTag)|ARGS=reg add HKCU\\Control Panel\\Desktop /v LogPixels /t REG_DWORD /d 192 /f",
            "WINE|\(envTag)|ARGS=reg add HKLM\\System\\CurrentControlSet\\Hardware Profiles\\Current\\Software\\Fonts /v LogPixels /t REG_DWORD /d 192 /f",
            "WINESERVER|PREFIX=\(expectedPrefix)|ARGS=-w",
            "WINE|\(envTag)|ARGS=reg add HKCU\\Software\\Wine\\DllOverrides /v d3d12 /t REG_SZ /d native,builtin /f",
            "WINE|\(envTag)|ARGS=reg add HKCU\\Software\\Wine\\DllOverrides /v dxgi /t REG_SZ /d native,builtin /f",
            "WINESERVER|PREFIX=\(expectedPrefix)|ARGS=-w",
        ])
    }

    func testRuntimeCommandFailureFallsBackCleanlyToTextRegistryEditor() throws {
        let binDir = tempRoot.appendingPathComponent("failing-engine/bin", isDirectory: true)
        let failingWine = binDir.appendingPathComponent("wine")
        try makeExecutableScript(at: failingWine, body: "#!/bin/sh\nexit 1\n")

        let prefixDir = tempRoot.appendingPathComponent("fallback-prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        try "WINE REGISTRY Version 2\n".write(
            to: prefixDir.appendingPathComponent("system.reg"),
            atomically: true,
            encoding: .utf8
        )

        try WineRegistryEditor.applyDPI(prefixPath: prefixDir.path, dpi: 120, wineBinaryPath: failingWine.path)
        try WineRegistryEditor.applyRetinaMode(prefixPath: prefixDir.path, enabled: true, dpi: 144, wineBinaryPath: failingWine.path)
        _ = try WineRegistryEditor.applyWinver(prefixPath: prefixDir.path, version: "win11", wineBinaryPath: failingWine.path)
        _ = try WineRegistryEditor.applyDLLOverrides(
            prefixPath: prefixDir.path,
            specifications: "d3d11=native,builtin;dxgi=native,builtin",
            wineBinaryPath: failingWine.path
        )

        let userReg = try String(contentsOf: prefixDir.appendingPathComponent("user.reg"), encoding: .utf8)
        let sysReg = try String(contentsOf: prefixDir.appendingPathComponent("system.reg"), encoding: .utf8)

        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: userReg, section: "[Software\\\\Wine\\\\Mac Driver]", key: "\"RetinaMode\""),
            "\"Y\""
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: userReg, section: "[Control Panel\\\\Desktop]", key: "\"LogPixels\""),
            "dword:00000090"
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: sysReg,
                section: "[System\\\\CurrentControlSet\\\\Hardware Profiles\\\\Current\\\\Software\\\\Fonts]",
                key: "\"LogPixels\""
            ),
            "dword:00000090"
        )
        XCTAssertEqual(WineRegistryEditor.parseWinver(userReg: userReg, systemReg: sysReg), "win11")
        let overrides = WineRegistryEditor.readSectionValues(in: userReg, section: "[Software\\\\Wine\\\\DllOverrides]")
        XCTAssertEqual(overrides["d3d11"], "native,builtin")
        XCTAssertEqual(overrides["dxgi"], "native,builtin")
    }

    func testEngineConfigRejectsCrossOverAppPath() {
        XCTAssertNil(
            WineRegistryEngineConfig.resolve(
                wineBinaryPath: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine"
            )
        )
    }

    func testSyncDisplayDriverMetadataSupplementsAMDProviderAndReleaseKeysIdempotently() throws {
        let prefix = tempRoot.appendingPathComponent("gpu-meta-prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let initialSystemReg = """
        WINE REGISTRY Version 2

        [System\\\\ControlSet001\\\\Control\\\\Class\\\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\\\0000] 1797001313
        "DriverDate"="12-11-2026"
        "DriverDesc"="AMD Radeon RX 6700 XT"
        "DriverVersion"="35.0.21025.1024"
        "RadeonSoftwareEdition"="AMD Software: Adrenalin Edition"
        "RadeonSoftwareVersion"="28.10.10"

        """
        let sysRegURL = prefix.appendingPathComponent("system.reg")
        try initialSystemReg.write(to: sysRegURL, atomically: true, encoding: .utf8)

        let added = try WineRegistryEditor.syncDisplayDriverMetadata(
            prefixPath: prefix.path,
            isAccelVK: true
        )
        XCTAssertTrue(added.contains("ProviderName"))
        XCTAssertTrue(added.contains("Catalyst_Version"))
        XCTAssertTrue(added.contains("ReleaseVersion"))
        XCTAssertFalse(added.contains("DriverVersion"), "Must not overwrite existing DriverVersion")
        XCTAssertFalse(added.contains("RadeonSoftwareVersion"), "Must not overwrite existing RadeonSoftwareVersion")

        let updatedText = try String(contentsOf: sysRegURL, encoding: .utf8)
        let classVals = WineRegistryEditor.readSectionValues(
            in: updatedText,
            section: WineRegistryEditor.displayClass0000Section
        )
        XCTAssertEqual(classVals["ProviderName"], "Advanced Micro Devices, Inc.")
        XCTAssertEqual(classVals["DriverVersion"], "35.0.21025.1024")
        XCTAssertEqual(classVals["RadeonSoftwareVersion"], "28.10.10")
        XCTAssertEqual(classVals["Catalyst_Version"], "28.10.10")
        XCTAssertEqual(classVals["ReleaseVersion"], "28.10.10.01-261211a-AMD-Software-Adrenalin-Edition")
        let cbtVals = WineRegistryEditor.readSectionValues(
            in: updatedText,
            section: WineRegistryEditor.atiTechnologiesCBTSection
        )
        XCTAssertEqual(cbtVals["ReleaseVersion"], "28.10.10.01-261211a-AMD-Software-Adrenalin-Edition")

        // Second run must be a no-op
        let secondRun = try WineRegistryEditor.syncDisplayDriverMetadata(
            prefixPath: prefix.path,
            isAccelVK: true
        )
        XCTAssertTrue(secondRun.isEmpty)

        // NVIDIA adapter must never receive AMD keys
        let nvidiaReg = """
        WINE REGISTRY Version 2

        [System\\\\ControlSet001\\\\Control\\\\Class\\\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\\\0000] 1797001313
        "DriverDesc"="NVIDIA GeForce RTX 4080"
        "DriverVersion"="35.0.15.6094"

        """
        let nvMissing = WineRegistryEditor.missingDisplayDriverMetadata(in: nvidiaReg, isAccelVK: false)
        XCTAssertEqual(nvMissing.map(\.valueName), ["ProviderName"])
        XCTAssertEqual(nvMissing.first?.data, "NVIDIA")
    }

    func testEnsureCrashDialogDisabledWritesZeroWhenAbsentAndRespectsExplicitOverride() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent("port86-winedbg-\(UUID().uuidString)")
        try fm.createDirectory(at: prefix, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: prefix) }

        let userRegURL = prefix.appendingPathComponent("user.reg")
        try """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\WineDbg] 1796955205

        """.write(to: userRegURL, atomically: true, encoding: .utf8)

        let first = try WineRegistryEditor.ensureCrashDialogDisabled(prefixPath: prefix.path)
        XCTAssertTrue(first)
        let textAfterFirst = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: textAfterFirst,
                section: WineRegistryEditor.wineDbgSection,
                key: "\"ShowCrashDialog\""
            ),
            "dword:00000000"
        )

        // Second run is a no-op
        let second = try WineRegistryEditor.ensureCrashDialogDisabled(prefixPath: prefix.path)
        XCTAssertFalse(second)

        // Explicit user override ("dword:00000001") is preserved
        try """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\WineDbg] 1796955205
        "ShowCrashDialog"=dword:00000001

        """.write(to: userRegURL, atomically: true, encoding: .utf8)
        let third = try WineRegistryEditor.ensureCrashDialogDisabled(prefixPath: prefix.path)
        XCTAssertFalse(third)
    }
}
