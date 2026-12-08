import Foundation
import XCTest
@testable import Port86Kit

final class UnityModProxyDiscoveryTests: XCTestCase {
    private func makeNativePEData() -> Data {
        var data = Data(repeating: 0x00, count: 128)
        data[0] = 0x4D // 'M'
        data[1] = 0x5A // 'Z'
        return data
    }

    private func makeWineStubPEData(signature: String) -> Data {
        var data = makeNativePEData()
        let sig = Data(signature.utf8)
        data.replaceSubrange(0x40..<(0x40 + sig.count), with: sig)
        return data
    }

    func testNestedUnityBepInExDoorstopThroughSymlinkedPort86Apps() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-unity-nested-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let port86Apps = prefix.appendingPathComponent("drive_c/Port86Apps", isDirectory: true)
        let externalGameRoot = tmp.appendingPathComponent("ExternalDrive/MyUnityGame", isDirectory: true)
        let nestedGameDir = externalGameRoot.appendingPathComponent("NestedGame_JP", isDirectory: true)
        let bepInExCore = nestedGameDir.appendingPathComponent("BepInEx/core", isDirectory: true)
        let gameDataManaged = nestedGameDir.appendingPathComponent("Game_Data/Managed", isDirectory: true)
        let saveDir = externalGameRoot.appendingPathComponent("Save", isDirectory: true)

        try fm.createDirectory(at: port86Apps, withIntermediateDirectories: true)
        try fm.createDirectory(at: bepInExCore, withIntermediateDirectories: true)
        try fm.createDirectory(at: gameDataManaged, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)

        // Symlink drive_c/Port86Apps/MyUnityGame -> ExternalDrive/MyUnityGame
        let linkedGameRoot = port86Apps.appendingPathComponent("MyUnityGame")
        try fm.createSymbolicLink(atPath: linkedGameRoot.path, withDestinationPath: externalGameRoot.path)

        try makeNativePEData().write(to: nestedGameDir.appendingPathComponent("Game.exe"))
        try makeNativePEData().write(to: nestedGameDir.appendingPathComponent("UnityPlayer.dll"))
        try makeNativePEData().write(to: nestedGameDir.appendingPathComponent("winhttp.dll"))
        try Data("[General]\nenabled=true\n".utf8).write(to: nestedGameDir.appendingPathComponent("doorstop_config.ini"))
        try makeNativePEData().write(to: bepInExCore.appendingPathComponent("BepInEx.Preloader.dll"))
        // Put a decoy DLL inside Game_Data and Save to verify they are ignored.
        try makeNativePEData().write(to: gameDataManaged.appendingPathComponent("version.dll"))
        try makeNativePEData().write(to: saveDir.appendingPathComponent("winmm.dll"))

        let exeWinPath = "C:\\Port86Apps\\MyUnityGame\\NestedGame_JP\\Game.exe"
        let nestedWinCwd = "C:\\Port86Apps\\MyUnityGame\\NestedGame_JP"
        let parentWinCwd = "C:\\Port86Apps\\MyUnityGame"
        let expectedLogicalCwd = linkedGameRoot.appendingPathComponent("NestedGame_JP").standardizedFileURL.path

