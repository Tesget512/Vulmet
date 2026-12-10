import Foundation
import XCTest
@testable import Port86Kit

final class RunCommandRoutingTests: XCTestCase {
    func testClassifySupportedExtensionsCaseInsensitively() {
        XCTAssertEqual(WindowsExecutableKind.classify(path: "/tmp/Game.EXE"), .exe)
        XCTAssertEqual(WindowsExecutableKind.classify(path: "/tmp/installer.msi"), .msi)
        XCTAssertEqual(WindowsExecutableKind.classify(path: "/tmp/launch.BAT"), .bat)
        XCTAssertEqual(WindowsExecutableKind.classify(path: "  /tmp/script.cmd  "), .cmd)
        XCTAssertNil(WindowsExecutableKind.classify(path: "/tmp/readme.txt"))
        XCTAssertNil(WindowsExecutableKind.classify(path: ""))
    }

    func testRecommendedActionDetectsInstallersVsDirectRun() {
        XCTAssertEqual(IncomingFileActionKind.recommendedAction(for: "/tmp/App.msi"), .installer)
        XCTAssertEqual(IncomingFileActionKind.recommendedAction(for: "/tmp/SteamSetup.exe"), .installer)
        XCTAssertEqual(IncomingFileActionKind.recommendedAction(for: "/tmp/vc_redist.x64.exe"), .installer)
        XCTAssertEqual(IncomingFileActionKind.recommendedAction(for: "/tmp/MyGame.exe"), .temporaryRun)
        XCTAssertEqual(IncomingFileActionKind.recommendedAction(for: "/tmp/start.bat"), .temporaryRun)
        XCTAssertEqual(IncomingFileActionKind.recommendedAction(for: "/tmp/run.cmd"), .temporaryRun)
    }

    func testBuildWineArgumentsHandlesExeMsiBatCmdAndVirtualDesktop() {
        XCTAssertEqual(
            WineCommandInvocation.buildWineArguments(
                exePath: "/games/foo.exe",
                appArguments: ["-windowed", "--skip-intro"]
            ),
            ["/games/foo.exe", "-windowed", "--skip-intro"]
        )
        XCTAssertEqual(
            WineCommandInvocation.buildWineArguments(
                exePath: "/downloads/pkg.msi",
                appArguments: ["/qn"]
            ),
            ["msiexec", "/i", "/downloads/pkg.msi", "/qn"]
        )
        XCTAssertEqual(
            WineCommandInvocation.buildWineArguments(
                exePath: "/scripts/run.bat",
                appArguments: ["arg1"]
            ),
            ["cmd", "/c", "/scripts/run.bat", "arg1"]
        )
        XCTAssertEqual(
            WineCommandInvocation.buildWineArguments(
                exePath: "/scripts/helper.cmd",
                appArguments: [],
                virtualDesktopEnabled: true,
                virtualDesktopResolution: "1920x1080"
            ),
            ["explorer", "/desktop=Vulmet,1920x1080", "cmd", "/c", "/scripts/helper.cmd"]
        )
    }

    func testDefaultTitleAndWorkingDirectory() {
        XCTAssertEqual(WineCommandInvocation.defaultTitle(forPath: "/tmp/CoolGame.exe"), "CoolGame")
        XCTAssertEqual(WineCommandInvocation.defaultTitle(forPath: "C:\\Games\\App.exe"), "App")
        XCTAssertEqual(WineCommandInvocation.defaultTitle(forPath: "   "), "Windows Command")
        XCTAssertEqual(WineCommandInvocation.defaultWorkingDirectory(forPath: "/Users/test/Games/app.exe"), "/Users/test/Games")
        XCTAssertEqual(WineCommandInvocation.defaultWorkingDirectory(forPath: "C:\\Games\\app.exe"), "")
    }

    func testSupportedIncomingURLAcceptsDirectoriesAndExecutablesOnly() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-m1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        XCTAssertTrue(WineCommandInvocation.isSupportedIncomingURL(tmpDir))
        XCTAssertTrue(WineCommandInvocation.isSupportedIncomingURL(tmpDir.appendingPathComponent("tool.exe")))
        XCTAssertTrue(WineCommandInvocation.isSupportedIncomingURL(tmpDir.appendingPathComponent("pkg.msi")))
        XCTAssertTrue(WineCommandInvocation.isSupportedIncomingURL(tmpDir.appendingPathComponent("run.bat")))
        XCTAssertTrue(WineCommandInvocation.isSupportedIncomingURL(tmpDir.appendingPathComponent("run.cmd")))
        XCTAssertFalse(WineCommandInvocation.isSupportedIncomingURL(tmpDir.appendingPathComponent("notes.md")))
    }

    func testIncomingFileRequestPreservesPreselectedPrefix() {
        let url = URL(fileURLWithPath: "/tmp/Game.exe")
        let req = IncomingFileRequest(
            fileURL: url,
            kind: .exe,
            preselectedPrefixPath: "/Users/test/Prefixes/Gaming"
        )
        XCTAssertEqual(req.preselectedPrefixPath, "/Users/test/Prefixes/Gaming")
        XCTAssertEqual(req.recommendedAction, .temporaryRun)
    }
}
