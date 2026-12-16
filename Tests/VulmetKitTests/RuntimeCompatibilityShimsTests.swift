import Foundation
import XCTest
@testable import VulmetKit

final class RuntimeCompatibilityShimsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-shims-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        tempRoot = URL(fileURLWithPath: (tempRoot.path as NSString).resolvingSymlinksInPath, isDirectory: true)
    }

    private func canonical(_ path: String?) -> String? {
        path.map { ($0 as NSString).resolvingSymlinksInPath }
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testAMDShimResolvesCurrentPointerAndVersionFallback() throws {
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)
        let v1Dir = supportDir.appendingPathComponent("Layers/AMDShim/v1.0.0", isDirectory: true)
        let v1Win64 = v1Dir.appendingPathComponent("x86_64-windows", isDirectory: true)
        try FileManager.default.createDirectory(at: v1Win64, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: v1Win64.appendingPathComponent("amd_ags_x64.dll"))

        let dummyBundle = tempRoot.appendingPathComponent("Empty.app", isDirectory: true)
        XCTAssertEqual(
            canonical(AMDCompatibilityShim.resolveLayerRoot(supportDir: supportDir, bundleURL: dummyBundle)),
            canonical(v1Dir.path)
        )

        let v2Dir = supportDir.appendingPathComponent("Layers/AMDShim/v2.0.0", isDirectory: true)
        let v2Win64 = v2Dir.appendingPathComponent("x86_64-windows", isDirectory: true)
        try FileManager.default.createDirectory(at: v2Win64, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: v2Win64.appendingPathComponent("amd_ags_x64.dll"))

        let pointer: [String: Any] = ["path": v1Dir.path]
        let pointerData = try JSONSerialization.data(withJSONObject: pointer)
        try pointerData.write(to: supportDir.appendingPathComponent("Layers/AMDShim/current.json"))

        XCTAssertEqual(
            canonical(AMDCompatibilityShim.resolveLayerRoot(supportDir: supportDir, bundleURL: dummyBundle)),
            canonical(v1Dir.path),
            "current.json pointer must take priority over directory scan"
        )
    }

    func testMacDrvInputShimResolvesAndMergesDYLDInsertLibraries() throws {
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)
        let v1Dir = supportDir.appendingPathComponent("Layers/MacDrvInputShim/v1.0.0", isDirectory: true)
        try FileManager.default.createDirectory(at: v1Dir, withIntermediateDirectories: true)
        let dylibURL = v1Dir.appendingPathComponent(MacDrvInputShim.dylibFileName)
        try Data("dylib".utf8).write(to: dylibURL)

        let dummyBundle = tempRoot.appendingPathComponent("Empty.app", isDirectory: true)
        XCTAssertEqual(
            canonical(MacDrvInputShim.resolveDylibPath(supportDir: supportDir, bundleURL: dummyBundle)),
            canonical(dylibURL.path)
        )

        // When the active app bundle ships a strictly newer version, prefer it over a stale managed layer.
        let newerBundle = tempRoot.appendingPathComponent("Newer.app", isDirectory: true)
        let bundledDir = newerBundle.appendingPathComponent("Contents/Resources/\(MacDrvInputShim.layerFolderName)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledDir, withIntermediateDirectories: true)
        let bundledDylib = bundledDir.appendingPathComponent(MacDrvInputShim.dylibFileName)
        try Data("dylib-v1.2.0".utf8).write(to: bundledDylib)
        try Data("v1.2.0\n".utf8).write(to: bundledDir.appendingPathComponent("version.txt"))
        XCTAssertEqual(
            canonical(MacDrvInputShim.resolveDylibPath(supportDir: supportDir, bundleURL: newerBundle)),
            canonical(bundledDylib.path)
        )

        XCTAssertEqual(
            MacDrvInputShim.mergeDYLDInsertLibraries(existing: nil, dylibPath: dylibURL.path),
            dylibURL.path
        )
        XCTAssertEqual(
            MacDrvInputShim.mergeDYLDInsertLibraries(existing: "/a/foo.dylib:\(dylibURL.path)", dylibPath: dylibURL.path),
            "/a/foo.dylib:\(dylibURL.path)"
        )
        XCTAssertEqual(
            MacDrvInputShim.mergeDYLDInsertLibraries(existing: "/a/foo.dylib", dylibPath: dylibURL.path),
            "/a/foo.dylib:\(dylibURL.path)"
        )
    }

    func testWineLaunchEnvironmentInjectsBothShimsAndRespectsUserOverridesAndOptOut() throws {
        let prefix = tempRoot.appendingPathComponent("Prefix", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let amdShimRoot = "/tmp/fake-amd-shim"
        let inputDylib = "/tmp/fake-input/libvulmet_macdrv_input.dylib"

        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/wine",
            prefixPath: prefix.path,
            accelVKDir: "/tmp/accelvk",
            userDLLOverrides: ["amd_ags_x64": "n"],
            userEnv: ["DYLD_INSERT_LIBRARIES": "/tmp/user.dylib"],
            baseEnv: [:],
            amdShimDir: amdShimRoot,
            macDrvInputShimPath: inputDylib
        ))

        let dllPaths = (env["WINEDLLPATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertTrue(dllPaths.contains(amdShimRoot))
        XCTAssertTrue(dllPaths.contains("\(amdShimRoot)/x86_64-windows"))

        let overrides = env["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(overrides.contains("amd_ags_x64=n"), "Explicit user override must win over default b")
        XCTAssertFalse(overrides.contains("amd_ags_x64=b"))
        XCTAssertTrue(overrides.contains("atiadlxx=b"))
        XCTAssertTrue(overrides.contains("atiadlxy=b"))

        XCTAssertEqual(env["DYLD_INSERT_LIBRARIES"], "/tmp/user.dylib:\(inputDylib)")

        let disabledEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/tmp/wine",
            prefixPath: prefix.path,
            accelVKDir: "/tmp/accelvk",
            userEnv: [
                AMDCompatibilityShim.disableEnvKey: "1",
                MacDrvInputShim.disableEnvKey: "1",
            ],
            baseEnv: [:],
            amdShimDir: amdShimRoot,
            macDrvInputShimPath: inputDylib
        ))
        XCTAssertNil(disabledEnv["DYLD_INSERT_LIBRARIES"])
        XCTAssertFalse((disabledEnv["WINEDLLPATH"] ?? "").contains(amdShimRoot))
        XCTAssertFalse((disabledEnv["WINEDLLOVERRIDES"] ?? "").contains("amd_ags_x64"))
    }

    func testSteamHostFingerprintTracksShimEnvironmentChanges() {
        let base = [
            "VKD3D_CONFIG": "allow_fl_without_sparse",
            "WINEDLLPATH": "/layers/amd",
            "WINEDLLOVERRIDES": "amd_ags_x64=b",
            "DYLD_INSERT_LIBRARIES": "/layers/libvulmet_macdrv_input.dylib",
        ]
        var changed = base
        changed["DYLD_INSERT_LIBRARIES"] = nil
        XCTAssertNotEqual(
            SteamHostEnvironmentFingerprint.make(environment: base),
            SteamHostEnvironmentFingerprint.make(environment: changed)
        )
    }
}
