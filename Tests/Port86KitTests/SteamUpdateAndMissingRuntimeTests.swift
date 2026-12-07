import XCTest
@testable import Port86Kit

final class SteamUpdateAndMissingRuntimeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-steam-runtime-tests-\(UUID().uuidString)", isDirectory: true)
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

    private func makeDXVKSources() throws -> SteamDXVKSources {
        let dir = tempRoot.appendingPathComponent("dxvk-src", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pe = makeFakePE()
        for dll in ["d3d10core.dll", "d3d11.dll", "dxgi.dll"] {
            try pe.write(to: dir.appendingPathComponent(dll))
        }
        return SteamDXVKSources(
            d3d11: dir.appendingPathComponent("d3d11.dll"),
            d3d10core: dir.appendingPathComponent("d3d10core.dll"),
            dxgi: dir.appendingPathComponent("dxgi.dll")
        )
    }

    // MARK: - Steam Bootstrap & Update Inhibit Guard

    func testRefusesUpdateInhibitAndClearsStaleCfgWhenSteamUIMissing() throws {
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent("SteamFreshPfx", isDirectory: true)
        let steamRoot = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        try fm.createDirectory(at: steamRoot, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: steamRoot.appendingPathComponent("steam.exe"))

        XCTAssertFalse(SteamIsolationManager.hasSteamUI(steamRoot: steamRoot))
        XCTAssertFalse(SteamIsolationManager.isBootstrapComplete(steamRoot: steamRoot))

        // Direct applySteamCfgUpdatePolicy(paused: true) must NOT write BootStrapperInhibitAll=enable.
        try SteamIsolationManager.applySteamCfgUpdatePolicy(steamRoot: steamRoot, paused: true)
        XCTAssertFalse(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))
        XCTAssertFalse(fm.fileExists(atPath: steamRoot.appendingPathComponent("Steam.cfg").path))

        // Plant a stale Steam.cfg with inhibit directives and verify clearUpdateInhibitIfSteamUIMissing removes the file.
        let cfgURL = steamRoot.appendingPathComponent("Steam.cfg")
        try "BootStrapperInhibitAll=enable\nBootStrapperForceSelfUpdate=disable\n"
            .write(to: cfgURL, atomically: true, encoding: .utf8)
        XCTAssertTrue(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))

        let cleared = try SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRoot)
        XCTAssertTrue(cleared)
        XCTAssertFalse(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))
        XCTAssertFalse(fm.fileExists(atPath: cfgURL.path))

        // If Steam.cfg also contains substantive lines, only inhibit lines are removed.
        try "BootStrapperInhibitAll=Enable\nClientBrowserAuth=1\n"
            .write(to: cfgURL, atomically: true, encoding: .utf8)
        let clearedWithKeep = try SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRoot)
        XCTAssertTrue(clearedWithKeep)
        XCTAssertFalse(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))
        let remaining = try String(contentsOf: cfgURL, encoding: .utf8)
        XCTAssertEqual(remaining, "ClientBrowserAuth=1\n")

        // Calling patchSteamWebHelper before steamui.dll exists must neither pause updates nor deploy DXVK.
        let sources = try makeDXVKSources()
        let res = try SteamIsolationManager.patchSteamWebHelper(
            prefixPath: prefix.path,
            mode: .inProcessDisableGPU,
            resumeUpdates: false,
            dxvkSources: sources
        )
        XCTAssertFalse(res.dxvkIsolated)
        XCTAssertFalse(res.updatesPaused)
        XCTAssertTrue(res.cefDirs.isEmpty)
        XCTAssertFalse(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))
    }

    func testAllowsIsolationAndUpdatePauseOnceSteamUIAndCEFExist() throws {
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent("SteamReadyPfx", isDirectory: true)
        let steamRoot = prefix.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        let cefDir = steamRoot.appendingPathComponent("bin/cef/cef.win7x64", isDirectory: true)
        try fm.createDirectory(at: steamRoot, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: steamRoot.appendingPathComponent("steam.exe"))
        try Data("MZ".utf8).write(to: steamRoot.appendingPathComponent("SteamUI.dll"))

        // steamui.dll exists, but bin/cef is not yet downloaded: bootstrap is still incomplete.
        XCTAssertTrue(SteamIsolationManager.hasSteamUI(steamRoot: steamRoot))
        XCTAssertFalse(SteamIsolationManager.isBootstrapComplete(steamRoot: steamRoot))

        let sources = try makeDXVKSources()
        let preCEF = try SteamIsolationManager.patchSteamWebHelper(
            prefixPath: prefix.path,
            mode: .inProcessDisableGPU,
            resumeUpdates: false,
            dxvkSources: sources
        )
        XCTAssertFalse(preCEF.dxvkIsolated)
        XCTAssertFalse(preCEF.updatesPaused)
        XCTAssertFalse(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))

        // Once bin/cef/cef.win7x64/steamwebhelper.exe is also present, full isolation & pause succeed.
        try fm.createDirectory(at: cefDir, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: cefDir.appendingPathComponent("steamwebhelper.exe"))
        XCTAssertTrue(SteamIsolationManager.isBootstrapComplete(steamRoot: steamRoot))

        let ready = try SteamIsolationManager.patchSteamWebHelper(
            prefixPath: prefix.path,
            mode: .inProcessDisableGPU,
            resumeUpdates: false,
            dxvkSources: sources
        )
        XCTAssertTrue(ready.dxvkIsolated)
        XCTAssertTrue(ready.updatesPaused)
        XCTAssertEqual(
            ready.cefDirs.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
            [cefDir.resolvingSymlinksInPath().path]
        )
        XCTAssertTrue(SteamIsolationManager.isDXVKIsolated(prefixPath: prefix.path))
        XCTAssertTrue(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))

        // Once steamui.dll exists, clearUpdateInhibitIfSteamUIMissing must leave Steam.cfg untouched.
        let clearedAfterReady = try SteamIsolationManager.clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRoot)
        XCTAssertFalse(clearedAfterReady)
        XCTAssertTrue(SteamIsolationManager.steamCfgHasUpdateInhibit(steamRoot: steamRoot))
    }

    func testLocateDXVKSourcesDiscoversVersionedDXVKUpstreamViaCurrentJSONAndSubdirScan() throws {
        let fm = FileManager.default
        let pe = makeFakePE()

        // Case 1: current.json points to DXVK-Upstream/v3.2/x64
        let layersDir = tempRoot.appendingPathComponent("Layers", isDirectory: true)
        let upstreamDir = layersDir.appendingPathComponent("DXVK-Upstream", isDirectory: true)
        let v32Dir = upstreamDir.appendingPathComponent("v3.2", isDirectory: true)
        let v32x64 = v32Dir.appendingPathComponent("x64", isDirectory: true)
        try fm.createDirectory(at: v32x64, withIntermediateDirectories: true)
        for dll in ["d3d10core.dll", "d3d11.dll", "dxgi.dll"] {
            try pe.write(to: v32x64.appendingPathComponent(dll))
        }
        let currentJSON: [String: Any] = [
            "kind": "dxvk_upstream",
            "version": "v3.2",
            "path": v32Dir.path,
            "installed_at": 1_760_000_000,
        ]
        let currentData = try JSONSerialization.data(withJSONObject: currentJSON, options: [.sortedKeys])
        try currentData.write(to: upstreamDir.appendingPathComponent("current.json"))

        let viaCurrent = SteamIsolationManager.locateDXVKSources(layersDir: layersDir)
        XCTAssertEqual(viaCurrent?.d3d11.path, v32x64.appendingPathComponent("d3d11.dll").standardizedFileURL.path)
        XCTAssertEqual(viaCurrent?.d3d10core.path, v32x64.appendingPathComponent("d3d10core.dll").standardizedFileURL.path)
        XCTAssertEqual(viaCurrent?.dxgi.path, v32x64.appendingPathComponent("dxgi.dll").standardizedFileURL.path)

        // Case 2: No current.json; fallback scans v* subdirectories and prefers highest version
        let layersNoCurrent = tempRoot.appendingPathComponent("LayersFallback", isDirectory: true)
        let v26x64 = layersNoCurrent.appendingPathComponent("DXVK-Upstream/v2.6/x64", isDirectory: true)
        let v34x64 = layersNoCurrent.appendingPathComponent("DXVK-Upstream/v3.4/x64", isDirectory: true)
        try fm.createDirectory(at: v26x64, withIntermediateDirectories: true)
        try fm.createDirectory(at: v34x64, withIntermediateDirectories: true)
        for dll in ["d3d10core.dll", "d3d11.dll", "dxgi.dll"] {
            try pe.write(to: v26x64.appendingPathComponent(dll))
            try pe.write(to: v34x64.appendingPathComponent(dll))
        }

        let viaScan = SteamIsolationManager.locateDXVKSources(layersDir: layersNoCurrent)
        XCTAssertEqual(viaScan?.d3d11.path, v34x64.appendingPathComponent("d3d11.dll").standardizedFileURL.path)
        XCTAssertEqual(viaScan?.d3d10core.path, v34x64.appendingPathComponent("d3d10core.dll").standardizedFileURL.path)
        XCTAssertEqual(viaScan?.dxgi.path, v34x64.appendingPathComponent("dxgi.dll").standardizedFileURL.path)
    }

    // MARK: - MissingRuntimeDetector Tests

    func testDetectsAllRequiredMissingDLLPatterns() {
        let sampleLog = """
        0024:err:module:import_dll Library vcruntime140.dll (which is needed by L"C:\\\\app.exe") not found
        0024:err:module:import_dll Library vcruntime140_1.dll (which is needed by L"C:\\\\app.exe") not found
        0024:err:module:import_dll Library msvcp140.dll (which is needed by L"C:\\\\app.exe") not found
        0024:err:module:import_dll Library mfc140u.dll (which is needed by L"C:\\\\app.exe") not found
        0024:err:module:import_dll Library concrt140.dll not found
        0024:err:module:import_dll Library vcomp140.dll not found
        0024:err:module:import_dll Library api-ms-win-crt-runtime-l1-1-0.dll not found
        Failed to load mfc120u.dll
        cannot open msvcr120.dll
        Could not load msvcp120.dll
        Error 0xc0000135 loading mfc100.dll
        missing msvcr100.dll
        0024:err:module:import_dll Library D3DCOMPILER_47.DLL not found
        0024:err:module:import_dll Library d3dcompiler_43.dll not found
        0024:err:module:import_dll Library d3dx9_43.dll not found
        0024:err:module:import_dll Library d3dx10_43.dll not found
        0024:err:module:import_dll Library d3dx11_43.dll not found
        Failed to load xinput1_3.dll
        cannot open xinput1_4.dll
        Could not load xinput9_1_0.dll
        0024:err:module:import_dll Library mfplat.dll not found
        0024:err:module:import_dll Library mfreadwrite.dll not found
        0024:err:module:import_dll Library riched20.dll not found
        0024:err:module:import_dll Library riched32.dll not found
        0024:err:module:import_dll Library gdiplus.dll not found
        0024:err:module:import_dll Library mscoree.dll not found
        0024:err:module:import_dll Library vcruntime140.dll (duplicate) not found
        """

        let detected = MissingRuntimeDetector.detect(in: sampleLog)
        let expectedPairs: [(String, String)] = [
            ("vcruntime140.dll", "vcrun2022"),
            ("vcruntime140_1.dll", "vcrun2022"),
            ("msvcp140.dll", "vcrun2022"),
            ("mfc140u.dll", "vcrun2022"),
            ("concrt140.dll", "vcrun2022"),
            ("vcomp140.dll", "vcrun2022"),
            ("api-ms-win-crt-runtime-l1-1-0.dll", "vcrun2022"),
            ("mfc120u.dll", "vcrun2013"),
            ("msvcr120.dll", "vcrun2013"),
            ("msvcp120.dll", "vcrun2013"),
            ("mfc100.dll", "vcrun2010"),
            ("msvcr100.dll", "vcrun2010"),
            ("d3dcompiler_47.dll", "d3dcompiler_47"),
            ("d3dcompiler_43.dll", "d3dcompiler_43"),
            ("d3dx9_43.dll", "d3dx9"),
            ("d3dx10_43.dll", "d3dx11_43"),
            ("d3dx11_43.dll", "d3dx11_43"),
            ("xinput1_3.dll", "xinput"),
            ("xinput1_4.dll", "xinput"),
            ("xinput9_1_0.dll", "xinput"),
            ("mfplat.dll", "mf"),
            ("mfreadwrite.dll", "mf"),
            ("riched20.dll", "riched20"),
            ("riched32.dll", "riched20"),
            ("gdiplus.dll", "gdiplus"),
            ("mscoree.dll", "dotnet48"),
        ]

        XCTAssertEqual(detected.count, expectedPairs.count)
        for (idx, expected) in expectedPairs.enumerated() {
            XCTAssertEqual(detected[idx].dllName, expected.0)
            XCTAssertEqual(detected[idx].verb, expected.1)
        }
    }

    func testAbnormalExitDetectionAndNoiseFiltering() {
        let noiseLog = """
        0024:fixme:ntdll:NtQuerySystemInformation info_class SYSTEM_PERFORMANCE_INFORMATION
        0024:trace:loaddll:build_module Loaded L"C:\\\\windows\\\\system32\\\\vcruntime140.dll"
        0024:fixme:msvcp140:something_stub stub
        0024:info: d3dx9_43.dll initialized successfully
        0024:err:module:import_dll Library vcruntime140_installer.exe not found
        """
        XCTAssertTrue(MissingRuntimeDetector.detect(in: noiseLog).isEmpty)
        XCTAssertTrue(MissingRuntimeDetector.detectOnAbnormalExit(log: noiseLog, exitCode: 53).isEmpty)

        let crashLog = """
        0024:err:module:import_dll Library d3dx9.dll (which is needed by L"C:\\\\game.exe") not found
        0024:err:module:LdrInitializeThunk Main exe initialization for L"C:\\\\game.exe" failed, status c0000135
        """
        XCTAssertTrue(MissingRuntimeDetector.detectOnAbnormalExit(log: crashLog, exitCode: 0).isEmpty)

        let abnormal = MissingRuntimeDetector.detectOnAbnormalExit(log: crashLog, exitCode: 53)
        XCTAssertEqual(abnormal.count, 1)
        XCTAssertEqual(abnormal.first?.dllName, "d3dx9.dll")
        XCTAssertEqual(abnormal.first?.verb, "d3dx9")
    }
}
