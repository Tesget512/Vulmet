import Foundation
import XCTest
@testable import VulmetKit

final class PrefixArchiveAndExternalMountTests: XCTestCase {
    func testValidateTarListingBlocksPathTraversalAndAbsolutePaths() {
        let traversalListing = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/
        -rw-r--r--  0 user staff      12 Dec  8 12:00 ../evil.txt
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(traversalListing)) { error in
            guard case PrefixArchiveError.pathTraversalDetected = error else {
                XCTFail("Expected pathTraversalDetected, got \(error)")
                return
            }
        }

        let absListing = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 drive_c/
        -rw-r--r--  0 user staff      12 Dec  8 12:00 /etc/passwd
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(absListing)) { error in
            guard case PrefixArchiveError.pathTraversalDetected = error else {
                XCTFail("Expected pathTraversalDetected, got \(error)")
                return
            }
        }
    }

    func testValidateTarListingBlocksEscapingSymlinksAndDeviceNodes() {
        let absSymlink = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/
        lrwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/escape -> /etc/passwd
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(absSymlink)) { error in
            guard case PrefixArchiveError.escapingSymlinkDetected = error else {
                XCTFail("Expected escapingSymlinkDetected, got \(error)")
                return
            }
        }

        let relEscapingSymlink = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/
        lrwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/sub -> ../../outside
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(relEscapingSymlink)) { error in
            guard case PrefixArchiveError.escapingSymlinkDetected = error else {
                XCTFail("Expected escapingSymlinkDetected, got \(error)")
                return
            }
        }

        let deviceEntry = """
        drwxr-xr-x  0 user staff       0 Dec  8 12:00 ./drive_c/
        crw-r--r--  0 user staff    1, 3 Dec  8 12:00 ./drive_c/null
        """
        XCTAssertThrowsError(try PrefixArchiveManager.validateTarListing(deviceEntry)) { error in
            guard case PrefixArchiveError.unsupportedEntryType = error else {
                XCTFail("Expected unsupportedEntryType, got \(error)")
                return
            }
        }
    }

    func testExternalPrefixMountUnmountNeverDeletesUserDirectory() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("port86-ext-mount-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let managedRoot = sandbox.appendingPathComponent("ManagedPrefixes", isDirectory: true)
        let externalSSD = sandbox.appendingPathComponent("ExternalSSD/MySteamBox", isDirectory: true)
        let nonPrefixDir = sandbox.appendingPathComponent("ExternalSSD/RandomPhotos", isDirectory: true)
        let registryURL = sandbox.appendingPathComponent("external-prefixes.json")

        try fm.createDirectory(at: managedRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalSSD.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try fm.createDirectory(at: nonPrefixDir, withIntermediateDirectories: true)
        let sentinelFile = externalSSD.appendingPathComponent("drive_c/savegame.dat")
        try Data("important-save-data".utf8).write(to: sentinelFile)

        // Non-Wine folder must be rejected
        XCTAssertThrowsError(try ExternalPrefixRegistry.mount(
            path: nonPrefixDir.path,
            registryURL: registryURL,
            managedPrefixesRoot: managedRoot.path
        ))

        // Valid external Wine prefix mounts and persists
        let mounted = try ExternalPrefixRegistry.mount(
            path: externalSSD.path,
            registryURL: registryURL,
            managedPrefixesRoot: managedRoot.path
        )
        XCTAssertEqual(mounted.count, 1)
        XCTAssertTrue(ExternalPrefixRegistry.isExternalPrefix(externalSSD.path, managedPrefixesRoot: managedRoot.path))

        // Unmount removes from registry ONLY and leaves user's external files 100% untouched
        let afterUnmount = try ExternalPrefixRegistry.unmount(path: externalSSD.path, registryURL: registryURL)
        XCTAssertTrue(afterUnmount.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: sentinelFile.path))
        XCTAssertEqual(try String(contentsOf: sentinelFile, encoding: .utf8), "important-save-data")
    }

    func testRenamePrefixMovesDirectoryAndUpdatesExternalRegistry() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("port86-rename-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let oldDir = sandbox.appendingPathComponent("OldName", isDirectory: true)
        let registryURL = sandbox.appendingPathComponent("external-prefixes.json")
        try fm.createDirectory(at: oldDir.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try PrefixArchiveManager.rebuildDosDevices(in: oldDir)
        _ = try ExternalPrefixRegistry.mount(path: oldDir.path, registryURL: registryURL)

        let newPath = try ExternalPrefixRegistry.renamePrefix(
            at: oldDir.path,
            toNewName: "NewGameBox",
            registryURL: registryURL
        )
        XCTAssertEqual(URL(fileURLWithPath: newPath).lastPathComponent, "NewGameBox")
        XCTAssertFalse(fm.fileExists(atPath: oldDir.path))
        XCTAssertTrue(fm.fileExists(atPath: newPath + "/drive_c"))
        let persisted = ExternalPrefixRegistry.load(from: registryURL)
        XCTAssertEqual(persisted, [ExternalPrefixRegistry.normalizePath(newPath)])
    }

    func testExportDeleteRestoreRoundTripRebuildsDosDevicesAndSkipsCaches() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("port86-archive-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let prefixesRoot = sandbox.appendingPathComponent("Prefixes", isDirectory: true)
        let srcPrefix = prefixesRoot.appendingPathComponent("OriginalBox", isDirectory: true)
        let archiveURL = sandbox.appendingPathComponent("OriginalBox-backup.tar.gz")

        try fm.createDirectory(at: srcPrefix.appendingPathComponent("drive_c/users/tester/Documents"), withIntermediateDirectories: true)
        try Data("REGEDIT4\n".utf8).write(to: srcPrefix.appendingPathComponent("system.reg"))
        try Data("hello save".utf8).write(to: srcPrefix.appendingPathComponent("drive_c/users/tester/Documents/save.txt"))
        try Data("cache-noise".utf8).write(to: srcPrefix.appendingPathComponent("game.dxvk-cache"))
        try PrefixArchiveManager.rebuildDosDevices(in: srcPrefix)

        // 1. Export
        let exported = try PrefixArchiveManager.exportPrefix(
            prefixPath: srcPrefix.path,
            destinationArchiveURL: archiveURL
        )
        XCTAssertGreaterThan(exported.archiveBytes, 0)
        XCTAssertTrue(fm.fileExists(atPath: archiveURL.path))

        // 2. Delete original
        try fm.removeItem(at: srcPrefix)
        XCTAssertFalse(fm.fileExists(atPath: srcPrefix.path))

        // 3. Restore
        let imported = try PrefixArchiveManager.importPrefix(
            archiveURL: archiveURL,
            destinationName: "RestoredBox",
            destinationParent: prefixesRoot
        )
        let restoredRoot = URL(fileURLWithPath: imported.restoredPrefixPath, isDirectory: true)
        XCTAssertTrue(fm.fileExists(atPath: restoredRoot.appendingPathComponent("system.reg").path))
        XCTAssertEqual(
            try String(contentsOf: restoredRoot.appendingPathComponent("drive_c/users/tester/Documents/save.txt"), encoding: .utf8),
            "hello save"
        )
        // Large DXVK cache must have been skipped during export
        XCTAssertFalse(fm.fileExists(atPath: restoredRoot.appendingPathComponent("game.dxvk-cache").path))
        // dosdevices/c: and z: must be freshly rebuilt
        XCTAssertEqual(
            try fm.destinationOfSymbolicLink(atPath: restoredRoot.appendingPathComponent("dosdevices/c:").path),
            "../drive_c"
        )
        XCTAssertEqual(
            try fm.destinationOfSymbolicLink(atPath: restoredRoot.appendingPathComponent("dosdevices/z:").path),
            "/"
        )
    }

    func testDanglingDriveSymlinkReportsTargetPathAndPrunesOrphanDeviceLinks() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("port86-dosdevices-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let prefix = sandbox.appendingPathComponent("TestBox", isDirectory: true)
        let dosDir = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        let volumeDir = sandbox.appendingPathComponent("MountedVolume", isDirectory: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dosDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: volumeDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("d:").path, withDestinationPath: "/Volumes/NonExistentTestVolume")
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("d::").path, withDestinationPath: "/dev/rdisk999s1")
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("e::").path, withDestinationPath: "/dev/rdisk998s1")
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("f:").path, withDestinationPath: volumeDir.path)
        try fm.createSymbolicLink(atPath: dosDir.appendingPathComponent("z:").path, withDestinationPath: "/")

        let listed = PrefixCloneAndDrives.listDrives(prefixPath: prefix.path)
        let dDrive = try XCTUnwrap(listed.first(where: { $0.letter == "D" }))
        XCTAssertFalse(dDrive.exists)
        XCTAssertEqual(dDrive.target, "/Volumes/NonExistentTestVolume")
        XCTAssertEqual(dDrive.resolved, "/Volumes/NonExistentTestVolume")
        XCTAssertFalse(dDrive.resolved.contains("/dosdevices/d:"))

        let fDrive = try XCTUnwrap(listed.first(where: { $0.letter == "F" }))
        XCTAssertTrue(fDrive.exists)
        XCTAssertEqual(fDrive.resolved, volumeDir.resolvingSymlinksInPath().path)

        // Removing D: must remove both d: and paired d::, and prune orphan dangling e::
        let (_, remaining) = try PrefixCloneAndDrives.manageDrives(prefixPath: prefix.path, removeLetter: "D")
        XCTAssertNil(remaining.first(where: { $0.letter == "D" }))
        XCTAssertNotNil(remaining.first(where: { $0.letter == "F" }))
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: dosDir.appendingPathComponent("d:").path))
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: dosDir.appendingPathComponent("d::").path))
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: dosDir.appendingPathComponent("e::").path))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: dosDir.appendingPathComponent("f:").path))
    }

    func testSelfExportWithHostUserSymlinksPassesSelfImportCleanly() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("vulmet-archive-hostlinks-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }

        let prefixesRoot = sandbox.appendingPathComponent("Prefixes", isDirectory: true)
        let srcPrefix = prefixesRoot.appendingPathComponent("WineBox", isDirectory: true)
        let userDir = srcPrefix.appendingPathComponent("drive_c/users/crossover", isDirectory: true)
        let appDataDir = userDir.appendingPathComponent("AppData/Roaming", isDirectory: true)
        let archiveURL = sandbox.appendingPathComponent("WineBox-backup.tar.gz")

        try fm.createDirectory(at: appDataDir, withIntermediateDirectories: true)
        try Data("REGEDIT4\n".utf8).write(to: srcPrefix.appendingPathComponent("system.reg"))
        try Data("save-payload".utf8).write(to: appDataDir.appendingPathComponent("config.ini"))
        // Host-pointing absolute symlinks created by Wine under drive_c/users/<user>/
        try fm.createSymbolicLink(atPath: userDir.appendingPathComponent("Documents").path, withDestinationPath: "/Users/someone/Documents")
        try fm.createSymbolicLink(atPath: userDir.appendingPathComponent("Desktop").path, withDestinationPath: "/Users/someone/Desktop")
        try fm.createSymbolicLink(atPath: userDir.appendingPathComponent("Downloads").path, withDestinationPath: "/Users/someone/Downloads")
        // Valid internal relative symlink inside the prefix must be preserved.
        try fm.createSymbolicLink(atPath: userDir.appendingPathComponent("Application Data").path, withDestinationPath: "AppData/Roaming")
        try PrefixArchiveManager.rebuildDosDevices(in: srcPrefix)

        let excluded = PrefixArchiveManager.hostPointingUserSymlinkRelativePaths(in: srcPrefix)
        XCTAssertEqual(excluded, [
            "drive_c/users/crossover/Desktop",
            "drive_c/users/crossover/Documents",
            "drive_c/users/crossover/Downloads",
        ])

        let exported = try PrefixArchiveManager.exportPrefix(
            prefixPath: srcPrefix.path,
            destinationArchiveURL: archiveURL
        )
        XCTAssertGreaterThan(exported.archiveBytes, 0)

        // Self-import must succeed without escapingSymlinkDetected.
        let imported = try PrefixArchiveManager.importPrefix(
            archiveURL: archiveURL,
            destinationName: "RestoredWineBox",
            destinationParent: prefixesRoot
        )
        let restoredRoot = URL(fileURLWithPath: imported.restoredPrefixPath, isDirectory: true)
        XCTAssertEqual(
            try String(contentsOf: restoredRoot.appendingPathComponent("drive_c/users/crossover/AppData/Roaming/config.ini"), encoding: .utf8),
            "save-payload"
        )
        XCTAssertEqual(
            try fm.destinationOfSymbolicLink(atPath: restoredRoot.appendingPathComponent("drive_c/users/crossover/Application Data").path),
            "AppData/Roaming"
        )
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: restoredRoot.appendingPathComponent("drive_c/users/crossover/Documents").path))
    }
}
