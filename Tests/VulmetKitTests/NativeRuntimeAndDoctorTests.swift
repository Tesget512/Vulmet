import Darwin
import Foundation
import XCTest
@testable import VulmetKit

final class NativeRuntimeAndDoctorTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-test-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeValidSyntheticPE(totalBytes: Int) -> Data {
        var data = Data(repeating: 0, count: max(128, totalBytes))
        data[0] = 0x4D // 'M'
        data[1] = 0x5A // 'Z'
        // e_lfanew = 0x40 (64)
        data[60] = 0x40
        data[61] = 0x00
        data[62] = 0x00
        data[63] = 0x00
        // PE\0\0 signature at 0x40
        data[64] = 0x50 // 'P'
        data[65] = 0x45 // 'E'
        data[66] = 0x00
        data[67] = 0x00
        return data
    }

    func testVCRun2022PackageMetadataCachePathsAndVerbPartitioning() {
        let pkg = NativeRuntimeInstaller.package(for: "VCRUN2022")
        XCTAssertNotNil(pkg)
        XCTAssertTrue(pkg?.preferDirectFirst == true)
        XCTAssertEqual(pkg?.artifacts.count, 2)
        XCTAssertEqual(pkg?.artifacts[0].downloadURL.absoluteString, "https://aka.ms/vs/17/release/vc_redist.x64.exe")
        XCTAssertEqual(pkg?.artifacts[1].downloadURL.absoluteString, "https://aka.ms/vs/17/release/vc_redist.x86.exe")
        XCTAssertEqual(pkg?.artifacts[0].silentArguments, ["/install", "/quiet", "/norestart"])
        XCTAssertTrue(pkg?.acceptedExitCodes.contains(0) == true)
        XCTAssertTrue(pkg?.acceptedExitCodes.contains(3010) == true)

        let supportDir = URL(fileURLWithPath: "/tmp/Port86Support", isDirectory: true)
        let x64Cache = NativeRuntimeInstaller.cachedArtifactURL(for: pkg!.artifacts[0], supportDir: supportDir)
        let x86Cache = NativeRuntimeInstaller.cachedArtifactURL(for: pkg!.artifacts[1], supportDir: supportDir)
        XCTAssertEqual(x64Cache.path, "/tmp/Port86Support/Cache/Runtimes/x64/vc_redist.x64.exe")
        XCTAssertEqual(x86Cache.path, "/tmp/Port86Support/Cache/Runtimes/x86/vc_redist.x86.exe")

        let partitioned = NativeRuntimeInstaller.partitionVerbs(["d3dcompiler_47", "vcrun2022", "xinput", "VCRUN2022", "corefonts"])
        XCTAssertEqual(partitioned.native, ["d3dcompiler_47", "vcrun2022", "xinput"])
        XCTAssertEqual(partitioned.winetricks, ["corefonts"])
    }

    func testVC14DeduplicationAndPrefixDetectionPreventConflictsWithVCRun2022() throws {
        // 1. Batch queue containing vcrun2019 + vcrun2022 deduplicates to vcrun2022 only
        let mixedPlan = NativeRuntimeInstaller.planVerbs(["vcrun2015", "vcrun2017", "vcrun2019", "vcrun2022", "d3dcompiler_47"])
        XCTAssertEqual(mixedPlan.selected, ["vcrun2022", "d3dcompiler_47"])
        XCTAssertEqual(mixedPlan.skipped.map(\.verb), ["vcrun2015", "vcrun2017", "vcrun2019"])
        XCTAssertTrue(mixedPlan.skipped.allSatisfy { $0.supersededBy == "vcrun2022" && $0.reason.contains("vcrun2022") })

        // 2. WinetricksRunner.selectVerbs applies the same deduplication
        let selection = WinetricksRunner.selectVerbs(
            preset: nil,
            verbs: ["vcrun2019", "vcrun2022"],
            alreadyApplied: [],
            force: false
        )
        XCTAssertEqual(selection.selected, ["vcrun2022"])
        XCTAssertEqual(selection.skipped, ["vcrun2019"])

        // 3. Fresh prefix with only Wine builtin stubs does NOT count as native vcrun2022
        let prefix = try makeTempDir("vc14-detect")
        defer { try? FileManager.default.removeItem(at: prefix) }
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try FileManager.default.createDirectory(at: sys32, withIntermediateDirectories: true)

        var wineBuiltinPE = makeValidSyntheticPE(totalBytes: 90_000)
        // Put PE header at offset 0x100 and Wine builtin marker at offset 0x40 (matching real Wine DLL layout)
        wineBuiltinPE[60] = 0x00
        wineBuiltinPE[61] = 0x01
        let marker = Data("Wine builtin DLL".utf8)
        wineBuiltinPE.replaceSubrange(64..<(64 + marker.count), with: marker)
        wineBuiltinPE[0x100] = 0x50
        wineBuiltinPE[0x101] = 0x45
        wineBuiltinPE[0x102] = 0x00
        wineBuiltinPE[0x103] = 0x00
        try wineBuiltinPE.write(to: sys32.appendingPathComponent("vcruntime140.dll"))
        try wineBuiltinPE.write(to: sys32.appendingPathComponent("msvcp140.dll"))
        XCTAssertFalse(NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: prefix.path))

        let freshPlan = NativeRuntimeInstaller.planVerbs(["vcrun2019"], prefixPath: prefix.path)
        XCTAssertEqual(freshPlan.selected, ["vcrun2022"])

        // 4. Prefix with genuine native vcruntime140.dll + msvcp140.dll skips vcrun2015-2019 & vcrun2022
        try makeValidSyntheticPE(totalBytes: 124_544).write(to: sys32.appendingPathComponent("vcruntime140.dll"))
        try makeValidSyntheticPE(totalBytes: 580_000).write(to: sys32.appendingPathComponent("msvcp140.dll"))
        XCTAssertTrue(NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: prefix.path))

        let installedPlan = NativeRuntimeInstaller.planVerbs(["vcrun2015", "vcrun2017", "vcrun2019", "vcrun2022"], prefixPath: prefix.path)
        XCTAssertTrue(installedPlan.selected.isEmpty)
        XCTAssertEqual(installedPlan.skipped.count, 4)
    }

    func testAllScenePresetsAndQuickCardArePureNativeZeroWinetricksAndHaveValidHashes() {
        let legacyVC14: Set<String> = ["vcrun2015", "vcrun2017", "vcrun2019"]
        for preset in WinetricksCatalog.presets {
            let partitioned = NativeRuntimeInstaller.partitionVerbs(preset.verbs)
            XCTAssertTrue(
                partitioned.winetricks.isEmpty,
                "Scene preset '\(preset.id)' must not invoke winetricks, found: \(partitioned.winetricks)"
            )
            XCTAssertEqual(
                Set(preset.verbs).count,
                preset.verbs.count,
                "Scene preset '\(preset.id)' must not contain duplicate verbs"
            )
            XCTAssertTrue(
                Set(preset.verbs.map { $0.lowercased() }).isDisjoint(with: legacyVC14),
                "Scene preset '\(preset.id)' must not contain legacy vcrun2015-2019 verbs"
            )
        }

        XCTAssertFalse(WinetricksCatalog.quickNativeItems.isEmpty)
        for item in WinetricksCatalog.quickNativeItems {
            XCTAssertTrue(
                NativeRuntimeInstaller.supportsNativeInstall(verb: item.verb),
                "Quick runtime card item '\(item.verb)' must use native silent installer"
            )
        }

        // Verify all expected native runtimes are registered and pinned hashes are 64-char hex
        let requiredNative = [
            "vcrun2022", "vcrun2019", "vcrun2017", "vcrun2015",
            "vcrun2013", "vcrun2012", "vcrun2010", "vcrun2008",
            "dotnetdesktop6", "dotnetdesktop8",
            "d3dcompiler_47", "d3dcompiler_43", "d3dx9", "d3dx11_43", "xinput", "xact",
            "lavfilters",
        ]
        let hexChars = CharacterSet(charactersIn: "0123456789abcdef")
        for verb in requiredNative {
            guard let pkg = NativeRuntimeInstaller.package(for: verb) else {
                XCTFail("Missing native runtime package for \(verb)")
                continue
            }
            for artifact in pkg.artifacts {
                if let sha = artifact.sha256 {
                    XCTAssertEqual(sha.count, 64, "Invalid SHA-256 length for \(artifact.id)")
                    XCTAssertTrue(sha.lowercased().unicodeScalars.allSatisfy { hexChars.contains($0) })
                }
            }
        }
    }

    func testPEExecutableValidationRejectsHTMLAndTruncatedFiles() throws {
        let tmp = try makeTempDir("pe-validate")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let goodPE = tmp.appendingPathComponent("valid.exe")
        try makeValidSyntheticPE(totalBytes: 128_000).write(to: goodPE)
        XCTAssertTrue(NativeRuntimeInstaller.validatePEExecutable(at: goodPE, minBytes: 65_536).isValid)

        let htmlRedirect = tmp.appendingPathComponent("redirect.exe")
        try Data(("<!DOCTYPE html><html><body>Captive Portal</body></html>" + String(repeating: " ", count: 100_000)).utf8)
            .write(to: htmlRedirect)
        XCTAssertFalse(NativeRuntimeInstaller.validatePEExecutable(at: htmlRedirect, minBytes: 65_536).isValid)

        let tinyPE = tmp.appendingPathComponent("tiny.exe")
        try makeValidSyntheticPE(totalBytes: 512).write(to: tinyPE)
        XCTAssertFalse(NativeRuntimeInstaller.validatePEExecutable(at: tinyPE, minBytes: 65_536).isValid)

        var badSigData = makeValidSyntheticPE(totalBytes: 100_000)
        badSigData[64] = 0x58
        let badSig = tmp.appendingPathComponent("badsig.exe")
        try badSigData.write(to: badSig)
        XCTAssertFalse(NativeRuntimeInstaller.validatePEExecutable(at: badSig, minBytes: 65_536).isValid)
    }

    func testRecordInstalledVerbIsIdempotentAndReadableByWinetricksRunner() throws {
        let tmp = try makeTempDir("wt-log")
        defer { try? FileManager.default.removeItem(at: tmp) }

        try NativeRuntimeInstaller.recordInstalledVerb("vcrun2022", prefixPath: tmp.path)
        try NativeRuntimeInstaller.recordInstalledVerb("vcrun2022", prefixPath: tmp.path)
        try NativeRuntimeInstaller.recordInstalledVerb("d3dcompiler_47", prefixPath: tmp.path)

        let verbs = WinetricksRunner.readInstalledVerbs(prefixPath: tmp.path)
        XCTAssertEqual(verbs, ["vcrun2022", "d3dcompiler_47"])
    }

    func testFormatDownloadProgressAndElapsed() {
        let line = NativeRuntimeInstaller.formatDownloadProgress(
            label: "vc_redist.x64.exe",
            writtenBytes: Int64(12.4 * 1_048_576.0),
            totalBytes: Int64(24.3 * 1_048_576.0),
            bytesPerSecond: 5.8 * 1_048_576.0
        )
        XCTAssertEqual(line, "正在下载 vc_redist.x64.exe — 12.4 MB / 24.3 MB (5.8 MB/s)")
        XCTAssertEqual(NativeRuntimeInstaller.formatElapsed(0), "00:00")
        XCTAssertEqual(NativeRuntimeInstaller.formatElapsed(75), "01:15")
    }

    func testWinetricksRunnerInjectsAllSixProxyEnvironmentVariables() throws {
        let tmp = try makeTempDir("wt-proxy")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let env = WinetricksRunner.buildEnvironment(
            wineEnv: ["WINEPREFIX": tmp.path],
            wineBinary: "/opt/winecx/bin/wine",
            wineRoot: "/opt/winecx",
            supportDir: tmp,
            proxyURL: "http://127.0.0.1:7890"
        )
        for key in ["http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"] {
            XCTAssertEqual(env[key], "http://127.0.0.1:7890", "Missing proxy env \(key)")
        }
        XCTAssertTrue((env["NO_PROXY"] ?? "").contains("127.0.0.1"))
        XCTAssertTrue((env["no_proxy"] ?? "").contains("localhost"))
    }

    func testDoctorPresentationConsistencyWithoutD3DMetal() {
        // AccelVK installed, D3DMetal-x86 NOT installed
        let accelBadge = DoctorPresentation.graphicsBadge(
            hardwareD3D12Ready: true,
            d3dMetalInstalled: false,
            accelVKInstalled: true,
            dxvkInstalled: false,
            dxmtInstalled: false,
            toolVersion: "Port86 Native",
            airconvVersion: 137
        )
        XCTAssertTrue(accelBadge.ok)
        XCTAssertEqual(accelBadge.zhLabel, "AccelVK (RADV) 就绪")
        XCTAssertFalse(accelBadge.zhLabel.contains("D3D12 Metal 3"))
        XCTAssertFalse(accelBadge.zhSubtitle.contains("AIRCONV"))

        // No optional graphics layer installed
        let wineOnlyBadge = DoctorPresentation.graphicsBadge(
            hardwareD3D12Ready: true,
            d3dMetalInstalled: false,
            accelVKInstalled: false,
            dxvkInstalled: false,
            dxmtInstalled: false,
            toolVersion: "Port86 Native",
            airconvVersion: 137
        )
        XCTAssertFalse(wineOnlyBadge.ok)
        XCTAssertEqual(wineOnlyBadge.zhLabel, "仅内置 WineD3D（可在图形转译层下载 AccelVK / D3DMetal-x86）")
        XCTAssertFalse(wineOnlyBadge.zhLabel.contains("D3D12 Metal 3"))
        XCTAssertFalse(wineOnlyBadge.zhSubtitle.contains("AIRCONV"))

        // D3DMetal-x86 installed
        let d3dBadge = DoctorPresentation.graphicsBadge(
            hardwareD3D12Ready: true,
            d3dMetalInstalled: true,
            accelVKInstalled: false,
            dxvkInstalled: false,
            dxmtInstalled: false,
            toolVersion: "Port86 Native",
            airconvVersion: 137
        )
        XCTAssertTrue(d3dBadge.ok)
        XCTAssertEqual(d3dBadge.zhLabel, "D3D12 Metal 3 就绪")
        XCTAssertTrue(d3dBadge.zhSubtitle.contains("AIRCONV v137"))

        // Capability rows never prompt brew install winetricks or sevenzip
        let rows = DoctorPresentation.capabilityRows(winetricksPath: nil, cabextractPath: nil)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows[0].ok)
        XCTAssertNil(rows[0].copyCommand)
        XCTAssertTrue(rows[1].ok)
        XCTAssertNil(rows[1].copyCommand)
        XCTAssertTrue(rows[2].isOptional)
        XCTAssertEqual(rows[2].copyCommand, "brew install cabextract")
        for row in rows {
            XCTAssertFalse(row.zhDetail.contains("brew install winetricks"))
            XCTAssertFalse(row.zhDetail.contains("brew install sevenzip"))
        }
    }

    func testProcessGroupLauncherTerminatesGrandchildProcessesOnCancel() throws {
        let tmp = try makeTempDir("pgroup-cancel")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let pidFile = tmp.appendingPathComponent("grandchild.pid")

        let spawned = try ProcessGroupLauncher.spawn(
            executable: "/bin/sh",
            arguments: ["-c", "sleep 60 & echo $! > '\(pidFile.path)'; wait"],
            environment: ["PATH": "/usr/bin:/bin"]
        )

        // Wait up to 2s for grandchild PID to be recorded.
        let deadline = Date().addingTimeInterval(2.0)
        var childPID: pid_t = 0
        while Date() < deadline {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = pid_t(text), parsed > 0 {
                childPID = parsed
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertGreaterThan(childPID, 0, "Expected grandchild sleep PID")

        spawned.handle.terminateProcessGroupSync(graceSeconds: 0.25)
        _ = ProcessGroupLauncher.waitForExit(pid: spawned.handle.pid)
        try? spawned.stdoutHandle.close()
        try? spawned.stderrHandle.close()

        // Confirm grandchild is gone (ESRCH)
        Thread.sleep(forTimeInterval: 0.1)
        let alive = Darwin.kill(childPID, 0) == 0
        XCTAssertFalse(alive, "Grandchild process \(childPID) must be terminated by process-group kill")
    }

    func testDotnetDesktopPackagesDefaultToX64OnlyWhileVCRun2022KeepsDualArch() {
        let dotnet6 = NativeRuntimeInstaller.dotnetDesktop6Package
        XCTAssertEqual(dotnet6.artifacts.count, 1)
        XCTAssertEqual(dotnet6.artifacts.first?.id, "dotnetdesktop6-x64")
        XCTAssertTrue(dotnet6.artifacts.first?.cacheFilename.hasSuffix("win-x64.exe") == true)
        XCTAssertFalse(dotnet6.artifacts.contains(where: { $0.cacheFilename.contains("win-x86") }))

        let dotnet8 = NativeRuntimeInstaller.dotnetDesktop8Package
        XCTAssertEqual(dotnet8.artifacts.count, 1)
        XCTAssertEqual(dotnet8.artifacts.first?.id, "dotnetdesktop8-x64")
        XCTAssertTrue(dotnet8.artifacts.first?.cacheFilename.hasSuffix("win-x64.exe") == true)
        XCTAssertFalse(dotnet8.artifacts.contains(where: { $0.cacheFilename.contains("win-x86") }))

        let vc2022 = NativeRuntimeInstaller.vcrun2022Package
        XCTAssertEqual(vc2022.artifacts.count, 2)
        XCTAssertEqual(Set(vc2022.artifacts.map(\.architecture)), Set(["x64", "x86"]))
    }
}
