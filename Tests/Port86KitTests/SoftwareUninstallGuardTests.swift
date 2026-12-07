import XCTest
@testable import Port86Kit

final class SoftwareUninstallGuardTests: XCTestCase {
    private var tempRoot: URL!
    private var prefixURL: URL!
    private var driveCURL: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-uninstall-guard-\(UUID().uuidString)", isDirectory: true)
        prefixURL = tempRoot.appendingPathComponent("prefix", isDirectory: true)
        driveCURL = prefixURL.appendingPathComponent("drive_c", isDirectory: true)
        try FileManager.default.createDirectory(at: driveCURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testGreenSymlinkSafeExternalSourceAllowed() throws {
        let fm = FileManager.default
        let externalApp = tempRoot.appendingPathComponent("MyPortableApp", isDirectory: true)
        let externalBin = externalApp.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: externalBin, withIntermediateDirectories: true)
        let exeInSource = externalBin.appendingPathComponent("app.exe")
        try Data("MZ".utf8).write(to: exeInSource)

        let port86Apps = driveCURL.appendingPathComponent("Port86Apps", isDirectory: true)
        try fm.createDirectory(at: port86Apps, withIntermediateDirectories: true)
        let linkURL = port86Apps.appendingPathComponent("MyPortableApp")
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: externalApp)

        let exeViaLink = linkURL.appendingPathComponent("bin/app.exe").path
        let plan = SoftwareUninstallGuard.inspect(
            executablePath: exeViaLink,
            prefixPath: prefixURL.path
        )

        guard case let .greenSymlink(symlinkURL, resolvedSourceURL, canTrashSource, sourceRefusalReason) = plan.kind else {
            XCTFail("Expected .greenSymlink, got \(plan.kind)")
            return
        }

