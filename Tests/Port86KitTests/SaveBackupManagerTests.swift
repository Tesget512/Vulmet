import Foundation
import XCTest
@testable import Port86Kit

final class SaveBackupManagerTests: XCTestCase {
    func testBackupAndSafeRestoreCreatesPreRestoreSafetySnapshot() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("port86-savebackup-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let docsDir = tmp.appendingPathComponent("prefix/drive_c/users/crossover/Documents", isDirectory: true)
        let roamingDir = tmp.appendingPathComponent("prefix/drive_c/users/crossover/AppData/Roaming", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: roamingDir, withIntermediateDirectories: true)

        let saveFile = docsDir.appendingPathComponent("slot1.sav")
        let cfgFile = roamingDir.appendingPathComponent("settings.ini")
        try Data("CHAPTER_1_ORIGINAL".utf8).write(to: saveFile)
        try Data("vol=80".utf8).write(to: cfgFile)

        let saveDirs = [
            ContainerSaveDirectory(kind: .documents, path: docsDir.path, exists: true),
            ContainerSaveDirectory(kind: .appDataRoaming, path: roamingDir.path, exists: true),
        ]
        let backupsRoot = tmp.appendingPathComponent("SaveBackups", isDirectory: true)
        let itemID = "test-game-001"

        let backup1 = try SaveBackupManager.createBackup(
            itemID: itemID,
            directories: saveDirs,
            backupsRoot: backupsRoot,
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertTrue(fm.fileExists(atPath: backup1.archivePath))
        XCTAssertGreaterThan(backup1.sizeBytes, 0)
        XCTAssertFalse(backup1.isPreRestoreSafetySnapshot)
        XCTAssertEqual(Set(backup1.sourceKinds), Set(["documents", "appDataRoaming"]))

        // Mutate live save files before restoring
        try Data("CHAPTER_2_CORRUPTED".utf8).write(to: saveFile)
        try Data("vol=10".utf8).write(to: cfgFile)

        let restoreRes = try SaveBackupManager.restoreBackup(
            backup1,
            itemID: itemID,
            targetDirectories: saveDirs,
            backupsRoot: backupsRoot,
            now: Date(timeIntervalSince1970: 1_700_000_120)
        )
        XCTAssertEqual(Set(restoreRes.restoredKinds), Set(["documents", "appDataRoaming"]))
        let safety = try XCTUnwrap(restoreRes.safetySnapshot)
        XCTAssertTrue(safety.isPreRestoreSafetySnapshot)
        XCTAssertTrue(safety.id.hasPrefix("pre-restore-"))
        XCTAssertTrue(fm.fileExists(atPath: safety.archivePath))

        // Live files must match original backup
        XCTAssertEqual(try String(contentsOf: saveFile, encoding: .utf8), "CHAPTER_1_ORIGINAL")
        XCTAssertEqual(try String(contentsOf: cfgFile, encoding: .utf8), "vol=80")

        // Listing should return newest first (safety snapshot then backup1)
        let listed = SaveBackupManager.listBackups(itemID: itemID, backupsRoot: backupsRoot)
        XCTAssertEqual(listed.count, 2)
        XCTAssertEqual(listed[0].id, safety.id)
        XCTAssertEqual(listed[1].id, backup1.id)

        // Delete backup removes archive cleanly
        try SaveBackupManager.deleteBackup(backup1)
        XCTAssertFalse(fm.fileExists(atPath: backup1.archivePath))
        XCTAssertEqual(SaveBackupManager.listBackups(itemID: itemID, backupsRoot: backupsRoot).count, 1)
    }

    func testSkipsHostEscapingSymlinkAndVolatileLocalCaches() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
            .appendingPathComponent("port86-savesymlink-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let hostDocs = tmp.appendingPathComponent("HostDocuments", isDirectory: true)
        try fm.createDirectory(at: hostDocs, withIntermediateDirectories: true)
        let hostPrivateFile = hostDocs.appendingPathComponent("do-not-touch.txt")
        try Data("HOST_DATA".utf8).write(to: hostPrivateFile)

        let userProfile = tmp.appendingPathComponent("prefix/drive_c/users/tesget", isDirectory: true)
        let docsLink = userProfile.appendingPathComponent("Documents")
        let localDir = userProfile.appendingPathComponent("AppData/Local", isDirectory: true)
        let tempCache = localDir.appendingPathComponent("Temp", isDirectory: true)
        let steamCache = localDir.appendingPathComponent("Steam", isDirectory: true)
        let gameSaveDir = localDir.appendingPathComponent("MyGame", isDirectory: true)
        try fm.createDirectory(at: tempCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: steamCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: gameSaveDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: docsLink, withDestinationURL: hostDocs)

        try Data("TEMP_JUNK".utf8).write(to: tempCache.appendingPathComponent("junk.tmp"))
        try Data("STEAM_CACHE".utf8).write(to: steamCache.appendingPathComponent("cache.bin"))
        let saveFile = gameSaveDir.appendingPathComponent("progress.sav")
        try Data("LEVEL_5".utf8).write(to: saveFile)

        XCTAssertTrue(SaveBackupManager.isExternalSymlinkDirectory(docsLink.path))
        XCTAssertFalse(SaveBackupManager.isExternalSymlinkDirectory(localDir.path))

        let dirs = [
            ContainerSaveDirectory(kind: .documents, path: docsLink.path, exists: true),
            ContainerSaveDirectory(kind: .appDataLocal, path: localDir.path, exists: true),
        ]
        let backupsRoot = tmp.appendingPathComponent("Backups", isDirectory: true)
        let rec = try SaveBackupManager.createBackup(itemID: "game-sym", directories: dirs, backupsRoot: backupsRoot)
        XCTAssertEqual(rec.sourceKinds, ["appDataLocal"])
        XCTAssertFalse(rec.sourceKinds.contains("documents"))

        // Modify live save and restore: Temp/Steam caches and host symlink must stay untouched
        try Data("LEVEL_9".utf8).write(to: saveFile)
        let res = try SaveBackupManager.restoreBackup(rec, itemID: "game-sym", targetDirectories: dirs, backupsRoot: backupsRoot)
        XCTAssertEqual(res.restoredKinds, ["appDataLocal"])
        XCTAssertEqual(try String(contentsOf: saveFile, encoding: .utf8), "LEVEL_5")
        XCTAssertTrue(fm.fileExists(atPath: tempCache.appendingPathComponent("junk.tmp").path))
        XCTAssertTrue(fm.fileExists(atPath: steamCache.appendingPathComponent("cache.bin").path))
        XCTAssertEqual(try String(contentsOf: hostPrivateFile, encoding: .utf8), "HOST_DATA")
    }
}
