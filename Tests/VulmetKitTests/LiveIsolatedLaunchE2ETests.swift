import CoreGraphics
import Foundation
import XCTest
@testable import VulmetKit

final class LiveIsolatedLaunchE2ETests: XCTestCase {
    func testLiveVCRun2022SteamInstallAndCancel() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VULMET_LIVE_INSTALL_E2E"] == "1" || env["PORT86_LIVE_INSTALL_E2E"] == "1" else {
            throw XCTSkip("Set VULMET_LIVE_INSTALL_E2E=1 to run real vcrun2022 + SteamSetup.exe + cancel verification.")
        }

        let fm = FileManager.default
        let supportDir = VulmetPaths.supportDirectory()
        let enginePkg = supportDir.appendingPathComponent("Engines/winecx-26.3-r35", isDirectory: true)
        let engineRoot = enginePkg.appendingPathComponent("engine", isDirectory: true)
        let engineFW = enginePkg.appendingPathComponent("frameworks", isDirectory: true)
        let wineBin = engineRoot.appendingPathComponent("bin/wine").path
        let wineserverBin = engineRoot.appendingPathComponent("bin/wineserver").path
        XCTAssertTrue(fm.isExecutableFile(atPath: wineBin), "Missing WineCX binary at \(wineBin)")

        let sandbox = URL(fileURLWithPath: "/tmp/port86-live-verify-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let prefixDir = sandbox.appendingPathComponent("prefix", isDirectory: true)
        let cancelPrefixDir = sandbox.appendingPathComponent("prefix-cancel", isDirectory: true)
        let runtimeCacheDir = sandbox.appendingPathComponent("runtime-cache", isDirectory: true)
        let downloadDir = sandbox.appendingPathComponent("downloads", isDirectory: true)
        try fm.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cancelPrefixDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: downloadDir, withIntermediateDirectories: true)

        defer {
            for p in [prefixDir.path, cancelPrefixDir.path] {
                var killEnv = ProcessInfo.processInfo.environment
                killEnv["WINEPREFIX"] = p
                _ = runSync(executable: wineserverBin, arguments: ["-k"], env: killEnv, timeoutSec: 8)
            }
            try? fm.removeItem(at: sandbox)
        }

        func downloadWithFallback(url: URL, to dest: URL, preferDirectFirst: Bool) throws -> TimeInterval {
            let t0 = Date()
            let proxyArgs = ["-fsSL", "--max-time", "120", "-x", "http://127.0.0.1:7890", "-o", dest.path, url.absoluteString]
            let directArgs = ["-fsSL", "--max-time", "120", "-o", dest.path, url.absoluteString]
            let first = preferDirectFirst ? directArgs : proxyArgs
            let second = preferDirectFirst ? proxyArgs : directArgs
            var res = runSync(executable: "/usr/bin/curl", arguments: first, env: ProcessInfo.processInfo.environment, timeoutSec: 130)
            if res.code != 0 {
                res = runSync(executable: "/usr/bin/curl", arguments: second, env: ProcessInfo.processInfo.environment, timeoutSec: 130)
            }
            XCTAssertEqual(res.code, 0, "Download failed for \(url.absoluteString): \(res.output)")
            return Date().timeIntervalSince(t0)
        }

        // 1. Initialize isolated prefix
        let bootStart = Date()
        let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engineRoot.path,
            frameworksDir: engineFW.path,
            prefixPath: prefixDir.path,
            userDLLOverrides: ["mscoree": "", "mshtml": ""],
            baseEnv: ProcessInfo.processInfo.environment
        ))
        let bootRes = runSync(executable: wineBin, arguments: ["wineboot", "--init"], env: bootEnv, timeoutSec: 45)
        XCTAssertEqual(bootRes.code, 0, "wineboot --init failed: \(bootRes.output)")
        _ = runSync(executable: wineserverBin, arguments: ["-w"], env: bootEnv, timeoutSec: 20)
        let bootElapsed = Date().timeIntervalSince(bootStart)
        print(String(format: "[LIVE_VERIFY] wineboot_init exit=%d elapsed=%.2fs prefix=%@", bootRes.code, bootElapsed, prefixDir.path))

        // Prepare MoltenVK-free .wine environment with WINEDEBUG=-vulkan
        let cleanFW = try IsolatedAccelVKRuntimeBuilder.prepareMoltenVKFreeFrameworks(
            sourceFrameworksDir: engineFW.path,
            cacheBaseDir: runtimeCacheDir
        )
        let wineEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engineRoot.path,
            frameworksDir: cleanFW,
            prefixPath: prefixDir.path,
            userDLLOverrides: ["mscoree": "", "mshtml": ""],
            baseEnv: ProcessInfo.processInfo.environment
        ))
        XCTAssertTrue((wineEnv["WINEDEBUG"] ?? "").contains("-vulkan"))

        // 2. Native vcrun2022 E2E (real Microsoft CDN download + PE validation + silent x64/x86 install)
        let vcStart = Date()
        let vcPkg = NativeRuntimeInstaller.vcrun2022Package
        for artifact in vcPkg.artifacts {
            let dest = downloadDir.appendingPathComponent(artifact.cacheFilename)
            let dlTime = try downloadWithFallback(url: artifact.downloadURL, to: dest, preferDirectFirst: vcPkg.preferDirectFirst)
            let peCheck = NativeRuntimeInstaller.validatePEExecutable(at: dest, minBytes: artifact.minValidBytes)
            guard case .valid(let sizeBytes) = peCheck else {
                XCTFail("PE validation failed for \(artifact.displayName): \(peCheck)")
                return
            }
            let instStart = Date()
            let instRes = runSync(
                executable: wineBin,
                arguments: [dest.path] + artifact.silentArguments,
                env: wineEnv,
                timeoutSec: 120
            )
            _ = runSync(executable: wineserverBin, arguments: ["-w"], env: wineEnv, timeoutSec: 30)
            let instElapsed = Date().timeIntervalSince(instStart)
            print(String(
                format: "[LIVE_VERIFY] vcrun2022 %@ size=%lld dl=%.2fs install=%.2fs exit=%d",
                artifact.displayName, sizeBytes, dlTime, instElapsed, instRes.code
            ))
            XCTAssertTrue(vcPkg.acceptedExitCodes.contains(instRes.code), "Unexpected exit code \(instRes.code) for \(artifact.displayName): \(instRes.output)")
            XCTAssertFalse(instRes.output.contains("[mvk-info]"), "MoltenVK must NOT load during .wine install")
        }
        let missingVC = NativeRuntimeInstaller.missingVerificationFiles(for: vcPkg, prefixPath: prefixDir.path)
        XCTAssertEqual(missingVC, [], "Missing vcrun2022 DLLs: \(missingVC)")
        try NativeRuntimeInstaller.recordInstalledVerb("vcrun2022", prefixPath: prefixDir.path)
        XCTAssertTrue(WinetricksRunner.readInstalledVerbs(prefixPath: prefixDir.path).contains("vcrun2022"))
        print(String(format: "[LIVE_VERIFY] vcrun2022_total elapsed=%.2fs verified_dlls=4/4", Date().timeIntervalSince(vcStart)))

        // 3. Real SteamSetup.exe E2E (download + PE MZ validation + silent /S install + noise filter check)
        let steamStart = Date()
        let steamSetup = downloadDir.appendingPathComponent("SteamSetup.exe")
        let steamDlTime = try downloadWithFallback(url: SteamIsolationManager.steamSetupURL, to: steamSetup, preferDirectFirst: false)
        let steamPE = NativeRuntimeInstaller.validatePEExecutable(at: steamSetup, minBytes: SteamIsolationManager.steamSetupMinValidBytes)
        guard case .valid(let steamSize) = steamPE else {
            XCTFail("SteamSetup.exe PE validation failed: \(steamPE)")
            return
        }
        let steamInstStart = Date()
        let steamRes = runSync(executable: wineBin, arguments: [steamSetup.path, "/S"], env: wineEnv, timeoutSec: 120)
        _ = runSync(executable: wineserverBin, arguments: ["-w"], env: wineEnv, timeoutSec: 30)
        let steamInstElapsed = Date().timeIntervalSince(steamInstStart)
        let foundSteamRoot = SteamIsolationManager.findSteamRoot(in: prefixDir.path)
        let filteredSteamErr = LogNoiseFilter.errorSummary(steamRes.output)
        print(String(
            format: "[LIVE_VERIFY] SteamSetup.exe size=%lld dl=%.2fs install=%.2fs total=%.2fs exit=%d steam_root=%@",
            steamSize, steamDlTime, steamInstElapsed, Date().timeIntervalSince(steamStart), steamRes.code, foundSteamRoot?.path ?? "NIL"
        ))
        print("[LIVE_VERIFY] SteamSetup_filtered_summary=\(filteredSteamErr.isEmpty ? "CLEAN" : filteredSteamErr)")
        XCTAssertEqual(steamRes.code, 0, "SteamSetup.exe /S failed (exit \(steamRes.code)): \(steamRes.output)")
        XCTAssertNotNil(foundSteamRoot, "steam.exe must exist under Program Files (x86)/Steam")
        XCTAssertFalse(steamRes.output.contains("[mvk-info]"), "MoltenVK must NOT load during SteamSetup.exe")
        XCTAssertFalse(filteredSteamErr.lowercased().contains("winebth"), "winebth noise must never appear in errorSummary")
        XCTAssertFalse(filteredSteamErr.lowercased().contains("scmdatabase_autostart_services"))

        // 4. Process-group cancellation & cleanup verification with real Wine process
        let cancelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engineRoot.path,
            frameworksDir: cleanFW,
            prefixPath: cancelPrefixDir.path,
            userDLLOverrides: ["mscoree": "", "mshtml": ""],
            baseEnv: ProcessInfo.processInfo.environment
        ))
        let cancelStart = Date()
        let spawned = try ProcessGroupLauncher.spawn(
            executable: wineBin,
            arguments: ["cmd", "/c", "ping -n 30 127.0.0.1 > nul"],
            environment: cancelEnv,
            currentDirectory: cancelPrefixDir.path
        )
        Thread.sleep(forTimeInterval: 1.2)
        spawned.handle.terminateProcessGroupSync(graceSeconds: 0.35)
        let cancelExit = ProcessGroupLauncher.waitForExit(pid: spawned.handle.pid)
        try? spawned.stdoutHandle.close()
        try? spawned.stderrHandle.close()
        _ = runSync(executable: wineserverBin, arguments: ["-k"], env: cancelEnv, timeoutSec: 8)
        Thread.sleep(forTimeInterval: 0.3)

        let psCheck = runSync(executable: "/bin/ps", arguments: ["aux"], env: ProcessInfo.processInfo.environment, timeoutSec: 5)
        let orphanLines = psCheck.output
            .components(separatedBy: .newlines)
            .filter { $0.contains(cancelPrefixDir.path) }
        print(String(
            format: "[LIVE_VERIFY] cancel_pgroup pid=%d exit=%d elapsed=%.2fs orphans=%d",
            spawned.handle.pid, cancelExit, Date().timeIntervalSince(cancelStart), orphanLines.count
        ))
        XCTAssertEqual(orphanLines.count, 0, "Orphan processes left after cancel: \(orphanLines)")
    }

    func testLiveIsolatedWineAndAccelVKLaunch() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VULMET_LIVE_E2E"] == "1" || env["PORT86_LIVE_E2E"] == "1" else {
            throw XCTSkip("Set VULMET_LIVE_E2E=1 to execute live hardware isolated-container verification.")
        }

        let fm = FileManager.default
        let supportDir = VulmetPaths.supportDirectory()
        let enginePkg = supportDir.appendingPathComponent("Engines/winecx-26.3-r35", isDirectory: true)
        let engineRoot = enginePkg.appendingPathComponent("engine", isDirectory: true)
        let engineFW = enginePkg.appendingPathComponent("frameworks", isDirectory: true)
        let wineBin = engineRoot.appendingPathComponent("bin/wine").path
        let wineserverBin = engineRoot.appendingPathComponent("bin/wineserver").path
        let accelVKDir = supportDir.appendingPathComponent("Layers/AccelVK/v0.1.0", isDirectory: true)
        let vkd3dDir = supportDir.appendingPathComponent("Layers/vkd3d-proton/v3.2", isDirectory: true)
        let dxvkDir = supportDir.appendingPathComponent("Layers/DXVK-Upstream/v3.2", isDirectory: true)
        let helloTriangle = "/Users/tesget/Documents/GPTK_For_x86/build/alloy-tests/hello_triangle.exe"

        XCTAssertTrue(fm.isExecutableFile(atPath: wineBin), "Missing WineCX binary at \(wineBin)")
        XCTAssertTrue(fm.fileExists(atPath: accelVKDir.appendingPathComponent("libvulkan_radeon.dylib").path))
        XCTAssertTrue(fm.fileExists(atPath: helloTriangle))

        // Brand-new temporary isolated test sandbox (never touches DefaultApps / DailyApps!)
        let sandbox = fm.temporaryDirectory.appendingPathComponent("port86-live-e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let prefixDir = sandbox.appendingPathComponent("prefix", isDirectory: true)
        let runtimeCacheDir = sandbox.appendingPathComponent("runtime-cache", isDirectory: true)
        try fm.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        defer {
            // Kill temp wineserver and remove entire temporary sandbox
            var killEnv = ProcessInfo.processInfo.environment
            killEnv["WINEPREFIX"] = prefixDir.path
            _ = runSync(executable: wineserverBin, arguments: ["-k"], env: killEnv, timeoutSec: 8)
            try? fm.removeItem(at: sandbox)
        }

        // 1. Initialize isolated prefix via wineboot --init (headless setupapi wine.inf registration needs base frameworks)
        let initEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engineRoot.path,
            frameworksDir: engineFW.path,
            prefixPath: prefixDir.path,
            baseEnv: ProcessInfo.processInfo.environment
        ))
        let bootRes = runSync(executable: wineBin, arguments: ["wineboot", "--init"], env: initEnv, timeoutSec: 30)
        XCTAssertEqual(bootRes.code, 0, "wineboot --init failed: \(bootRes.output)")
        _ = runSync(executable: wineserverBin, arguments: ["-w"], env: initEnv, timeoutSec: 15)

        let cleanWineFW = try IsolatedAccelVKRuntimeBuilder.prepareMoltenVKFreeFrameworks(
            sourceFrameworksDir: engineFW.path,
            cacheBaseDir: runtimeCacheDir
        )

        // 1b. Pure-Swift registry edits: DPI / RetinaMode / Winver / DLL Overrides (zero gptk-x86)
        try WineRegistryEditor.applyDPI(prefixPath: prefixDir.path, dpi: 120)
        try WineRegistryEditor.applyRetinaMode(prefixPath: prefixDir.path, enabled: true, dpi: 144)
        _ = try WineRegistryEditor.applyWinver(prefixPath: prefixDir.path, version: "win11")
        _ = try WineRegistryEditor.applyDLLOverrides(
            prefixPath: prefixDir.path,
            specifications: "d3dcompiler_47=n,b;vcruntime140=n"
        )
        let userRegAfter = try String(contentsOf: prefixDir.appendingPathComponent("user.reg"), encoding: .utf8)
        let sysRegAfter = try String(contentsOf: prefixDir.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: userRegAfter, section: "[Software\\\\Wine\\\\Mac Driver]", key: "\"RetinaMode\""), "\"Y\"")
        XCTAssertEqual(WineRegistryEditor.readRegValue(in: userRegAfter, section: "[Control Panel\\\\Desktop]", key: "\"LogPixels\""), "dword:00000090")
        XCTAssertEqual(WineRegistryEditor.parseWinver(userReg: userRegAfter, systemReg: sysRegAfter), "win11")
        let overridesAfter = WineRegistryEditor.readSectionValues(in: userRegAfter, section: "[Software\\\\Wine\\\\DllOverrides]")
        XCTAssertEqual(overridesAfter["d3dcompiler_47"], "n,b")
        XCTAssertEqual(overridesAfter["vcruntime140"], "n")

        // 1b2. Pure-Swift font smoothing, custom font + CJK registration, and prefix clone + drive mappings
        try WineFontManager.applyFontSmoothing(prefixPath: prefixDir.path, mode: "rgb")
        let userRegSmooth = try String(contentsOf: prefixDir.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertEqual(WineFontManager.parseFontSmoothing(userReg: userRegSmooth), "rgb")

        let cachedPanCJK = WineFontManager.cachedPanCJKFontURL(supportDir: supportDir)
        let panCJKSource: URL? = fm.fileExists(atPath: cachedPanCJK.path) ? cachedPanCJK : nil
        let fontRes = try WineFontManager.applyCJKFontConfiguration(
            prefixPath: prefixDir.path,
            mode: "noto",
            panCJKFontSource: panCJKSource,
            wineRoot: engineRoot.path,
            smooth: "rgb",
            dpi: 144
        )
        XCTAssertEqual(fontRes.normalizedMode, "noto")
        let sysRegFonts = try String(contentsOf: prefixDir.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(in: sysRegFonts, section: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]", key: "\"MS Shell Dlg\""),
            "\"LXGW Neo XiHei Plus\""
        )

        let clonedRes = try PrefixCloneAndDrives.clonePrefix(
            sourcePath: prefixDir.path,
            newName: "prefix-clone",
            destinationParent: sandbox
        )
        let clonedURL = URL(fileURLWithPath: clonedRes.destination, isDirectory: true)
        XCTAssertTrue(fm.fileExists(atPath: clonedURL.appendingPathComponent("system.reg").path))
        let mapDir = sandbox.appendingPathComponent("MappedDrive", isDirectory: true)
        try fm.createDirectory(at: mapDir, withIntermediateDirectories: true)
        let driveAfterSet = try PrefixCloneAndDrives.manageDrives(
            prefixPath: clonedURL.path,
            setMapping: (letter: "D", directory: mapDir)
        )
        XCTAssertTrue(driveAfterSet.drives.contains(where: { $0.letter == "D" }))
        let driveAfterDel = try PrefixCloneAndDrives.manageDrives(
            prefixPath: clonedURL.path,
            removeLetter: "D"
        )
        XCTAssertFalse(driveAfterDel.drives.contains(where: { $0.letter == "D" }))

        // 1c. Pure-Swift green-folder import + heuristic .exe scan (zero gptk-x86)
        let greenSrc = sandbox.appendingPathComponent("AlloyDemo", isDirectory: true)
        try fm.createDirectory(at: greenSrc, withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: helloTriangle), to: greenSrc.appendingPathComponent("hello_triangle.exe"))
        try Data([0x4D, 0x5A, 0x90, 0x00]).write(to: greenSrc.appendingPathComponent("unins000.exe"))
        try Data([0x4D, 0x5A, 0x90, 0x00]).write(to: greenSrc.appendingPathComponent("CrashHandler.exe"))
        let linked = try WindowsAppDiscovery.linkGreenFolder(prefixPath: prefixDir.path, sourceURL: greenSrc)
        XCTAssertTrue(linked.ok)
        XCTAssertEqual(linked.recommended?.name, "hello_triangle.exe")
        XCTAssertEqual(linked.recommended?.windowsPath, "C:\\Port86Apps\\AlloyDemo\\hello_triangle.exe")
        XCTAssertEqual(linked.candidates.count, 1)
        let linkedExePath = try XCTUnwrap(linked.recommended?.path)

        // 2. Deploy vkd3d-proton + DXVK-Upstream DLLs into the isolated prefix system32/
        let sys32 = prefixDir.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        for dll in ["d3d12.dll", "d3d12core.dll"] {
            let src = vkd3dDir.appendingPathComponent("x64/\(dll)")
            let dst = sys32.appendingPathComponent(dll)
            try? fm.removeItem(at: dst)
            try fm.copyItem(at: src, to: dst)
        }
        for dll in ["dxgi.dll", "d3d11.dll", "d3d10core.dll", "d3d9.dll"] {
            let src = dxvkDir.appendingPathComponent("x64/\(dll)")
            let dst = sys32.appendingPathComponent(dll)
            try? fm.removeItem(at: dst)
            try fm.copyItem(at: src, to: dst)
        }

        // ============================================================
        // TEST 1: .accelvk mode (isolated CoW runtime + RADV + 60 frames)
        // ============================================================
        let isolated = try IsolatedAccelVKRuntimeBuilder.prepare(
            sourceWineRoot: engineRoot.path,
            sourceRunner: wineBin,
            sourceFrameworksDir: engineFW.path,
            accelVKDir: accelVKDir.path,
            cacheBaseDir: runtimeCacheDir
        )
        let accelUserEnv: [String: String] = [
            "ACCELVK_INFO_LOG": "1",
            "VKD3D_DEBUG": "info",
            "DYLD_PRINT_LIBRARIES": "1",
            "WINEDEBUG": "-all,+loaddll",
        ]
        let accelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: isolated.wineRoot,
            frameworksDir: isolated.frameworksDir,
            prefixPath: prefixDir.path,
            accelVKDir: accelVKDir.path,
            vkd3dCacheDir: sandbox.appendingPathComponent("vkd3d-cache").path,
            userEnv: accelUserEnv,
            baseEnv: ProcessInfo.processInfo.environment,
            hudEnabled: true
        ))
        let accelRes = runSync(
            executable: isolated.wineBinary,
            arguments: [linkedExePath, "--frames", "60"],
            env: accelEnv,
            timeoutSec: 30
        )
        _ = runSync(executable: wineserverBin, arguments: ["-k"], env: accelEnv, timeoutSec: 8)

        print("=== [E2E .accelvk] exit=\(accelRes.code) ===")
        print("WINEDLLOVERRIDES=\(accelEnv["WINEDLLOVERRIDES"] ?? "")")
        print("VK_ICD_FILENAMES=\(accelEnv["VK_ICD_FILENAMES"] ?? "")")
        let accelInteresting = accelRes.output
            .components(separatedBy: .newlines)
            .filter { l in
                l.contains("libvulkan_radeon")
                    || l.contains("radv")
                    || l.contains("RADV")
                    || l.contains("MoltenVK")
                    || l.contains("mvk-")
                    || l.contains("hello_triangle")
                    || l.contains("vkd3d")
                    || l.contains("Loaded L\"C:\\\\windows\\\\system32\\\\d3d12")
                    || l.contains("Loaded L\"C:\\\\windows\\\\system32\\\\dxgi")
            }
        for line in accelInteresting.prefix(40) {
            print("  [accelvk] \(line)")
        }

        XCTAssertEqual(accelRes.code, 0, "hello_triangle.exe under .accelvk failed (exit \(accelRes.code))")
        XCTAssertTrue(
            accelRes.output.contains("libvulkan_radeon.dylib") || accelRes.output.contains("radv-wsi-macos:"),
            "Expected AccelVK RADV (libvulkan_radeon.dylib / radv-wsi-macos) in output!"
        )
        let realMoltenVKLoadedInAccel = accelRes.output
            .components(separatedBy: .newlines)
            .filter { $0.contains("dyld[") && $0.contains("MoltenVK") && !$0.contains("AccelVK") }
        XCTAssertTrue(
            realMoltenVKLoadedInAccel.isEmpty && !accelRes.output.contains("[mvk-info]"),
            "Real MoltenVK must NEVER load in .accelvk mode! Found: \(realMoltenVKLoadedInAccel)"
        )

        // ============================================================
        // TEST 2: .wine mode (IN THE SAME PREFIX with DXVK/vkd3d DLLs!)
        // ============================================================
        let wineEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engineRoot.path,
            frameworksDir: cleanWineFW,
            prefixPath: prefixDir.path,
            userEnv: [
                "WINEDEBUG": "-all,+loaddll",
                "DYLD_PRINT_LIBRARIES": "1",
            ],
            baseEnv: ProcessInfo.processInfo.environment
        ))
        // Launch Wine's dxdiag (loads dxgi, d3d11, d3d9!) + notepad window verification
        let dxdiagTxt = prefixDir.appendingPathComponent("drive_c/dxdiag_out.txt")
        let dxdiagRes = runSync(
            executable: wineBin,
            arguments: ["dxdiag", "/t", "C:\\dxdiag_out.txt"],
            env: wineEnv,
            timeoutSec: 25
        )
        // Also launch windowed notepad briefly and confirm a visible Wine window renders cleanly
        let notepadCheck = runWindowedCheck(
            executable: wineBin,
            arguments: ["notepad"],
            env: wineEnv,
            holdSeconds: 2.5
        )
        _ = runSync(executable: wineserverBin, arguments: ["-k"], env: wineEnv, timeoutSec: 8)

        let combinedWineOutput = dxdiagRes.output + "\n" + notepadCheck.output
        print("=== [E2E .wine] dxdiag_exit=\(dxdiagRes.code) notepad_window_seen=\(notepadCheck.sawWindow) ===")
        print("WINEDLLOVERRIDES=\(wineEnv["WINEDLLOVERRIDES"] ?? "")")
        let wineInteresting = combinedWineOutput
            .components(separatedBy: .newlines)
            .filter { l in
                l.contains("d3d11.dll")
                    || l.contains("dxgi.dll")
                    || l.contains("d3d9.dll")
                    || l.contains("d3d12.dll")
                    || l.contains("wined3d")
                    || l.contains("MoltenVK")
                    || l.contains("libvulkan")
                    || l.contains("mvk-")
            }
        for line in wineInteresting.prefix(40) {
            print("  [wine] \(line)")
        }

        let wineOverrides = wineEnv["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(wineOverrides.contains("d3d11=b"))
        XCTAssertTrue(wineOverrides.contains("dxgi=b"))
        XCTAssertTrue(wineOverrides.contains("d3d12=b"))
        XCTAssertTrue(wineOverrides.contains("d3d9=b"))
        XCTAssertEqual(dxdiagRes.code, 0, "dxdiag under .wine failed")
        XCTAssertTrue(fm.fileExists(atPath: dxdiagTxt.path), "dxdiag report should be generated")

        // Verify ZERO native DXVK/vkd3d/D3DMetal DLLs loaded in .wine mode!
        let nativeD3DLoads = combinedWineOutput
            .components(separatedBy: .newlines)
            .filter { l in
                l.contains("loaddll") && l.contains("native PE module")
                    && (l.contains("d3d11.dll") || l.contains("dxgi.dll") || l.contains("d3d12.dll") || l.contains("d3d9.dll"))
            }
        XCTAssertTrue(
            nativeD3DLoads.isEmpty,
            ".wine mode must NEVER load native DXVK/vkd3d/D3DMetal DLLs! Found: \(nativeD3DLoads)"
        )

        // Verify ZERO MoltenVK loaded in .wine mode!
        let mvkInWine = combinedWineOutput
            .components(separatedBy: .newlines)
            .filter { $0.contains("MoltenVK") || $0.contains("[mvk-info]") }
        XCTAssertTrue(
            mvkInWine.isEmpty,
            ".wine mode must NEVER load MoltenVK! Found: \(mvkInWine)"
        )
        XCTAssertTrue(notepadCheck.sawWindow, "Expected visible Wine window rendered in .wine mode")
    }

    private func runSync(
        executable: String,
        arguments: [String],
        env: [String: String],
        timeoutSec: Double
    ) -> (code: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        var outData = Data()
        let lock = NSLock()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            lock.lock()
            outData.append(d)
            lock.unlock()
        }

        do {
            try proc.run()
        } catch {
            return (-1, error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeoutSec)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if proc.isRunning {
            proc.terminate()
            Thread.sleep(forTimeInterval: 0.3)
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        }
        proc.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rem = pipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock()
        outData.append(rem)
        lock.unlock()
        return (proc.terminationStatus, String(data: outData, encoding: .utf8) ?? "")
    }

    private func runWindowedCheck(
        executable: String,
        arguments: [String],
        env: [String: String],
        holdSeconds: Double
    ) -> (sawWindow: Bool, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        var outData = Data()
        let lock = NSLock()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            lock.lock()
            outData.append(d)
            lock.unlock()
        }

        do {
            try proc.run()
        } catch {
            return (false, error.localizedDescription)
        }

        var sawWindow = false
        let deadline = Date().addingTimeInterval(holdSeconds + 5.0)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
                for info in list {
                    let owner = (info[kCGWindowOwnerName as String] as? String) ?? ""
                    let name = (info[kCGWindowName as String] as? String) ?? ""
                    if owner.localizedCaseInsensitiveContains("wine") || name.localizedCaseInsensitiveContains("notepad") {
                        sawWindow = true
                        break
                    }
                }
            }
            if sawWindow {
                Thread.sleep(forTimeInterval: 0.5)
                break
            }
        }

        if proc.isRunning {
            proc.terminate()
            Thread.sleep(forTimeInterval: 0.3)
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        }
        proc.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rem = pipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock()
        outData.append(rem)
        lock.unlock()
        return (sawWindow, String(data: outData, encoding: .utf8) ?? "")
    }
}
