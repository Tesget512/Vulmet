import Foundation
import XCTest
@testable import VulmetKit

final class SteamLibraryScannerTests: XCTestCase {
    func testParsesModernAndLegacyLibraryFoldersVDF() {
        let modernVDF = """
        "libraryfolders"
        {
        \t"0"
        \t{
        \t\t"path"\t\t"C:\\\\Program Files (x86)\\\\Steam"
        \t\t"label"\t\t""
        \t\t"apps"
        \t\t{
        \t\t\t"228980"\t\t"325612594"
        \t\t\t"3132990"\t\t"8365222843"
        \t\t}
        \t}
        \t"1"
        \t{
        \t\t"path"\t\t"D:\\\\SteamLibrary"
        \t\t"label"\t\t"External"
        \t\t"apps"
        \t\t{
        \t\t\t"4379380"\t\t"24812992145"
        \t\t}
        \t}
        }
        """
        let modernPaths = SteamLibraryScanner.parseLibraryFolderPaths(vdfText: modernVDF)
        XCTAssertEqual(modernPaths, [
            "C:\\Program Files (x86)\\Steam",
            "D:\\SteamLibrary",
        ])

        let legacyVDF = """
        "LibraryFolders"
        {
        \t"TimeNextStatsReport"\t\t"1700000000"
        \t"ContentStatsID"\t\t"-12345"
        \t"1"\t\t"D:\\\\Games\\\\SteamLib"
        \t"2"\t\t"Z:\\\\Volumes\\\\SSD\\\\SteamLibrary"
        }
        """
        let legacyPaths = SteamLibraryScanner.parseLibraryFolderPaths(vdfText: legacyVDF)
        XCTAssertEqual(legacyPaths, [
            "D:\\Games\\SteamLib",
            "Z:\\Volumes\\SSD\\SteamLibrary",
        ])
    }

    func testScansMultiLibraryPrefixExcludesToolsAndDeduplicates() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-steam-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("DefaultApps", isDirectory: true)
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let dosDevices = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        let steamRoot = driveC.appendingPathComponent("Program Files (x86)/Steam", isDirectory: true)
        let primarySteamApps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        let externalDrive = tmp.appendingPathComponent("ExternalDrive", isDirectory: true)
        let externalLib = externalDrive.appendingPathComponent("SteamLibrary", isDirectory: true)
        let externalSteamApps = externalLib.appendingPathComponent("steamapps", isDirectory: true)
        let manualExtraLib = tmp.appendingPathComponent("ManualExtraLib", isDirectory: true)
        let manualExtraSteamApps = manualExtraLib.appendingPathComponent("steamapps", isDirectory: true)