        // 1. Preserves logical C:\Port86Apps symlink path instead of dereferencing to ExternalDrive.
        let resolvedDirect = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
            workingDir: nestedWinCwd,
            exePath: exeWinPath,
            prefixPath: prefix.path
        )
        XCTAssertEqual(resolvedDirect, expectedLogicalCwd)

        // 2. Promotes ancestor workingDir to nested mod-hosting exeDir.
        let resolvedFromParent = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
            workingDir: parentWinCwd,
            exePath: exeWinPath,
            prefixPath: prefix.path
        )
        XCTAssertEqual(resolvedFromParent, expectedLogicalCwd)

        // 3. Prefers logical prefix-contained exeDir even if workingDir was saved as dereferenced host path.
        let resolvedFromDerefHostPath = WineLaunchEnvironment.resolveLaunchWorkingDirectory(
            workingDir: nestedGameDir.path,
            exePath: exeWinPath,
            prefixPath: prefix.path
        )
        XCTAssertEqual(resolvedFromDerefHostPath, expectedLogicalCwd)

        // 4. Detects native Doorstop winhttp.dll and mod loader hints, ignoring Game_Data and Save.
        let details = WineLaunchEnvironment.detectAppLocalProxyDetails(
            exePath: exeWinPath,
            prefixPath: prefix.path,
            workingDir: resolvedDirect
        )
        XCTAssertEqual(details.overrides, ["winhttp": "n,b"])
        XCTAssertEqual(details.modHints, ["BepInEx", "UnityDoorstop"])
        XCTAssertEqual(details.items.count, 1)
        XCTAssertEqual(details.items.first?.depth, 0)
    }

    func testParentLauncherSpawningNestedUnityMelonLoaderAndUnrealUE4SS() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-nested-launchers-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)

        // Case A: Top-level launcher -> depth-1 nested Unity/BepInEx game
        let unityRoot = prefix.appendingPathComponent("drive_c/Port86Apps/LauncherUnity", isDirectory: true)
        let unitySub = unityRoot.appendingPathComponent("Client", isDirectory: true)
        try fm.createDirectory(at: unitySub.appendingPathComponent("BepInEx"), withIntermediateDirectories: true)
        try makeNativePEData().write(to: unityRoot.appendingPathComponent("Launcher.exe"))
        try makeNativePEData().write(to: unitySub.appendingPathComponent("Game.exe"))
        try makeNativePEData().write(to: unitySub.appendingPathComponent("winhttp.dll"))
        try Data("[General]\nenabled=true\n".utf8).write(to: unitySub.appendingPathComponent("doorstop_config.ini"))

        let unityDetails = WineLaunchEnvironment.detectAppLocalProxyDetails(
            exePath: "C:\\Port86Apps\\LauncherUnity\\Launcher.exe",
            prefixPath: prefix.path,
            workingDir: "C:\\Port86Apps\\LauncherUnity"
        )
        XCTAssertEqual(unityDetails.overrides, ["winhttp": "n,b"])
        XCTAssertEqual(unityDetails.modHints, ["BepInEx", "UnityDoorstop"])
        XCTAssertEqual(unityDetails.items.first?.depth, 1)

        // Case B: Top-level launcher -> depth-1 nested MelonLoader game (version.dll)
        let melonRoot = prefix.appendingPathComponent("drive_c/Port86Apps/LauncherMelon", isDirectory: true)
        let melonSub = melonRoot.appendingPathComponent("GameBin", isDirectory: true)
        try fm.createDirectory(at: melonSub.appendingPathComponent("MelonLoader"), withIntermediateDirectories: true)
        try makeNativePEData().write(to: melonRoot.appendingPathComponent("Start.exe"))
        try makeNativePEData().write(to: melonSub.appendingPathComponent("App.exe"))
        try makeNativePEData().write(to: melonSub.appendingPathComponent("version.dll"))

        let melonDetails = WineLaunchEnvironment.detectAppLocalProxyDetails(
            exePath: "C:\\Port86Apps\\LauncherMelon\\Start.exe",
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertEqual(melonDetails.overrides, ["version": "n,b"])
        XCTAssertEqual(melonDetails.modHints, ["MelonLoader"])

        // Case C: Top-level bootstrapper -> depth-3 Unreal Engine Binaries/Win64 + UE4SS (dwmapi.dll)
        let ueRoot = prefix.appendingPathComponent("drive_c/Port86Apps/UnrealGame", isDirectory: true)
        let ueWin64 = ueRoot.appendingPathComponent("MyGame/Binaries/Win64", isDirectory: true)
        try fm.createDirectory(at: ueWin64.appendingPathComponent("ue4ss"), withIntermediateDirectories: true)
        try makeNativePEData().write(to: ueRoot.appendingPathComponent("MyGame.exe"))
        try makeNativePEData().write(to: ueWin64.appendingPathComponent("MyGame-Win64-Shipping.exe"))
        try makeNativePEData().write(to: ueWin64.appendingPathComponent("dwmapi.dll"))

        let ueDetails = WineLaunchEnvironment.detectAppLocalProxyDetails(
            exePath: "C:\\Port86Apps\\UnrealGame\\MyGame.exe",
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertEqual(ueDetails.overrides, ["dwmapi": "n,b"])
        XCTAssertEqual(ueDetails.modHints, ["UE4SS"])
        XCTAssertEqual(ueDetails.items.first?.depth, 3)

        // Case D: Executable inside conventional Binaries/Win64 climbing up to mod-hosting root
        let climbRoot = prefix.appendingPathComponent("drive_c/Port86Apps/ClimbGame", isDirectory: true)
        let climbWin64 = climbRoot.appendingPathComponent("Binaries/Win64", isDirectory: true)
        try fm.createDirectory(at: climbWin64, withIntermediateDirectories: true)
        try fm.createDirectory(at: climbRoot.appendingPathComponent("BepInEx"), withIntermediateDirectories: true)
        try makeNativePEData().write(to: climbWin64.appendingPathComponent("Climb-Win64-Shipping.exe"))
        try makeNativePEData().write(to: climbRoot.appendingPathComponent("winhttp.dll"))

        let climbDetails = WineLaunchEnvironment.detectAppLocalProxyDetails(
            exePath: "C:\\Port86Apps\\ClimbGame\\Binaries\\Win64\\Climb-Win64-Shipping.exe",
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertEqual(climbDetails.overrides, ["winhttp": "n,b"])
        XCTAssertEqual(climbDetails.modHints, ["BepInEx"])
        XCTAssertEqual(climbDetails.items.first?.depth, -2)
    }

    func testSymlinkedProxyDLLAndSymlinkCycleSafety() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-symlink-cycle-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let stagingDir = tmp.appendingPathComponent("ModManagerStaging", isDirectory: true)
        let gameRoot = prefix.appendingPathComponent("drive_c/Port86Apps/ModdedApp", isDirectory: true)
        let realSub = tmp.appendingPathComponent("RealSub", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: gameRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: realSub, withIntermediateDirectories: true)

        let stagedDLL = stagingDir.appendingPathComponent("winhttp.dll")
        try makeNativePEData().write(to: stagedDLL)
        try makeNativePEData().write(to: realSub.appendingPathComponent("Child.exe"))
        try fm.createSymbolicLink(atPath: realSub.appendingPathComponent("winhttp.dll").path, withDestinationPath: stagedDLL.path)
        // Symlinked subdir + deliberate cycle back to parent
        try fm.createSymbolicLink(atPath: gameRoot.appendingPathComponent("LinkedSub").path, withDestinationPath: realSub.path)
        try fm.createSymbolicLink(atPath: realSub.appendingPathComponent("LoopBack").path, withDestinationPath: gameRoot.path)
        try makeNativePEData().write(to: gameRoot.appendingPathComponent("Launcher.exe"))

        let details = WineLaunchEnvironment.detectAppLocalProxyDetails(
            exePath: "C:\\Port86Apps\\ModdedApp\\Launcher.exe",
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertEqual(details.overrides, ["winhttp": "n,b"])
        XCTAssertLessThanOrEqual(details.scannedDirectories.count, 4)
    }

    func testExpandedProxyStemsAndExclusions() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-proxy-exclusions-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let appDir = prefix.appendingPathComponent("drive_c/Port86Apps/RichModApp", isDirectory: true)
        let helperDllDir = appDir.appendingPathComponent("dll", isDirectory: true)
        let crashDir = appDir.appendingPathComponent("CrashReporter", isDirectory: true)
        try fm.createDirectory(at: helperDllDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: crashDir, withIntermediateDirectories: true)

        try makeNativePEData().write(to: appDir.appendingPathComponent("game.exe"))
        try makeNativePEData().write(to: appDir.appendingPathComponent("dwmapi.dll"))
        try makeNativePEData().write(to: appDir.appendingPathComponent("iphlpapi.dll"))
        try makeNativePEData().write(to: appDir.appendingPathComponent("xinput1_3.dll"))
        try makeNativePEData().write(to: appDir.appendingPathComponent("d3d8.dll"))
        // Must NOT pick up Wine builtin, Wine placeholder, non-PE, or D3D11/DXGI graphics DLLs.
        try makeWineStubPEData(signature: "Wine builtin DLL").write(to: appDir.appendingPathComponent("version.dll"))
        try makeWineStubPEData(signature: "Wine placeholder DLL").write(to: appDir.appendingPathComponent("winmm.dll"))
        try Data("plain text".utf8).write(to: appDir.appendingPathComponent("dinput8.dll"))
        try makeNativePEData().write(to: appDir.appendingPathComponent("d3d11.dll"))
        try makeNativePEData().write(to: appDir.appendingPathComponent("dxgi.dll"))
        // Subdir without .exe/UnityPlayer/mod-loader marker (like Galgame `dll/vorbisfile.dll`) must be ignored.
        try makeNativePEData().write(to: helperDllDir.appendingPathComponent("vorbisfile.dll"))
        // CrashReporter subdir must be ignored even if it has an exe + dbghelp.dll.
        try makeNativePEData().write(to: crashDir.appendingPathComponent("CrashReporter.exe"))
        try makeNativePEData().write(to: crashDir.appendingPathComponent("dbghelp.dll"))

        let detected = WineLaunchEnvironment.detectAppLocalProxyOverrides(
            exePath: "C:\\Port86Apps\\RichModApp\\game.exe",
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertEqual(detected, [
            "dwmapi": "n,b",
            "iphlpapi": "n,b",
            "xinput1_3": "n,b",
            "d3d8": "n,b",
        ])

        // Broad shared root (Port86Apps) must NOT recurse into unrelated sibling games.
        try makeNativePEData().write(to: prefix.appendingPathComponent("drive_c/Port86Apps/TopTool.exe"))
        let fromBroadRoot = WineLaunchEnvironment.detectAppLocalProxyOverrides(
            exePath: "C:\\Port86Apps\\TopTool.exe",
            prefixPath: prefix.path,
            workingDir: nil
        )
        XCTAssertTrue(fromBroadRoot.isEmpty, "Scanning from broad root Port86Apps must not leak sibling game proxies: \(fromBroadRoot)")
    }

    func testWorkingDirectoryPromotionRules() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-cwd-promote-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("Prefix", isDirectory: true)
        let root = prefix.appendingPathComponent("drive_c/Port86Apps/Game", isDirectory: true)
        let subProxy = root.appendingPathComponent("SubProxy", isDirectory: true)
        let subPlain = root.appendingPathComponent("SubPlain", isDirectory: true)
        try fm.createDirectory(at: subProxy, withIntermediateDirectories: true)
        try fm.createDirectory(at: subPlain, withIntermediateDirectories: true)

        try makeNativePEData().write(to: subProxy.appendingPathComponent("app.exe"))
        try makeNativePEData().write(to: subProxy.appendingPathComponent("winmm.dll"))
        try makeNativePEData().write(to: subPlain.appendingPathComponent("app.exe"))

        // Nested exeDir with standalone native proxy DLL promotes over clean parent workingDir.
        XCTAssertEqual(
            WineLaunchEnvironment.resolveLaunchWorkingDirectory(
                workingDir: "C:\\Port86Apps\\Game",
                exePath: "C:\\Port86Apps\\Game\\SubProxy\\app.exe",
                prefixPath: prefix.path
            ),
            subProxy.standardizedFileURL.path
        )

        // Nested exeDir without mod/proxy files keeps explicit parent workingDir.
        XCTAssertEqual(
            WineLaunchEnvironment.resolveLaunchWorkingDirectory(
                workingDir: "C:\\Port86Apps\\Game",
                exePath: "C:\\Port86Apps\\Game\\SubPlain\\app.exe",
                prefixPath: prefix.path
            ),
            root.standardizedFileURL.path
        )

        // If parent workingDir itself hosts a native proxy DLL, do not override it.
        try makeNativePEData().write(to: root.appendingPathComponent("version.dll"))
        XCTAssertEqual(
            WineLaunchEnvironment.resolveLaunchWorkingDirectory(
                workingDir: "C:\\Port86Apps\\Game",
                exePath: "C:\\Port86Apps\\Game\\SubProxy\\app.exe",
                prefixPath: prefix.path
            ),
            root.standardizedFileURL.path
        )
    }

    func testBuildEnvironmentPWDSyncAndFourTierOverridePrecedence() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("port86-env-precedence-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // Prefix user.reg with leading `*` wildcard entries (matching winetricks/Wine conventions).
        let userReg = """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\DllOverrides] 1796660844
        "*d3d12"="native,builtin"
        "*d3d12core"="native,builtin"
        "*dxgi"="native,builtin"
        "*d3d11"="native,builtin"
        "*d3d10core"="native,builtin"
        "*d3d9"="native,builtin"
        """
        try userReg.write(to: tmp.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)

        let logicalCwd = tmp.appendingPathComponent("drive_c/Port86Apps/MyGame/Sub").path

        // 1. AccelVK with wildcard registry base overrides emits ONLY winhttp=n,b + syncs PWD.
        let accelEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/isolated/engine",
            prefixPath: tmp.path,
            accelVKDir: "/tmp/Layers/AccelVK",
            appLocalProxyOverrides: ["winhttp": "n,b"],
            workingDir: logicalCwd
        ))
        XCTAssertEqual(accelEnv["WINEDLLOVERRIDES"], "winhttp=n,b")
        XCTAssertEqual(accelEnv["PWD"], logicalCwd)

        // 2. Explicit user *winhttp=b or version.dll=b suppresses auto-detected proxy overrides,
        //    and explicit userEnv["PWD"] overrides automatic PWD sync.
        let userOverrideEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: tmp.path,
            userDLLOverrides: ["version.dll": "b"],
            userEnv: [
                "WINEDLLOVERRIDES": "*winhttp=b",
                "PWD": "/custom/user/pwd",
            ],
            appLocalProxyOverrides: [
                "winhttp": "n,b",
                "version": "n,b",
                "d3d11": "n,b", // Must NOT beat .wine backend default d3d11=b!
                "dwmapi": "n,b",
            ],
            workingDir: logicalCwd
        ))
        XCTAssertEqual(userOverrideEnv["PWD"], "/custom/user/pwd")
        let overrides = userOverrideEnv["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(overrides.contains("*winhttp=b"), "User env *winhttp=b must win: \(overrides)")
        XCTAssertFalse(overrides.contains("winhttp=n,b"), "Auto proxy must not duplicate/override *winhttp=b: \(overrides)")
        XCTAssertTrue(overrides.contains("version.dll=b"), "User map version.dll=b must win: \(overrides)")
        XCTAssertFalse(overrides.contains("version=n,b"), "Auto proxy must not duplicate/override version.dll=b: \(overrides)")
        XCTAssertTrue(overrides.contains("d3d11=b"), ".wine backend redline d3d11=b must beat auto proxy: \(overrides)")
        XCTAssertFalse(overrides.contains("d3d11=n,b"), "Auto proxy must never override backend d3d11=b: \(overrides)")
        XCTAssertTrue(overrides.contains("dwmapi=n,b"), "Unconflicted auto proxy dwmapi=n,b must still be appended: \(overrides)")
    }
}
