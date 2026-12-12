import Foundation
import XCTest
@testable import VulmetKit

final class Wave1SecurityAndShortcutTests: XCTestCase {
    // MARK: - P0-9 & P1-18: DesktopAppShortcutBuilder Shell Injection & Bundle Isolation

    func testShortcutEnvKeyValidationRejectsInjectionKeysAndKeepsValidKeys() {
        let maliciousKeys = [
            "FOO;rm -rf /",
            "1BAD",
            "A=B",
            "$(whoami)",
            "",
            "FOO\nBAR",
            "FOO BAR",
            "BAD-KEY",
            "`id`",
        ]
        for key in maliciousKeys {
            XCTAssertFalse(
                DesktopAppShortcutBuilder.isValidEnvironmentVariableKey(key),
                "Expected invalid env key to be rejected: \(key.debugDescription)"
            )
        }

        let validKeys = ["DXVK_HUD", "_MY_VAR_2", "WINEPREFIX", "no_proxy", "A", "_"]
        for key in validKeys {
            XCTAssertTrue(
                DesktopAppShortcutBuilder.isValidEnvironmentVariableKey(key),
                "Expected valid env key to be accepted: \(key)"
            )
        }

        var fullEnv: [String: String] = [
            "DXVK_HUD": "fps",
            "_MY_VAR_2": "enabled",
            "FOO;rm -rf /": "1",
            "1BAD": "1",
            "A=B": "1",
            "$(whoami)": "1",
            "": "1",
        ]
        let selected = DesktopAppShortcutBuilder.selectExportedEnvironment(
            from: fullEnv,
            userEnvKeys: Set(fullEnv.keys)
        )
        XCTAssertEqual(selected, [
            "DXVK_HUD": "fps",
            "_MY_VAR_2": "enabled",
        ])

        // Defense-in-depth: buildLauncherScript must also refuse to emit invalid env keys passed directly.
        fullEnv["INJECT\nEVIL"] = "x"
        let script = DesktopAppShortcutBuilder.buildLauncherScript(DesktopAppShortcutInput(
            title: "SafeGame",
            wineBinary: "/opt/wine/bin/wine",
            exePath: "C:\\Games\\SafeGame.exe",
            environment: fullEnv
        ))
        XCTAssertTrue(script.contains("export DXVK_HUD='fps'"))
        XCTAssertTrue(script.contains("export _MY_VAR_2='enabled'"))
        XCTAssertFalse(script.contains("rm -rf"))
        XCTAssertFalse(script.contains("1BAD"))
        XCTAssertFalse(script.contains("A=B"))
        XCTAssertFalse(script.contains("$(whoami)"))
        XCTAssertFalse(script.contains("INJECT"))
    }

    func testShortcutInfoPlistIsolationBundleIDBackgroundOnlyAndTitleFallback() {
        let plist = DesktopAppShortcutBuilder.buildInfoPlist(
            shortID: "a1b2c3d4",
            title: "   ",
            exePath: "C:\\Games\\My Awesome Game\\Launcher.exe",
            hasCustomIcon: false
        )
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "org.vulmet.shortcut.a1b2c3d4")
        XCTAssertFalse((plist["CFBundleIdentifier"] as? String ?? "").hasPrefix("org.vulmet.app."))
        XCTAssertEqual(plist["LSBackgroundOnly"] as? Bool, true)
        XCTAssertNil(plist["CFBundleDocumentTypes"])
        XCTAssertNil(plist["CFBundleURLTypes"])
        XCTAssertNil(plist["CFBundleIconFile"])