        try fm.createDirectory(at: primarySteamApps.appendingPathComponent("common/WukongBench"), withIntermediateDirectories: true)
        try fm.createDirectory(at: externalSteamApps.appendingPathComponent("common/MonsterHunterWildsDemo"), withIntermediateDirectories: true)
        try fm.createDirectory(at: manualExtraSteamApps.appendingPathComponent("common/ExtraGame"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dosDevices, withIntermediateDirectories: true)

        // Create Steam.exe and dosdevices symlinks (c: -> ../drive_c, d: -> ExternalDrive)
        try Data("MZ".utf8).write(to: steamRoot.appendingPathComponent("Steam.exe"))
        try fm.createSymbolicLink(atPath: dosDevices.appendingPathComponent("c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosDevices.appendingPathComponent("d:").path, withDestinationPath: externalDrive.path)

        let vdf = """
        "libraryfolders"
        {
        \t"0"
        \t{
        \t\t"path"\t\t"C:\\\\Program Files (x86)\\\\Steam"
        \t}
        \t"1"
        \t{
        \t\t"path"\t\t"D:\\\\SteamLibrary"
        \t}
        }
        """
        try vdf.write(to: primarySteamApps.appendingPathComponent("libraryfolders.vdf"), atomically: true, encoding: .utf8)

        // Primary library: 1 real game + 1 non-game tool (228980) + 1 uninstalled duplicate of 4379380
        try """
        "AppState"
        {
        \t"appid"\t\t"3132990"
        \t"name"\t\t"Black Myth: Wukong Benchmark Tool"
        \t"StateFlags"\t\t"4"
        \t"installdir"\t\t"WukongBench"
        \t"SizeOnDisk"\t\t"8365222843"
        }
        """.write(to: primarySteamApps.appendingPathComponent("appmanifest_3132990.acf"), atomically: true, encoding: .utf8)

        try """
        "AppState"
        {
        \t"appid"\t\t"228980"
        \t"name"\t\t"Steamworks Common Redistributables"
        \t"StateFlags"\t\t"4"
        \t"installdir"\t\t"Steamworks Shared"
        }
        """.write(to: primarySteamApps.appendingPathComponent("appmanifest_228980.acf"), atomically: true, encoding: .utf8)

        try """
        "AppState"
        {
        \t"appid"\t\t"4379380"
        \t"name"\t\t"Monster Hunter Wilds Prologue Demo"
        \t"StateFlags"\t\t"1026"
        \t"installdir"\t\t"MonsterHunterWildsDemo"
        }
        """.write(to: primarySteamApps.appendingPathComponent("appmanifest_4379380.acf"), atomically: true, encoding: .utf8)

        // External D:\SteamLibrary: installed copy of 4379380 + Proton tool (1493710)
        try """
        "AppState"
        {
        \t"appid"\t\t"4379380"
        \t"name"\t\t"Monster Hunter Wilds Prologue Demo"
        \t"StateFlags"\t\t"4"
        \t"installdir"\t\t"MonsterHunterWildsDemo"
        \t"SizeOnDisk"\t\t"24812992145"
        }
        """.write(to: externalSteamApps.appendingPathComponent("appmanifest_4379380.acf"), atomically: true, encoding: .utf8)

        try """
        "AppState"
        {
        \t"appid"\t\t"1493710"
        \t"name"\t\t"Proton Experimental"
        \t"StateFlags"\t\t"4"
        \t"installdir"\t\t"Proton - Experimental"
        }
        """.write(to: externalSteamApps.appendingPathComponent("appmanifest_1493710.acf"), atomically: true, encoding: .utf8)

        // Extra caller-supplied library
        try """
        "AppState"
        {
        \t"appid"\t\t"1249200"
        \t"name"\t\t"Ghostrunner Demo"
        \t"StateFlags"\t\t"4"
        \t"installdir"\t\t"ExtraGame"
        }
        """.write(to: manualExtraSteamApps.appendingPathComponent("appmanifest_1249200.acf"), atomically: true, encoding: .utf8)

        // Resolve Steam root from Windows exe path
        let resolvedRoot = SteamLibraryScanner.resolveSteamRoot(
            prefixPath: prefix.path,
            itemExePath: "C:\\Program Files (x86)\\Steam\\Steam.exe",
            itemWorkingDir: "C:\\Program Files (x86)\\Steam"
        )
        XCTAssertEqual(
            resolvedRoot?.resolvingSymlinksInPath().path,
            steamRoot.resolvingSymlinksInPath().path
        )

        let scan = SteamLibraryScanner.scanGames(
            inPrefix: prefix.path,
            steamRoot: steamRoot,
            extraLibraryURLs: [manualExtraLib]
        )

        XCTAssertTrue(scan.ok)
        XCTAssertEqual(scan.libraries.count, 3)
        XCTAssertEqual(Set(scan.apps.map(\.appid)), Set(["3132990", "4379380", "1249200"]))
        XCTAssertEqual(Set(scan.skipped.map(\.appid)), Set(["228980", "1493710"]))

        // Deduplicated 4379380 must prefer the installed external-drive entry with sizeOnDisk populated.
        let mhw = try XCTUnwrap(scan.apps.first(where: { $0.appid == "4379380" }))
        XCTAssertTrue(mhw.installed)
        XCTAssertEqual(mhw.sizeOnDisk, 24_812_992_145)
        XCTAssertEqual(
            URL(fileURLWithPath: mhw.libraryPath).resolvingSymlinksInPath().path,
            externalLib.resolvingSymlinksInPath().path
        )

        // Artwork resolver should also find install directory in the external library via libraryfolders.vdf.
        let installDir = SteamArtworkResolver.resolveGameInstallDirectory(
            appID: "4379380",
            steamRoot: steamRoot,
            prefixPath: prefix.path
        )
        XCTAssertEqual(
            installDir?.resolvingSymlinksInPath().path,
            externalSteamApps.appendingPathComponent("common/MonsterHunterWildsDemo").resolvingSymlinksInPath().path
        )
    }

    func testResolvesCustomSelfInstalledSteamPath() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-custom-steam-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let prefix = tmp.appendingPathComponent("CustomBox", isDirectory: true)
        let customSteam = prefix.appendingPathComponent("drive_c/Games/MySteam", isDirectory: true)
        try fm.createDirectory(at: customSteam.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: customSteam.appendingPathComponent("Steam.exe"))

        let resolved = SteamLibraryScanner.resolveSteamRoot(
            prefixPath: prefix.path,
            itemExePath: "C:\\Games\\MySteam\\Steam.exe",
            itemWorkingDir: "C:\\Games\\MySteam"
        )
        XCTAssertEqual(
            resolved?.resolvingSymlinksInPath().path,
            customSteam.resolvingSymlinksInPath().path
        )
    }
}
