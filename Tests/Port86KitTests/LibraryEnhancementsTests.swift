import Foundation
import XCTest
@testable import Port86Kit

private struct MockLibraryItem: LibrarySortableItem, Codable, Equatable {
    let title: String
    let isFavorite: Bool
    let totalPlayTimeSeconds: Double
    let customCoverPath: String
    let steamAppID: String
    let lastLaunchedAt: Date?
    let createdAt: Date

    var sortableTitle: String { title }
    var sortableIsFavorite: Bool { isFavorite }
    var sortableLastLaunchedAt: Date? { lastLaunchedAt }
    var sortableTotalPlayTimeSeconds: Double { totalPlayTimeSeconds }
    var sortableCreatedAt: Date { createdAt }

    enum CodingKeys: String, CodingKey {
        case title, isFavorite, totalPlayTimeSeconds, customCoverPath, steamAppID, lastLaunchedAt, createdAt
    }

    init(
        title: String,
        isFavorite: Bool = false,
        totalPlayTimeSeconds: Double = 0,
        customCoverPath: String = "",
        steamAppID: String = "",
        lastLaunchedAt: Date? = nil,
        createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) {
        self.title = title
        self.isFavorite = isFavorite
        self.totalPlayTimeSeconds = totalPlayTimeSeconds
        self.customCoverPath = customCoverPath
        self.steamAppID = steamAppID
        self.lastLaunchedAt = lastLaunchedAt
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        totalPlayTimeSeconds = max(0, try c.decodeIfPresent(Double.self, forKey: .totalPlayTimeSeconds) ?? 0)
        customCoverPath = try c.decodeIfPresent(String.self, forKey: .customCoverPath) ?? ""
        steamAppID = try c.decodeIfPresent(String.self, forKey: .steamAppID) ?? ""
        lastLaunchedAt = try c.decodeIfPresent(Date.self, forKey: .lastLaunchedAt)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
    }
}

final class LibraryEnhancementsTests: XCTestCase {
    func testBackwardCompatibleDecodingUsesSafeDefaults() throws {
        let legacyJSON = #"{"title":"Legacy Game"}"#
        let decoded = try JSONDecoder().decode(MockLibraryItem.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.title, "Legacy Game")
        XCTAssertFalse(decoded.isFavorite)
        XCTAssertEqual(decoded.totalPlayTimeSeconds, 0)
        XCTAssertEqual(decoded.customCoverPath, "")
        XCTAssertEqual(decoded.steamAppID, "")
    }