        let expectedLink = linkURL.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent("MyPortableApp")
        XCTAssertEqual(symlinkURL.path, expectedLink.path)
        XCTAssertNotEqual(symlinkURL.lastPathComponent, "Port86Apps")
        XCTAssertEqual(resolvedSourceURL?.path, externalApp.resolvingSymlinksInPath().path)
        XCTAssertTrue(canTrashSource)
        XCTAssertNil(sourceRefusalReason)
    }

    func testGreenSymlinkRefusesProtectedExternalSources() throws {
        let fm = FileManager.default
        let port86Apps = driveCURL.appendingPathComponent("Port86Apps", isDirectory: true)
        try fm.createDirectory(at: port86Apps, withIntermediateDirectories: true)

        let home = fm.homeDirectoryForCurrentUser
        let dangerousTargets: [URL] = [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/System"),
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Library"),
            URL(fileURLWithPath: "/Users"),
            URL(fileURLWithPath: "/Volumes"),
            URL(fileURLWithPath: "/Volumes/Macintosh HD"),
            home,
            home.appendingPathComponent("Desktop"),
            home.appendingPathComponent("Downloads"),
            home.appendingPathComponent("Documents"),
            home.appendingPathComponent("Movies"),
            home.appendingPathComponent("Music"),
            home.appendingPathComponent("Pictures"),
            home.appendingPathComponent("Library"),
            prefixURL,
            tempRoot, // ancestor of Wine prefix
        ]

        for target in dangerousTargets {
            let check = SoftwareUninstallGuard.validateExternalSourceTrashDirectory(
                target,
                prefixPath: prefixURL.path
            )
            XCTAssertFalse(check.allowed, "Expected external source '\(target.path)' to be refused")
            XCTAssertNotNil(check.reason)
        }

        // Also test live symlink pointing to user Desktop -> detects greenSymlink but refuses trashing source
        let desktop = home.appendingPathComponent("Desktop")
        if fm.fileExists(atPath: desktop.path) {
            let badLink = port86Apps.appendingPathComponent("DesktopLink")
            try fm.createSymbolicLink(at: badLink, withDestinationURL: desktop)
            let plan = SoftwareUninstallGuard.inspect(
                executablePath: badLink.appendingPathComponent("tool.exe").path,
                prefixPath: prefixURL.path
            )
            guard case let .greenSymlink(symlinkURL, _, canTrashSource, sourceRefusalReason) = plan.kind else {
                XCTFail("Expected .greenSymlink, got \(plan.kind)")
                return
            }
            XCTAssertEqual(symlinkURL.lastPathComponent, "DesktopLink")
            XCTAssertFalse(canTrashSource)
            XCTAssertNotNil(sourceRefusalReason)
        }
    }

    func testContainerInstalledAllowedPaths() throws {
        let fm = FileManager.default
        let cases: [(exeRel: String, expectedDirRel: String)] = [
            ("Program Files/MyApp/app.exe", "Program Files/MyApp"),
            ("Program Files (x86)/IndieApp/run.exe", "Program Files (x86)/IndieApp"),
            ("Games/MyGame/bin/game.exe", "Games/MyGame"),
            ("Games/UnrealGame/Binaries/Win64/Game-Win64-Shipping.exe", "Games/UnrealGame"),
            ("users/crossover/AppData/Local/MyTool/tool.exe", "users/crossover/AppData/Local/MyTool"),
        ]

        let realDriveC = driveCURL.resolvingSymlinksInPath()
        for item in cases {
            let exeURL = driveCURL.appendingPathComponent(item.exeRel)
            try fm.createDirectory(at: exeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: exeURL)

            let plan = SoftwareUninstallGuard.inspect(
                executablePath: exeURL.path,
                prefixPath: prefixURL.path
            )
            guard case let .containerInstalled(appDir, canTrash, refusal) = plan.kind else {
                XCTFail("Expected .containerInstalled for \(item.exeRel), got \(plan.kind)")
                continue
            }
            let expectedDir = realDriveC.appendingPathComponent(item.expectedDirRel).path
            XCTAssertEqual(appDir?.path, expectedDir, "Wrong app dir for \(item.exeRel)")
            XCTAssertTrue(canTrash, "Expected \(item.exeRel) to allow trashing, got refusal: \(refusal ?? "nil")")
            XCTAssertNil(refusal)
        }
    }

    func testProtectedContainerDirectoriesStrictlyRefused() throws {
        let protectedRelativePaths: [String] = [
            "", // drive_c itself
            "windows",
            "windows/system32",
            "windows/syswow64",
            "Program Files",
            "Program Files (x86)",
            "Program Files/Common Files",
            "Program Files (x86)/Common Files",
            "Program Files/Internet Explorer",
            "Program Files/Windows Media Player",
            "Program Files/Windows NT",
            "ProgramData",
            "ProgramData/Microsoft",
            "users",
            "users/crossover",
            "users/crossover/Desktop",
            "users/crossover/Documents",
            "users/crossover/Downloads",
            "users/crossover/AppData",
            "users/crossover/AppData/Local",
            "users/crossover/AppData/Roaming",
            "users/crossover/AppData/LocalLow",
            "users/crossover/Start Menu",
            "users/crossover/Saved Games",
            "Port86Apps",
            "Port86",
        ]

        for rel in protectedRelativePaths {
            let target = rel.isEmpty ? driveCURL! : driveCURL.appendingPathComponent(rel)
            let check = SoftwareUninstallGuard.validateContainerTrashDirectory(
                target,
                inPrefix: prefixURL.path
            )
            XCTAssertFalse(check.allowed, "Expected protected path 'drive_c/\(rel)' to be refused")
            XCTAssertNotNil(check.reason)
        }

        // Prefix root itself must also be refused
        let prefixCheck = SoftwareUninstallGuard.validateContainerTrashDirectory(
            prefixURL,
            inPrefix: prefixURL.path
        )
        XCTAssertFalse(prefixCheck.allowed)
        XCTAssertNotNil(prefixCheck.reason)
    }

    func testTraversalAndSymlinkEscapeRefused() throws {
        let fm = FileManager.default

        // Path traversal ../..
        let traversalURL = URL(fileURLWithPath: driveCURL.path + "/Games/../../outside")
        let traversalCheck = SoftwareUninstallGuard.validateContainerTrashDirectory(
            traversalURL,
            inPrefix: prefixURL.path
        )
        XCTAssertFalse(traversalCheck.allowed)
        XCTAssertNotNil(traversalCheck.reason)

        let inspectTraversal = SoftwareUninstallGuard.inspect(
            executablePath: driveCURL.path + "/Games/../../evil.exe",
            prefixPath: prefixURL.path
        )
        if case .externalOrUnsupported = inspectTraversal.kind {
            // expected
        } else {
            XCTFail("Expected .externalOrUnsupported for traversal path, got \(inspectTraversal.kind)")
        }

        // Symlink inside drive_c escaping outside drive_c
        let outsideDir = tempRoot.appendingPathComponent("OutsideSecret", isDirectory: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let gamesDir = driveCURL.appendingPathComponent("Games", isDirectory: true)
        try fm.createDirectory(at: gamesDir, withIntermediateDirectories: true)
        let escapeLink = gamesDir.appendingPathComponent("EscapeApp")
        try fm.createSymbolicLink(at: escapeLink, withDestinationURL: outsideDir)

        let escapeCheck = SoftwareUninstallGuard.validateContainerTrashDirectory(
            escapeLink,
            inPrefix: prefixURL.path
        )
        XCTAssertFalse(escapeCheck.allowed)
        XCTAssertNotNil(escapeCheck.reason)

        let nestedUnderEscape = escapeLink.appendingPathComponent("SubFolder")
        try fm.createDirectory(at: outsideDir.appendingPathComponent("SubFolder"), withIntermediateDirectories: true)
        let nestedEscapeCheck = SoftwareUninstallGuard.validateContainerTrashDirectory(
            nestedUnderEscape,
            inPrefix: prefixURL.path
        )
        XCTAssertFalse(nestedEscapeCheck.allowed)
        XCTAssertNotNil(nestedEscapeCheck.reason)
    }

    func testExePlacedDirectlyInProtectedDirectoryRefusesParentTrash() throws {
        let fm = FileManager.default
        let directDriveCExe = driveCURL.appendingPathComponent("foo.exe")
        try Data("MZ".utf8).write(to: directDriveCExe)
        let plan1 = SoftwareUninstallGuard.inspect(
            executablePath: directDriveCExe.path,
            prefixPath: prefixURL.path
        )
        guard case let .containerInstalled(_, canTrash1, reason1) = plan1.kind else {
            XCTFail("Expected .containerInstalled, got \(plan1.kind)")
            return
        }
        XCTAssertFalse(canTrash1)
        XCTAssertNotNil(reason1)

        let programFiles = driveCURL.appendingPathComponent("Program Files", isDirectory: true)
        try fm.createDirectory(at: programFiles, withIntermediateDirectories: true)
        let directPFExe = programFiles.appendingPathComponent("foo.exe")
        try Data("MZ".utf8).write(to: directPFExe)
        let plan2 = SoftwareUninstallGuard.inspect(
            executablePath: directPFExe.path,
            prefixPath: prefixURL.path
        )
        guard case let .containerInstalled(_, canTrash2, reason2) = plan2.kind else {
            XCTFail("Expected .containerInstalled, got \(plan2.kind)")
            return
        }
        XCTAssertFalse(canTrash2)
        XCTAssertNotNil(reason2)
    }

    func testCrossOverBottleReturnsCrossOverManaged() {
        let plan = SoftwareUninstallGuard.inspect(
            executablePath: "/Users/test/Library/Application Support/CrossOver/Bottles/Demo/drive_c/app.exe",
            prefixPath: "/Users/test/Library/Application Support/CrossOver/Bottles/Demo",
            isCrossOverBottle: true,
            crossoverBottleName: "Demo"
        )
        XCTAssertEqual(plan.kind, .crossoverManaged(bottleName: "Demo"))
    }
}