        let bundleName = plist["CFBundleName"] as? String
        XCTAssertEqual(bundleName, "Launcher")
        XCTAssertNotEqual(bundleName, "VulmetApp")
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "Launcher")

        // Empty title AND empty/impersonating exePath must never become "VulmetApp".
        let fallbackEmpty = DesktopAppShortcutBuilder.resolveBundleTitle(title: "", exePath: "")
        XCTAssertEqual(fallbackEmpty, "Windows App")
        XCTAssertNotEqual(fallbackEmpty, "VulmetApp")

        let fallbackImpersonate = DesktopAppShortcutBuilder.resolveBundleTitle(title: "  \n ", exePath: "/tmp/VulmetApp.exe")
        XCTAssertEqual(fallbackImpersonate, "Windows App")
        XCTAssertNotEqual(fallbackImpersonate, "VulmetApp")

        let plistWithIcon = DesktopAppShortcutBuilder.buildInfoPlist(
            shortID: "deadbeef",
            title: "Hades",
            exePath: "C:\\Games\\Hades.exe",
            hasCustomIcon: true
        )
        XCTAssertEqual(plistWithIcon["CFBundleIconFile"] as? String, "AppIcon")
        XCTAssertEqual(plistWithIcon["CFBundleIdentifier"] as? String, "org.vulmet.shortcut.deadbeef")
        XCTAssertEqual(plistWithIcon["LSBackgroundOnly"] as? Bool, true)
    }

    // MARK: - P0-10: PrefixArchiveManager Fail-Closed Parsing, Post-Strip Symlinks & Non-UTF-8

    func testValidateTarListingFailsClosedOnUnparseableLines() {
        let malformedListing = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/
        this is not a valid tar verbose line
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(malformedListing)) { error in
            guard case PrefixArchiveError.unparseableArchiveListing = error else {
                XCTFail("Expected unparseableArchiveListing, got \(error)")
                return
            }
        }

        let truncatedLine = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/
        -rw-r--r--  0 user
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(truncatedLine)) { error in
            guard case PrefixArchiveError.unparseableArchiveListing = error else {
                XCTFail("Expected unparseableArchiveListing, got \(error)")
                return
            }
        }

        let ambiguousSymlink = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/
        lrwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/foo -> bar -> /etc/passwd
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(ambiguousSymlink)) { error in
            guard case PrefixArchiveError.unparseableArchiveListing = error else {
                XCTFail("Expected unparseableArchiveListing, got \(error)")
                return
            }
        }
    }

    func testValidateTarListingAcceptsValidBSDFormatsWithSpacesYearAndLinks() throws {
        let listing = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./
        drwxr-xr-x  0 user staff       0 Dec  8  2024 ./drive_c/
        -rw-r--r--@ 0 user staff      42 Jan  5  2023 ./drive_c/My Game/save file.dat
        -rw-r--r--  0 user staff      16 Dec  8 12:00 ./system.reg
        lrwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/My Game/link -> ../system.reg
        hrw-r--r--  0 user staff       0 Dec  8 12:00 ./drive_c/My Game/hard link.dat link to ./drive_c/My Game/save file.dat
        """
        let inspection = try PrefixArchiveManager.validateTarListing(listing)
        XCTAssertEqual(inspection.entryCount, 6)
        XCTAssertNil(inspection.singleRootFolderName)
        XCTAssertTrue(inspection.hasDriveC)
        XCTAssertTrue(inspection.hasRegistry)
    }

    func testValidateTarListingAndImportRejectPostSingleRootStripSymlinkEscape() throws {
        // 1. Pure listing check: wrapper/escape -> ../OtherContainer escapes after stripping wrapper/.
        let escapingWrappedListing = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 wrapper/
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 wrapper/drive_c/
        -rw-r--r--  0 user staff       9 Dec  8 12:00 wrapper/system.reg
        lrwxr-xr-x  0 user staff       0 Dec  8 12:00 wrapper/escape -> ../OtherContainer
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(escapingWrappedListing)) { error in
            guard case PrefixArchiveError.escapingSymlinkDetected = error else {
                XCTFail("Expected escapingSymlinkDetected after single-root strip, got \(error)")
                return
            }
        }

        // 2. Real tar.gz archive check via importPrefix.
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("vulmet-strip-escape-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let srcRoot = sandbox.appendingPathComponent("src", isDirectory: true)
        let wrapperDir = srcRoot.appendingPathComponent("wrapper", isDirectory: true)
        let prefixesRoot = sandbox.appendingPathComponent("Prefixes", isDirectory: true)
        let archiveURL = sandbox.appendingPathComponent("malicious.tar.gz")

        try fm.createDirectory(at: wrapperDir.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try Data("REGEDIT4\n".utf8).write(to: wrapperDir.appendingPathComponent("system.reg"))
        try fm.createSymbolicLink(
            atPath: wrapperDir.appendingPathComponent("escape").path,
            withDestinationPath: "../OtherContainer"
        )

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-czf", archiveURL.path, "-C", srcRoot.path, "wrapper"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        XCTAssertThrowsError(try PrefixArchiveManager.importPrefix(
            archiveURL: archiveURL,
            destinationName: "VictimBox",
            destinationParent: prefixesRoot
        )) { error in
            guard case PrefixArchiveError.escapingSymlinkDetected = error else {
                XCTFail("Expected escapingSymlinkDetected on importPrefix, got \(error)")
                return
            }
        }
        XCTAssertFalse(fm.fileExists(atPath: prefixesRoot.appendingPathComponent("VictimBox").path))
    }

    func testNonUTF8ArchiveListingDoesNotCollapseOrBypassValidation() throws {
        // Valid archive listing containing raw GBK bytes (\xB2\xE2\xCA\xD4) must still validate.
        var validData = Data("drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/\n".utf8)
        validData.append(Data("-rw-r--r--  0 user staff      12 Dec  8 12:00 ./drive_c/".utf8))
        validData.append(Data([0xB2, 0xE2, 0xCA, 0xD4]))
        validData.append(Data(".txt\n".utf8))
        validData.append(Data("-rw-r--r--  0 user staff       9 Dec  8 12:00 ./system.reg\n".utf8))

        let inspection = try PrefixArchiveManager.validateTarListing(validData)
        XCTAssertEqual(inspection.entryCount, 3)
        XCTAssertTrue(inspection.hasDriveC)
        XCTAssertTrue(inspection.hasRegistry)

        // Malicious traversal entry with non-UTF-8 bytes must STILL be rejected (never bypassed).
        var maliciousData = validData
        maliciousData.append(Data("-rw-r--r--  0 user staff       5 Dec  8 12:00 ../evil_".utf8))
        maliciousData.append(Data([0xFF, 0xFE]))
        maliciousData.append(Data(".txt\n".utf8))

        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(maliciousData)) { error in
            guard case PrefixArchiveError.pathTraversalDetected = error else {
                XCTFail("Expected pathTraversalDetected with non-UTF-8 bytes, got \(error)")
                return
            }
        }
    }

    // MARK: - P1-7: createPrefix Path Traversal Validation

    func testPrefixPathValidationRejectsTraversalAndAcceptsSafeContainerNames() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("vulmet-prefix-validation-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let prefixesRoot = sandbox.appendingPathComponent("Prefixes", isDirectory: true)
        try fm.createDirectory(at: prefixesRoot, withIntermediateDirectories: true)

        let invalidNames = [
            "",
            "   ",
            "\t\n",
            ".",
            "..",
            "../escape",
            "a/b",
            "a\\b",
            "bad\0name",
            "line1\nline2",
        ]
        for badName in invalidNames {
            XCTAssertThrowsError(
                try PrefixPathValidation.validatedManagedPrefixURL(name: badName, managedPrefixesRoot: prefixesRoot),
                "Expected invalid container name to be rejected: \(badName.debugDescription)"
            )
        }

        // Symlink inside Prefixes/ pointing outside Prefixes/ must also be rejected.
        let outsideDir = sandbox.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let escapingSymlink = prefixesRoot.appendingPathComponent("LinkedOutside")
        try fm.createSymbolicLink(atPath: escapingSymlink.path, withDestinationPath: outsideDir.path)
        XCTAssertThrowsError(try PrefixPathValidation.validatedManagedPrefixURL(
            name: "LinkedOutside",
            managedPrefixesRoot: prefixesRoot
        )) { error in
            guard case PrefixPathValidationError.destinationEscapesManagedRoot = error else {
                XCTFail("Expected destinationEscapesManagedRoot, got \(error)")
                return
            }
        }

        // Valid container names resolve strictly inside Prefixes/.
        let validNames = ["DefaultApps", "My Game 2026", "中文容器"]
        let expectedParent = prefixesRoot.standardizedFileURL.path
        for name in validNames {
            let resolved = try PrefixPathValidation.validatedManagedPrefixURL(
                name: "  \(name)  ",
                managedPrefixesRoot: prefixesRoot
            )
            XCTAssertEqual(resolved.lastPathComponent, name)
            XCTAssertEqual(resolved.deletingLastPathComponent().path, expectedParent)
            XCTAssertTrue(resolved.path.hasPrefix(expectedParent + "/"))
        }
    }
}
