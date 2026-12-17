import XCTest
@testable import VulmetKit

final class WineLaunchEnvironmentTests: XCTestCase {
    func testWineModeForcesBuiltinD3DOverridesWithoutOverwritingUserSettings() {
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            frameworksDir: "/opt/winecx/frameworks",
            prefixPath: "/tmp/test-prefix",
            userDLLOverrides: ["d3d9": "n", "customdll": "n,b"],
            baseEnv: [
                "http_proxy": "http://127.0.0.1:7890",
                "https_proxy": "http://127.0.0.1:7890",
                "all_proxy": "socks5://127.0.0.1:7890",
                "HTTP_PROXY": "http://127.0.0.1:7890",
                "HTTPS_PROXY": "http://127.0.0.1:7890",
                "ALL_PROXY": "socks5://127.0.0.1:7890",
            ]
        ))

        let overrides = env["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(overrides.contains("d3d9=n"), "User manual override must be preserved")
        XCTAssertTrue(overrides.contains("customdll=n,b"))
        for dll in ["d3d12=b", "d3d12core=b", "dxgi=b", "d3d11=b", "d3d10=b", "d3d10_1=b", "d3d10core=b"] {
            XCTAssertTrue(overrides.contains(dll), "Missing required builtin override \(dll) in \(overrides)")
        }
        XCTAssertTrue(overrides.contains("winevulkan="), "winevulkan must stay disabled in .wine mode: \(overrides)")
        XCTAssertFalse(
            overrides.contains("vulkan-1="),
            ".wine mode must not disable vulkan-1 so Electron apps bundling vk_swiftshader.dll + vulkan-1.dll keep working"
        )
        XCTAssertNil(env["VK_ICD_FILENAMES"])
        XCTAssertEqual(env["WINE_D3D_CONFIG"], "renderer=gl")
        XCTAssertEqual(env["WINEDEBUG"], "-vulkan")

        let customDebugEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            frameworksDir: "/opt/winecx/frameworks",
            prefixPath: "/tmp/test-prefix",
            userEnv: ["WINEDEBUG": "err+all"]
        ))
        XCTAssertEqual(customDebugEnv["WINEDEBUG"], "err+all,-vulkan")

        let dyld = env["DYLD_FALLBACK_LIBRARY_PATH"] ?? ""
        XCTAssertTrue(dyld.contains("/opt/winecx/engine/lib64/wine/x86_64-unix"))
        XCTAssertTrue(dyld.contains("/opt/winecx/engine/lib64"))
        XCTAssertTrue(dyld.contains("/opt/winecx/engine/lib/wine/x86_64-unix"))
        XCTAssertTrue(dyld.contains("/opt/winecx/engine/lib"))
        XCTAssertTrue(dyld.contains("/opt/winecx/frameworks"))
        XCTAssertFalse(dyld.contains("moltenvkcx"))

        for key in SteamCompat.proxyEnvironmentKeys {
            XCTAssertNil(env[key], "Inherited host proxy \(key) must be stripped from Wine child env")
        }
        XCTAssertNil(env["NO_PROXY"])
        XCTAssertNil(env["no_proxy"])
    }

    func testExplicitUserProxySetsStandardLoopbackNoProxy() {
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            frameworksDir: "/tmp/isolated/frameworks",
            prefixPath: "/tmp/test-prefix",
            userEnv: ["http_proxy": "http://127.0.0.1:7890"],
            baseEnv: ["HTTPS_PROXY": "http://127.0.0.1:9999"]
        ))
        XCTAssertEqual(env["http_proxy"], "http://127.0.0.1:7890")
        XCTAssertNil(env["HTTPS_PROXY"], "Inherited host proxy must still be stripped")
        XCTAssertEqual(env["NO_PROXY"], "localhost,127.0.0.1,[::1],*.local,<local>")
        XCTAssertEqual(env["no_proxy"], "localhost,127.0.0.1,[::1],*.local,<local>")
    }

    func testAccelVKModeSetsNativeOverridesICDAndFullDYLDPaths() {
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            frameworksDir: "/tmp/isolated/frameworks",
            prefixPath: "/tmp/test-prefix",
            accelVKDir: "/tmp/Layers/AccelVK/v0.1.0",
            vkd3dCacheDir: "/tmp/cache/vkd3d",
            baseEnv: ["DYLD_FALLBACK_LIBRARY_PATH": "/bad/moltenvk/dir:/custom/lib"],
            hudEnabled: true
        ))

        let overrides = env["WINEDLLOVERRIDES"] ?? ""
        for dll in ["d3d12=n", "d3d12core=n", "dxgi=n", "d3d11=n", "d3d10core=n", "d3d9=n"] {
            XCTAssertTrue(overrides.contains(dll), "Missing AccelVK native override \(dll) in \(overrides)")
        }
        XCTAssertEqual(env["VK_ICD_FILENAMES"], "/tmp/Layers/AccelVK/v0.1.0/accelvk_icd.json")
        XCTAssertEqual(env["VKD3D_SHADER_CACHE_PATH"], "/tmp/cache/vkd3d")
        XCTAssertEqual(env["VK_INSTANCE_LAYERS"], "VK_LAYER_MESA_overlay")
        XCTAssertTrue((env["VK_LAYER_MESA_OVERLAY_CONFIG"] ?? "").contains("fps=1"))
        XCTAssertNil(env["ACCELVK_WSI_STATS"])

        let dyld = env["DYLD_FALLBACK_LIBRARY_PATH"] ?? ""
        XCTAssertTrue(dyld.hasPrefix("/tmp/Layers/AccelVK/v0.1.0:"))
        XCTAssertTrue(dyld.contains("/tmp/isolated/engine/lib64/wine/x86_64-unix"))
        XCTAssertTrue(dyld.contains("/tmp/isolated/engine/lib64"))
        XCTAssertTrue(dyld.contains("/tmp/isolated/engine/lib/wine/x86_64-unix"))
        XCTAssertTrue(dyld.contains("/tmp/isolated/engine/lib"))
        XCTAssertTrue(dyld.contains("/tmp/isolated/frameworks"))
        XCTAssertFalse(dyld.localizedCaseInsensitiveContains("moltenvk"))
    }

    func testIsolatedAccelVKRuntimeBuilderCreatesAllThreeSymlinkLocationsAndPurgesMoltenVK() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-iso-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let fakePkg = tmp.appendingPathComponent("winecx-fake", isDirectory: true)
        let fakeEngine = fakePkg.appendingPathComponent("engine", isDirectory: true)
        let fakeFW = fakePkg.appendingPathComponent("frameworks", isDirectory: true)
        try fm.createDirectory(at: fakeEngine.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeEngine.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeFW.appendingPathComponent("moltenvkcx"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeFW.appendingPathComponent("renderer/apple_gptk"), withIntermediateDirectories: true)

        let fakeWine = fakeEngine.appendingPathComponent("bin/wine")
        try Data("#!/bin/sh\n".utf8).write(to: fakeWine)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeWine.path)
        try Data("old-mvk".utf8).write(to: fakeEngine.appendingPathComponent("lib/libMoltenVK.dylib"))
        try Data("old-mvk".utf8).write(to: fakeFW.appendingPathComponent("libMoltenVK.dylib"))
        try Data("old-mvk".utf8).write(to: fakeFW.appendingPathComponent("moltenvkcx/libMoltenVK.dylib"))

        let fakeAccel = tmp.appendingPathComponent("AccelVK", isDirectory: true)
        try fm.createDirectory(at: fakeAccel, withIntermediateDirectories: true)
        let fakeVk = fakeAccel.appendingPathComponent("libvulkan.1.dylib")
        try Data("accelvk-loader".utf8).write(to: fakeVk)

        let result = try IsolatedAccelVKRuntimeBuilder.prepare(
            sourceWineRoot: fakeEngine.path,
            sourceRunner: fakeWine.path,
            sourceFrameworksDir: fakeFW.path,
            accelVKDir: fakeAccel.path,
            cacheBaseDir: tmp.appendingPathComponent("Cache", isDirectory: true)
        )

        let clonedEngine = URL(fileURLWithPath: result.wineRoot)
        let clonedFW = URL(fileURLWithPath: try XCTUnwrap(result.frameworksDir))
        let expectedDirs = [
            clonedEngine.appendingPathComponent("lib"),
            clonedEngine.appendingPathComponent("lib64"),
            clonedFW,
            clonedFW.appendingPathComponent("moltenvkcx"),
        ]
        for dir in expectedDirs {
            for link in ["libMoltenVK.dylib", "libvulkan.1.dylib", "libvulkan.dylib"] {
                let target = try fm.destinationOfSymbolicLink(atPath: dir.appendingPathComponent(link).path)
                XCTAssertEqual(target, fakeVk.path, "Symlink \(dir.lastPathComponent)/\(link) must point to AccelVK libvulkan.1.dylib")
            }
        }
        XCTAssertFalse(fm.fileExists(atPath: clonedFW.appendingPathComponent("renderer/apple_gptk").path))
        // Source engine must remain 100% untouched!
        XCTAssertEqual(try String(contentsOf: fakeFW.appendingPathComponent("moltenvkcx/libMoltenVK.dylib")), "old-mvk")
    }

    func testMoltenVKFreeFrameworksShadowExcludesVulkanAndPreservesHelperLibs() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-nomvk-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let fw = tmp.appendingPathComponent("frameworks", isDirectory: true)
        try fm.createDirectory(at: fw.appendingPathComponent("moltenvkcx"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fw.appendingPathComponent("renderer"), withIntermediateDirectories: true)
        try Data("mvk".utf8).write(to: fw.appendingPathComponent("libMoltenVK.dylib"))
        try Data("vk".utf8).write(to: fw.appendingPathComponent("libvulkan.1.dylib"))
        try Data("ft".utf8).write(to: fw.appendingPathComponent("libfreetype.6.dylib"))

        let shadowPath = try IsolatedAccelVKRuntimeBuilder.prepareMoltenVKFreeFrameworks(
            sourceFrameworksDir: fw.path,
            cacheBaseDir: tmp.appendingPathComponent("cache", isDirectory: true)
        )
        let shadow = URL(fileURLWithPath: shadowPath)
        XCTAssertTrue(fm.fileExists(atPath: shadow.appendingPathComponent("libfreetype.6.dylib").path))
        XCTAssertFalse(fm.fileExists(atPath: shadow.appendingPathComponent("libMoltenVK.dylib").path))
        XCTAssertFalse(fm.fileExists(atPath: shadow.appendingPathComponent("libvulkan.1.dylib").path))
        XCTAssertFalse(fm.fileExists(atPath: shadow.appendingPathComponent("moltenvkcx").path))
        XCTAssertFalse(fm.fileExists(atPath: shadow.appendingPathComponent("renderer").path))
        // Original frameworks remain untouched!
        XCTAssertTrue(fm.fileExists(atPath: fw.appendingPathComponent("libMoltenVK.dylib").path))
    }

    func testElectronNoAttachConsoleInjectionAndUserOverride() {
        let defaultEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/test-prefix"
        ))
        XCTAssertNil(defaultEnv["ELECTRON_NO_ATTACH_CONSOLE"])

        let electronEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/test-prefix",
            msync: true,
            isElectronOrChromium: true
        ))
        XCTAssertEqual(electronEnv["ELECTRON_NO_ATTACH_CONSOLE"], "1")
        XCTAssertNil(electronEnv["WINEMSYNC"], "Electron/Chromium must suppress WINEMSYNC to avoid Mojo IPC stalls")

        let overriddenEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/test-prefix",
            userEnv: ["ELECTRON_NO_ATTACH_CONSOLE": "0"],
            isElectronOrChromium: true
        ))
        XCTAssertEqual(overriddenEnv["ELECTRON_NO_ATTACH_CONSOLE"], "0")
    }

    func testResolveWindowsPathHandlesDriveLettersDosdevicesAndPosix() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-winpath-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let dosdevices = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        let extDrive = tmp.appendingPathComponent("ExternalDrive", isDirectory: true)
        try fm.createDirectory(at: driveC, withIntermediateDirectories: true)
        try fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try fm.createDirectory(at: extDrive, withIntermediateDirectories: true)

        XCTAssertNil(WineLaunchEnvironment.resolveWindowsPath("", prefixPath: prefix.path))
        XCTAssertNil(WineLaunchEnvironment.resolveWindowsPath("   ", prefixPath: prefix.path))
        XCTAssertNil(WineLaunchEnvironment.resolveWindowsPath("relative\\game.exe", prefixPath: prefix.path))

        XCTAssertEqual(
            WineLaunchEnvironment.resolveWindowsPath("/opt/games/demo/game.exe", prefixPath: prefix.path),
            "/opt/games/demo/game.exe"
        )

        // Fallback to drive_c when dosdevices/c: is absent
        XCTAssertEqual(
            WineLaunchEnvironment.resolveWindowsPath("C:\\Port86Apps\\MyApp\\app.exe", prefixPath: prefix.path),
            driveC.appendingPathComponent("Port86Apps/MyApp/app.exe").standardizedFileURL.path
        )
        XCTAssertEqual(
            WineLaunchEnvironment.resolveWindowsPath("c:/Games/Demo/demo.exe", prefixPath: prefix.path),
            driveC.appendingPathComponent("Games/Demo/demo.exe").standardizedFileURL.path
        )

        // Symlinked dosdevices/c: and dosdevices/d:
        try fm.createSymbolicLink(
            atPath: dosdevices.appendingPathComponent("c:").path,
            withDestinationPath: "../drive_c"
        )
        try fm.createSymbolicLink(
            atPath: dosdevices.appendingPathComponent("d:").path,
            withDestinationPath: extDrive.path
        )
        XCTAssertEqual(
            WineLaunchEnvironment.resolveWindowsPath("C:\\Port86Apps\\MyApp\\app.exe", prefixPath: prefix.path),
            driveC.appendingPathComponent("Port86Apps/MyApp/app.exe").standardizedFileURL.path
        )
        XCTAssertEqual(
            WineLaunchEnvironment.resolveWindowsPath("D:\\Mods\\Tool.exe", prefixPath: prefix.path),
            extDrive.appendingPathComponent("Mods/Tool.exe").standardizedFileURL.path
        )
        XCTAssertNil(
            WineLaunchEnvironment.resolveWindowsPath("E:\\Missing\\tool.exe", prefixPath: prefix.path)
        )
    }

    func testDetectAppLocalProxyOverridesFindsRealPEProxiesAndSkipsBuiltinsAndSystemApps() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-proxy-dll-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let appDir = prefix.appendingPathComponent("drive_c/Port86Apps/SampleApp", isDirectory: true)
        let sys32Dir = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: sys32Dir, withIntermediateDirectories: true)

        var nativePE = Data(repeating: 0x00, count: 128)
        nativePE[0] = 0x4D
        nativePE[1] = 0x5A

        var wineBuiltinPE = Data(repeating: 0x00, count: 128)
        wineBuiltinPE[0] = 0x4D
        wineBuiltinPE[1] = 0x5A
        wineBuiltinPE.replaceSubrange(0x40..<(0x40 + 16), with: Data("Wine builtin DLL".utf8))

        try nativePE.write(to: appDir.appendingPathComponent("winmm.dll"))
        try nativePE.write(to: appDir.appendingPathComponent("WinHTTP.DLL"))
        try wineBuiltinPE.write(to: appDir.appendingPathComponent("version.dll"))
        try Data("not-a-pe".utf8).write(to: appDir.appendingPathComponent("dinput8.dll"))
        try nativePE.write(to: appDir.appendingPathComponent("unrelated.dll"))
        try nativePE.write(to: sys32Dir.appendingPathComponent("winmm.dll"))

        let detected = WineLaunchEnvironment.detectAppLocalProxyOverrides(
            exePath: "C:\\Port86Apps\\SampleApp\\game.exe",
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertEqual(detected, ["winmm": "n,b", "winhttp": "n,b"])

        // Fallback to workingDir when exePath is a bare filename
        let detectedViaCwd = WineLaunchEnvironment.detectAppLocalProxyOverrides(
            exePath: "game.exe",
            prefixPath: prefix.path,
            workingDir: "C:\\Port86Apps\\SampleApp"
        )
        XCTAssertEqual(detectedViaCwd, ["winmm": "n,b", "winhttp": "n,b"])

        // Skip Steam and system executables
        XCTAssertTrue(
            WineLaunchEnvironment.detectAppLocalProxyOverrides(
                exePath: "C:\\Port86Apps\\SampleApp\\steam.exe",
                prefixPath: prefix.path,
                workingDir: nil
            ).isEmpty
        )
        // Skip anything inside drive_c/windows
        XCTAssertTrue(
            WineLaunchEnvironment.detectAppLocalProxyOverrides(
                exePath: "C:\\windows\\system32\\notepad.exe",
                prefixPath: prefix.path,
                workingDir: nil
            ).isEmpty
        )
    }

    func testAccelVKDefersBaseGraphicsOverridesToPrefixRegistrySoAppDefaultsWins() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-accelvk-reg-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // Simulate deployAccelVKToPrefix writing base overrides into HKCU\Software\Wine\DllOverrides
        // alongside a per-executable AppDefaults override for steamwebhelper.exe.
        _ = try WineRegistryEditor.applyDLLOverrides(
            prefixPath: tmp.path,
            overrides: WineLaunchEnvironment.accelVKRegistryBaseOverrides
        )
        let userRegURL = tmp.appendingPathComponent("user.reg")
        var userReg = try String(contentsOf: userRegURL, encoding: .utf8)
        userReg = WineRegistryEditor.applySectionMutations(
            in: userReg,
            section: SteamIsolationManager.appDefaultsSection,
            updates: [
                ("\"d3d11\"", "\"builtin\""),
                ("\"dxgi\"", "\"builtin\""),
                ("\"d3d10core\"", "\"builtin\""),
            ]
        )
        try userReg.write(to: userRegURL, atomically: true, encoding: .utf8)

        // 1. .accelvk with no user overrides must NOT slam global WINEDLLOVERRIDES for base graphics DLLs,
        //    so HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides takes precedence.
        let accelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            frameworksDir: "/tmp/isolated/frameworks",
            prefixPath: tmp.path,
            accelVKDir: "/tmp/Layers/AccelVK/v0.1.0"
        ))
        XCTAssertNil(
            accelEnv["WINEDLLOVERRIDES"],
            "AccelVK must defer base graphics DLLs to prefix registry when already persisted: got \(accelEnv["WINEDLLOVERRIDES"] ?? "")"
        )
        XCTAssertEqual(accelEnv["VK_ICD_FILENAMES"], "/tmp/Layers/AccelVK/v0.1.0/accelvk_icd.json")
        XCTAssertEqual(accelEnv["VK_DRIVER_FILES"], "/tmp/Layers/AccelVK/v0.1.0/accelvk_icd.json")

        // 2. User manual overrides + app-local proxy overrides still flow into WINEDLLOVERRIDES cleanly.
        let accelWithUserEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            frameworksDir: "/tmp/isolated/frameworks",
            prefixPath: tmp.path,
            accelVKDir: "/tmp/Layers/AccelVK/v0.1.0",
            userDLLOverrides: ["winmm": "n,b", "d3d9": "b"],
            userEnv: ["WINEDLLOVERRIDES": "version=n,b"]
        ))
        let userOverrides = accelWithUserEnv["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(userOverrides.contains("version=n,b"))
        XCTAssertTrue(userOverrides.contains("winmm=n,b"))
        XCTAssertTrue(userOverrides.contains("d3d9=b"))
        for baseDLL in ["d3d12=", "d3d12core=", "dxgi=", "d3d11=", "d3d10core="] {
            XCTAssertFalse(
                userOverrides.contains(baseDLL),
                "AccelVK must not re-inject \(baseDLL) into WINEDLLOVERRIDES when prefix registry handles it: \(userOverrides)"
            )
        }

        // 3. .wine mode in the SAME prefix MUST still force builtin overrides via WINEDLLOVERRIDES (anti-black-screen redline).
        let wineEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            frameworksDir: "/opt/winecx/frameworks",
            prefixPath: tmp.path
        ))
        let wineOverrides = wineEnv["WINEDLLOVERRIDES"] ?? ""
        for dll in ["d3d12=b", "d3d12core=b", "dxgi=b", "d3d11=b", "d3d10=b", "d3d10_1=b", "d3d10core=b", "d3d9=b", "winevulkan="] {
            XCTAssertTrue(wineOverrides.contains(dll), ".wine redline missing \(dll) in \(wineOverrides)")
        }
    }

    func testAccelVKPartialRegistryOverridesAndExplicitDeferFlag() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-accelvk-partial-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        _ = try WineRegistryEditor.applyDLLOverrides(
            prefixPath: tmp.path,
            specifications: "d3d12=native,builtin;d3d12core=native,builtin"
        )

        let partialEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            prefixPath: tmp.path,
            accelVKDir: "/tmp/Layers/AccelVK/v0.1.0"
        ))
        let partialOverrides = partialEnv["WINEDLLOVERRIDES"] ?? ""
        XCTAssertFalse(partialOverrides.contains("d3d12="))
        XCTAssertFalse(partialOverrides.contains("d3d12core="))
        for dll in ["dxgi=n", "d3d11=n", "d3d10core=n", "d3d9=n"] {
            XCTAssertTrue(partialOverrides.contains(dll), "Expected fallback \(dll) in \(partialOverrides)")
        }

        // Explicit deferAccelVKBaseOverridesToRegistry: true omits defaults even without prefix on disk.
        let forcedDeferEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            prefixPath: "/tmp/nonexistent-prefix-\(UUID().uuidString)",
            deferAccelVKBaseOverridesToRegistry: true
        ))
        XCTAssertNil(forcedDeferEnv["WINEDLLOVERRIDES"])

        // Explicit deferAccelVKBaseOverridesToRegistry: false keeps all defaults even when prefix registry has entries.
        let forcedEnvOverrides = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            prefixPath: tmp.path,
            deferAccelVKBaseOverridesToRegistry: false
        ))["WINEDLLOVERRIDES"] ?? ""
        for dll in ["d3d12=n", "d3d12core=n", "dxgi=n", "d3d11=n", "d3d10core=n", "d3d9=n"] {
            XCTAssertTrue(forcedEnvOverrides.contains(dll), "Expected explicit env override \(dll) in \(forcedEnvOverrides)")
        }
    }

    func testNormalizeDLLOverrideKeyAndMergeFourTierPrecedence() {
        XCTAssertEqual(WineLaunchEnvironment.normalizeDLLOverrideKey(" *WinHTTP.DLL "), "winhttp")
        XCTAssertEqual(WineLaunchEnvironment.normalizeDLLOverrideKey("version.dll"), "version")
        XCTAssertEqual(WineLaunchEnvironment.normalizeDLLOverrideKey("*d3d11"), "d3d11")
        XCTAssertEqual(WineLaunchEnvironment.normalizeDLLOverrideKey("  "), "")

        let merged = WineLaunchEnvironment.mergeDLLOverrides(
            defaults: [("d3d11", "b"), ("dxgi", "b")],
            userMap: ["version.dll": "b"],
            existingEnvValue: "*winhttp=b;custom=n",
            autoProxyOverrides: ["winhttp": "n,b", "version": "n,b", "d3d11": "n,b", "dwmapi": "n,b"]
        )
        XCTAssertEqual(merged, "*winhttp=b;custom=n;version.dll=b;d3d11=b;dxgi=b;dwmapi=n,b")
    }

    func testResolvePreferredToolLocaleFollowsAppAndSystemLanguages() {
        // Maps common BCP-47 language tags to POSIX UTF-8 locales.
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "zh-Hans-CN"), "zh_CN.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "zh-Hans"), "zh_CN.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "zh-Hant-TW"), "zh_TW.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "zh-Hant"), "zh_TW.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "zh-Hant-HK"), "zh_HK.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "ja-JP"), "ja_JP.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "ko-KR"), "ko_KR.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "en-US"), "en_US.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "en-GB"), "en_GB.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "de-DE"), "de_DE.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "fr-FR"), "fr_FR.UTF-8")
        XCTAssertEqual(WineLaunchEnvironment.posixUTF8Locale(forLanguageTag: "pt-BR"), "pt_BR.UTF-8")

        // macOS .app process environment without LANG/LC_ALL resolves from preferredLanguages when appLanguage is unset.
        XCTAssertEqual(
            WineLaunchEnvironment.resolvePreferredToolLocale(
                baseEnv: [:],
                appLanguage: nil,
                preferredLanguages: ["zh-Hans-CN", "en-US"]
            ),
            "zh_CN.UTF-8"
        )
        XCTAssertEqual(
            WineLaunchEnvironment.resolvePreferredToolLocale(
                baseEnv: ["LANG": "C", "LC_ALL": "POSIX"],
                appLanguage: nil,
                preferredLanguages: ["ja-JP", "en-US"]
            ),
            "ja_JP.UTF-8"
        )

        // Explicit Vulmet appLanguage overrides system preferredLanguages when env has no explicit locale.
        XCTAssertEqual(
            WineLaunchEnvironment.resolvePreferredToolLocale(
                baseEnv: [:],
                appLanguage: "en",
                preferredLanguages: ["zh-Hans-CN"]
            ),
            "en_US.UTF-8"
        )
        XCTAssertEqual(
            WineLaunchEnvironment.resolvePreferredToolLocale(
                baseEnv: [:],
                appLanguage: "zh-Hans",
                preferredLanguages: ["en-US"]
            ),
            "zh_CN.UTF-8"
        )

        // Explicit non-POSIX LANG/LC_ALL in baseEnv or userEnv is preserved.
        XCTAssertEqual(
            WineLaunchEnvironment.resolvePreferredToolLocale(
                baseEnv: ["LANG": "ko_KR.UTF-8"],
                appLanguage: "zh-Hans",
                preferredLanguages: ["zh-Hans-CN"]
            ),
            "ko_KR.UTF-8"
        )
        XCTAssertEqual(
            WineLaunchEnvironment.resolvePreferredToolLocale(
                baseEnv: ["LANG": "zh_CN.UTF-8"],
                userEnv: ["LC_ALL": "ja_JP.UTF-8"],
                appLanguage: "en",
                preferredLanguages: ["en-US"]
            ),
            "ja_JP.UTF-8"
        )

        // Explicit locale parameter takes highest precedence.
        XCTAssertEqual(
            WineLaunchEnvironment.resolvePreferredToolLocale(
                explicitLocale: "zh_TW.UTF-8",
                baseEnv: ["LANG": "en_US.UTF-8"],
                appLanguage: "en",
                preferredLanguages: ["en-US"]
            ),
            "zh_TW.UTF-8"
        )

        // Built environment injects both LANG and LC_ALL from resolved locale.
        let resolved = WineLaunchEnvironment.resolvePreferredToolLocale(
            baseEnv: [:],
            appLanguage: nil,
            preferredLanguages: ["zh-Hans-CN"]
        )
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx",
            prefixPath: "/tmp/prefix",
            locale: resolved
        ))
        XCTAssertEqual(env["LANG"], "zh_CN.UTF-8")
        XCTAssertEqual(env["LC_ALL"], "zh_CN.UTF-8")
    }

    func testMetalHUDEnabledAndDisabledAcrossAllMetalFallbackBackends() {
        let metalBackends: [GraphicsBackendKind] = [.d3dmetal, .dxmt, .dxvk, .wine]
        let dirtyHostEnv: [String: String] = [
            "MTL_HUD_ENABLED": "1",
            "MANGOHUD": "1",
            "MANGOHUD_CONFIG": "fps",
            "MANGOHUD_CONFIGFILE": "/tmp/MangoHud.conf",
            "VK_INSTANCE_LAYERS": "VK_LAYER_MANGOHUD_overlay_x86_64",
            "VK_ADD_LAYER_PATH": "/tmp/mangohud",
            "WINE_NVK_HUD": "fps,frametimes",
            "NVK_HUD": "fps,frametimes",
        ]

        for backend in metalBackends {
            XCTAssertTrue(backend.supportsMetalHUD, "\(backend.rawValue) must support native Metal HUD")

            let envOn = WineLaunchEnvironment.build(WineDirectLaunchInput(
                backend: backend,
                wineRoot: "/opt/winecx",
                prefixPath: "/tmp/prefix",
                d3dMetalRuntimeDir: backend == .d3dmetal ? "/opt/d3dmetal" : nil,
                baseEnv: dirtyHostEnv,
                hudSettings: HUDLaunchSettings(backend: .mangohud),
                metalHUDEnabled: true,
                nvkNativeHUDEnabled: true
            ))
            XCTAssertEqual(envOn["MTL_HUD_ENABLED"], "1", "\(backend.rawValue) must inject MTL_HUD_ENABLED=1 when enabled")
            XCTAssertNil(envOn["MANGOHUD"], "\(backend.rawValue) must not leak MANGOHUD")
            XCTAssertNil(envOn["MANGOHUD_CONFIG"], "\(backend.rawValue) must not leak MANGOHUD_CONFIG")
            XCTAssertNil(envOn["MANGOHUD_CONFIGFILE"], "\(backend.rawValue) must not leak MANGOHUD_CONFIGFILE")
            XCTAssertNil(envOn["VK_INSTANCE_LAYERS"], "\(backend.rawValue) must not leak VK_INSTANCE_LAYERS")
            XCTAssertNil(envOn["VK_ADD_LAYER_PATH"], "\(backend.rawValue) must not leak VK_ADD_LAYER_PATH")
            XCTAssertNil(envOn["WINE_NVK_HUD"], "\(backend.rawValue) must not leak WINE_NVK_HUD")
            XCTAssertNil(envOn["NVK_HUD"], "\(backend.rawValue) must not leak NVK_HUD")

            let envOff = WineLaunchEnvironment.build(WineDirectLaunchInput(
                backend: backend,
                wineRoot: "/opt/winecx",
                prefixPath: "/tmp/prefix",
                d3dMetalRuntimeDir: backend == .d3dmetal ? "/opt/d3dmetal" : nil,
                baseEnv: dirtyHostEnv,
                hudSettings: HUDLaunchSettings(backend: .mangohud),
                metalHUDEnabled: false,
                nvkNativeHUDEnabled: true
            ))
            XCTAssertNil(envOff["MTL_HUD_ENABLED"], "\(backend.rawValue) must strip host MTL_HUD_ENABLED when disabled")
            XCTAssertNil(envOff["MANGOHUD"], "\(backend.rawValue) must not leak MANGOHUD when disabled")
            XCTAssertNil(envOff["WINE_NVK_HUD"], "\(backend.rawValue) must not leak WINE_NVK_HUD when disabled")
            XCTAssertNil(envOff["NVK_HUD"], "\(backend.rawValue) must not leak NVK_HUD when disabled")
        }

        // DXMT_HUD and macOS Metal HUD must remain independently controllable.
        let dxmtOnly = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .dxmt,
            wineRoot: "/opt/winecx",
            prefixPath: "/tmp/prefix",
            baseEnv: ["MTL_HUD_ENABLED": "1"],
            metalHUDEnabled: false,
            dxmtHud: true
        ))
        XCTAssertEqual(dxmtOnly["DXMT_HUD"], "1")
        XCTAssertNil(dxmtOnly["MTL_HUD_ENABLED"])

        let dxmtBoth = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .dxmt,
            wineRoot: "/opt/winecx",
            prefixPath: "/tmp/prefix",
            metalHUDEnabled: true,
            dxmtHud: true
        ))
        XCTAssertEqual(dxmtBoth["DXMT_HUD"], "1")
        XCTAssertEqual(dxmtBoth["MTL_HUD_ENABLED"], "1")
    }

    func testAccelVKAndNVIDIANVKStrictlyStripHostAndUserMetalHUD() {
        XCTAssertFalse(GraphicsBackendKind.accelvk.supportsMetalHUD)
        XCTAssertFalse(GraphicsBackendKind.nvidiaNVK.supportsMetalHUD)

        let dirtyHostEnv: [String: String] = [
            "MTL_HUD_ENABLED": "1",
            "WINE_NVK_HUD": "fps",
            "NVK_HUD": "fps",
        ]

        let accelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx",
            prefixPath: "/tmp/prefix",
            accelVKDir: "/opt/accelvk",
            userEnv: ["MTL_HUD_ENABLED": "1"],
            baseEnv: dirtyHostEnv,
            metalHUDEnabled: true
        ))
        XCTAssertNil(accelEnv["MTL_HUD_ENABLED"], "AccelVK must strictly strip MTL_HUD_ENABLED")
        XCTAssertNil(accelEnv["WINE_NVK_HUD"], "AccelVK must not leak WINE_NVK_HUD")
        XCTAssertNil(accelEnv["NVK_HUD"], "AccelVK must not leak NVK_HUD")

        let nvkEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .nvidiaNVK,
            wineRoot: "/opt/winecx",
            prefixPath: "/tmp/prefix",
            userEnv: ["MTL_HUD_ENABLED": "1"],
            baseEnv: [
                "MTL_HUD_ENABLED": "1",
                "MANGOHUD": "1",
                "VK_INSTANCE_LAYERS": "VK_LAYER_MANGOHUD_overlay_x86_64",
            ],
            metalHUDEnabled: true,
            nvkProviderDir: "/Library/GPUBundles/nvmtl/wine",
            nvkNativeHUDEnabled: true
        ))
        XCTAssertNil(nvkEnv["MTL_HUD_ENABLED"], "NVIDIA NVK must strictly strip MTL_HUD_ENABLED to protect Metal drawable copy path")
        XCTAssertNil(nvkEnv["MANGOHUD"], "NVIDIA NVK must not mount MangoHud")
        XCTAssertNil(nvkEnv["VK_INSTANCE_LAYERS"], "NVIDIA NVK must not inherit MangoHud VK_INSTANCE_LAYERS")
        XCTAssertEqual(nvkEnv["WINE_NVK_HUD"], "fps,frametimes")
        XCTAssertEqual(nvkEnv["NVK_HUD"], "fps,frametimes")
    }

    func testContainerMetalHUDPolicyBackwardCompatibilityAndCLIFlags() throws {
        XCTAssertFalse(ContainerMetalHUDPolicy.resolveMetalHUDEnabled(metadata: [:]))
        XCTAssertTrue(ContainerMetalHUDPolicy.resolveMetalHUDEnabled(metadata: ["metal_hud_enabled": true]))

        let tempPrefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-metal-hud-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempPrefix, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempPrefix) }

        XCTAssertFalse(ContainerMetalHUDPolicy.readMetalHUDEnabled(prefixPath: tempPrefix.path))
        ContainerMetalHUDPolicy.saveMetalHUDEnabled(true, prefixPath: tempPrefix.path)
        XCTAssertTrue(ContainerMetalHUDPolicy.readMetalHUDEnabled(prefixPath: tempPrefix.path))
        ContainerMetalHUDPolicy.saveMetalHUDEnabled(false, prefixPath: tempPrefix.path)
        XCTAssertFalse(ContainerMetalHUDPolicy.readMetalHUDEnabled(prefixPath: tempPrefix.path))

        let cmdOn = try VulmetCLICommand.parse(["env", "DailyApps", "--backend", "dxvk", "--metal-hud"])
        if case let .env(opts, _) = cmdOn {
            XCTAssertEqual(opts.backend, "dxvk")
            XCTAssertEqual(opts.metalHUD, true)
        } else {
            XCTFail("Expected .env command")
        }

        let cmdOff = try VulmetCLICommand.parse(["env", "DailyApps", "--backend", "wine", "--no-metal-hud"])
        if case let .env(opts, _) = cmdOff {
            XCTAssertEqual(opts.backend, "wine")
            XCTAssertEqual(opts.metalHUD, false)
        } else {
            XCTFail("Expected .env command")
        }
    }
}
