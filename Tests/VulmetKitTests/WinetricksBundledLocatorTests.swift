import Foundation
import XCTest
@testable import VulmetKit

final class WinetricksBundledLocatorTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-wt-bundled-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    private func writeStubWinetricks(at url: URL, executable: Bool) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = Data("#!/bin/sh\n# winetricks stub for Port86 locator unit tests — valid script header\necho ok\n".utf8)
        try payload.write(to: url)
        try fm.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
    }

    func testSearchCandidatePriorityOrderAndDeduplication() {
        let bundleResources = tempRoot.appendingPathComponent("Port86.app/Contents/Resources", isDirectory: true)
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)
        let customBinA = tempRoot.appendingPathComponent("CustomBinA", isDirectory: true)
        let customBinB = tempRoot.appendingPathComponent("CustomBinB", isDirectory: true)

        XCTAssertEqual(
            WinetricksRunner.bundledWinetricksURL(bundleResourceURL: bundleResources)?.path,
            bundleResources.appendingPathComponent("tools/winetricks").path
        )
        XCTAssertNil(WinetricksRunner.bundledWinetricksURL(bundleResourceURL: nil))

        let candidates = WinetricksRunner.winetricksSearchCandidates(
            supportDir: supportDir,
            extraPaths: [
                "",
                "/opt/homebrew/bin",
                customBinA.path,
                "/usr/local/bin",
                customBinA.path,
                customBinB.path,
                supportDir.appendingPathComponent("Tools").path,
            ],
            bundleResourceURL: bundleResources
        )

        XCTAssertEqual(
            candidates,
            [
                bundleResources.appendingPathComponent("tools/winetricks").path,
                supportDir.appendingPathComponent("Tools/winetricks").path,
                "/opt/homebrew/bin/winetricks",
                "/usr/local/bin/winetricks",
                customBinA.appendingPathComponent("winetricks").path,
                customBinB.appendingPathComponent("winetricks").path,
            ]
        )

        let withoutBundle = WinetricksRunner.winetricksSearchCandidates(
            supportDir: supportDir,
            extraPaths: [customBinA.path],
            bundleResourceURL: nil
        )
        XCTAssertEqual(
            withoutBundle,
            [
                supportDir.appendingPathComponent("Tools/winetricks").path,
                "/opt/homebrew/bin/winetricks",
                "/usr/local/bin/winetricks",
                customBinA.appendingPathComponent("winetricks").path,
            ]
        )
    }

    func testInspectHostToolsPrefersBundledOverManagedWinetricks() throws {
        let bundleResources = tempRoot.appendingPathComponent("BundleResources", isDirectory: true)
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)
        let extraBin = tempRoot.appendingPathComponent("ExtraBin", isDirectory: true)

        let bundledScript = bundleResources.appendingPathComponent("tools/winetricks")
        let managedScript = supportDir.appendingPathComponent("Tools/winetricks")
        let extraScript = extraBin.appendingPathComponent("winetricks")

        try writeStubWinetricks(at: bundledScript, executable: true)
        try writeStubWinetricks(at: managedScript, executable: true)
        try writeStubWinetricks(at: extraScript, executable: true)

        let check = WinetricksRunner.inspectHostTools(
            supportDir: supportDir,
            environment: ["PATH": extraBin.path],
            bundleResourceURL: bundleResources
        )
        XCTAssertTrue(check.hasWinetricks)
        XCTAssertEqual(check.winetricksPath, bundledScript.path)
    }

    func testInspectHostToolsFallsBackToManagedWhenBundledAbsentOrNonExecutable() throws {
        let bundleResources = tempRoot.appendingPathComponent("BundleResources", isDirectory: true)
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)
        let extraBin = tempRoot.appendingPathComponent("ExtraBin", isDirectory: true)

        let bundledScript = bundleResources.appendingPathComponent("tools/winetricks")
        let managedScript = supportDir.appendingPathComponent("Tools/winetricks")
        try writeStubWinetricks(at: managedScript, executable: true)

        // Case 1: Bundled script is absent -> falls back to supportDir/Tools/winetricks.
        let checkAbsent = WinetricksRunner.inspectHostTools(
            supportDir: supportDir,
            environment: ["PATH": extraBin.path],
            bundleResourceURL: bundleResources
        )
        XCTAssertEqual(checkAbsent.winetricksPath, managedScript.path)

        // Case 2: Bundled script exists but is not executable -> falls back to supportDir/Tools/winetricks.
        try writeStubWinetricks(at: bundledScript, executable: false)
        let checkNonExec = WinetricksRunner.inspectHostTools(
            supportDir: supportDir,
            environment: ["PATH": extraBin.path],
            bundleResourceURL: bundleResources
        )
        XCTAssertEqual(checkNonExec.winetricksPath, managedScript.path)
    }

    func testInspectHostToolsFallsBackToExtraPathsOrSystemWhenBundledAndManagedAbsent() throws {
        let bundleResources = tempRoot.appendingPathComponent("BundleResources", isDirectory: true)
        let supportDir = tempRoot.appendingPathComponent("Support", isDirectory: true)
        let extraBin = tempRoot.appendingPathComponent("ExtraBin", isDirectory: true)
        let extraScript = extraBin.appendingPathComponent("winetricks")
        try writeStubWinetricks(at: extraScript, executable: true)

        let fm = FileManager.default
        let expectedPath: String
        if fm.isExecutableFile(atPath: "/opt/homebrew/bin/winetricks") {
            expectedPath = "/opt/homebrew/bin/winetricks"
        } else if fm.isExecutableFile(atPath: "/usr/local/bin/winetricks") {
            expectedPath = "/usr/local/bin/winetricks"
        } else {
            expectedPath = extraScript.path
        }

        let check = WinetricksRunner.inspectHostTools(
            supportDir: supportDir,
            environment: ["PATH": extraBin.path],
            bundleResourceURL: bundleResources
        )
        XCTAssertTrue(check.hasWinetricks)
        XCTAssertEqual(check.winetricksPath, expectedPath)

        let checkNilBundle = WinetricksRunner.inspectHostTools(
            supportDir: supportDir,
            environment: ["PATH": extraBin.path],
            bundleResourceURL: nil
        )
        XCTAssertEqual(checkNilBundle.winetricksPath, expectedPath)
    }

    func testNativeRuntimePartitionStillRoutesVcrun2022ToNativePath() {
        let partitioned = NativeRuntimeInstaller.partitionVerbs(["vcrun2022", "corefonts"])
        XCTAssertEqual(partitioned.native, ["vcrun2022"])
        XCTAssertEqual(partitioned.winetricks, ["corefonts"])
    }

    func testRepoBundledWinetricksScriptIsValidAndExecutable() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Port86KitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Port86
        let bundled = repoRoot.appendingPathComponent("Resources/tools/winetricks")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bundled.path))
        let data = try Data(contentsOf: bundled)
        XCTAssertTrue(WinetricksRunner.isValidWinetricksScript(data))
    }
}