    func testSortingOrdersCoverFavoritesRecentTitleAndPlayTime() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_500)
        let items = [
            MockLibraryItem(title: "Zelda Tool", isFavorite: false, totalPlayTimeSeconds: 7200, lastLaunchedAt: t2),
            MockLibraryItem(title: "Alpha App", isFavorite: false, totalPlayTimeSeconds: 120, lastLaunchedAt: nil),
            MockLibraryItem(title: "Mid Fav", isFavorite: true, totalPlayTimeSeconds: 900, lastLaunchedAt: t1),
            MockLibraryItem(title: "Beta Fav", isFavorite: true, totalPlayTimeSeconds: 1800, lastLaunchedAt: nil),
        ]

        XCTAssertEqual(
            LibrarySorter.sort(items, by: .favoritesFirst).map(\.title),
            ["Mid Fav", "Beta Fav", "Zelda Tool", "Alpha App"]
        )
        XCTAssertEqual(
            LibrarySorter.sort(items, by: .recentlyPlayed).map(\.title),
            ["Zelda Tool", "Mid Fav", "Beta Fav", "Alpha App"]
        )
        XCTAssertEqual(
            LibrarySorter.sort(items, by: .titleAscending).map(\.title),
            ["Alpha App", "Beta Fav", "Mid Fav", "Zelda Tool"]
        )
        XCTAssertEqual(
            LibrarySorter.sort(items, by: .playTimeDescending).map(\.title),
            ["Zelda Tool", "Beta Fav", "Mid Fav", "Alpha App"]
        )
    }

    func testPlayTimeAccumulationAndFormatting() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(PlayTimeFormatter.accumulate(existingSeconds: 100, startedAt: start, endedAt: start.addingTimeInterval(0.4)), 100)
        XCTAssertEqual(PlayTimeFormatter.accumulate(existingSeconds: 100, startedAt: start, endedAt: start.addingTimeInterval(-50)), 100)
        XCTAssertEqual(PlayTimeFormatter.accumulate(existingSeconds: 100, startedAt: start, endedAt: start.addingTimeInterval(45)), 145)

        XCTAssertEqual(PlayTimeFormatter.format(seconds: 0, isChinese: true), "未游玩")
        XCTAssertEqual(PlayTimeFormatter.format(seconds: 35, isChinese: true), "< 1 分钟")
        XCTAssertEqual(PlayTimeFormatter.format(seconds: 1500, isChinese: true), "25 分钟")
        XCTAssertEqual(PlayTimeFormatter.format(seconds: 5400, isChinese: true), "1 小时 30 分钟")
        XCTAssertEqual(PlayTimeFormatter.format(seconds: 45_000, isChinese: false), "12.5h")
    }

    func testSaveDirectoryLocatorResolvesFourStandardFoldersAndFallback() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("port86-save-locator-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let usersDir = root.appendingPathComponent("drive_c/users", isDirectory: true)
        let publicDir = usersDir.appendingPathComponent("Public", isDirectory: true)
        let playerDir = usersDir.appendingPathComponent("player1", isDirectory: true)
        let docsDir = playerDir.appendingPathComponent("Documents", isDirectory: true)
        let roamingDir = playerDir.appendingPathComponent("AppData/Roaming", isDirectory: true)
        try fm.createDirectory(at: publicDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: roamingDir, withIntermediateDirectories: true)

        let dirs = ContainerSaveDirectoryLocator.listSaveDirectories(
            forContainerRoot: root.path,
            preferredUserName: "nonexistent-user"
        )
        XCTAssertEqual(dirs.count, 4)
        XCTAssertEqual(dirs.first(where: { $0.kind == .documents })?.exists, true)
        XCTAssertEqual(dirs.first(where: { $0.kind == .appDataRoaming })?.exists, true)
        XCTAssertEqual(dirs.first(where: { $0.kind == .appDataLocal })?.exists, false)
        XCTAssertEqual(dirs.first(where: { $0.kind == .appDataLocalLow })?.exists, false)

        let localLow = try XCTUnwrap(dirs.first(where: { $0.kind == .appDataLocalLow }))
        let best = ContainerSaveDirectoryLocator.bestOpenablePath(for: localLow, containerRoot: root.path)
        XCTAssertEqual(
            URL(fileURLWithPath: best).resolvingSymlinksInPath().path,
            playerDir.appendingPathComponent("AppData", isDirectory: true).resolvingSymlinksInPath().path
        )
    }

    func testSteamArtworkResolverExtractsAppIDAndValidatesImages() {
        XCTAssertEqual(SteamArtworkResolver.extractSteamAppID(explicitSteamAppID: "367520"), "367520")
        XCTAssertEqual(SteamArtworkResolver.extractSteamAppID(productID: "steam:1091500"), "1091500")
        XCTAssertEqual(SteamArtworkResolver.extractSteamAppID(customEnv: ["PORT86_STEAM_APPID": "1245620"]), "1245620")
        XCTAssertEqual(SteamArtworkResolver.extractSteamAppID(arguments: "-silent -applaunch 413150"), "413150")
        XCTAssertNil(SteamArtworkResolver.extractSteamAppID(productID: "steam:client"))

        XCTAssertEqual(SteamArtworkResolver.candidateCoverURLs(for: "367520").count, 3)
        XCTAssertTrue(SteamArtworkResolver.isPlausibleImageData(Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0, count: 20))))
        XCTAssertTrue(SteamArtworkResolver.isPlausibleImageData(Data([0x89, 0x50, 0x4E, 0x47] + [UInt8](repeating: 0, count: 20))))
        XCTAssertFalse(SteamArtworkResolver.isPlausibleImageData(Data("<html>404 Not Found</html>".utf8)))
    }
}
