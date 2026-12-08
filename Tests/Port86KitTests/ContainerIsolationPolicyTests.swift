import XCTest
@testable import Port86Kit

final class ContainerIsolationPolicyTests: XCTestCase {
    private let steamPrefix = "/Users/tester/Library/Application Support/Port86/Prefixes/Steam"
    private let dailyPrefix = "/Users/tester/Library/Application Support/Port86/Prefixes/DailyApps"

    func testSteamManagedItemsCannotRebindContainer() {
        XCTAssertFalse(ContainerIsolationPolicy.canRebindContainer(
            exePath: "\(steamPrefix)/drive_c/Program Files (x86)/Steam/steam.exe",
            currentPrefix: steamPrefix,
            isSteamProduct: true
        ))
        XCTAssertFalse(ContainerIsolationPolicy.canRebindContainer(
            exePath: "/Users/tester/ExternalGames/App/game.exe",
            currentPrefix: steamPrefix,
            isSteamProduct: true
        ))
    }

    func testDriveCAndPort86AppsItemsCannotRebindContainer() {
        // Windows C:\Port86Apps path
        XCTAssertFalse(ContainerIsolationPolicy.canRebindContainer(
            exePath: #"C:\Port86Apps\Natsunosakari\SummerInHeat.exe"#,
            currentPrefix: steamPrefix,
            isSteamProduct: false
        ))
        // Lowercase Windows c:/Program Files path
        XCTAssertFalse(ContainerIsolationPolicy.canRebindContainer(
            exePath: "c:/Program Files/MyApp/app.exe",
            currentPrefix: dailyPrefix,
            isSteamProduct: false
        ))
        // POSIX path inside current container's drive_c
        XCTAssertFalse(ContainerIsolationPolicy.canRebindContainer(
            exePath: "\(steamPrefix)/drive_c/Port86Apps/ts魔王/tenmao2.exe",
            currentPrefix: steamPrefix,
            isSteamProduct: false
        ))
        // POSIX path inside another container's drive_c
        XCTAssertFalse(ContainerIsolationPolicy.canRebindContainer(
            exePath: "\(dailyPrefix)/drive_c/Program Files (x86)/Tool/tool.exe",
            currentPrefix: steamPrefix,
            isSteamProduct: false
        ))
        // Windows Z:\ path pointing back inside drive_c
        XCTAssertFalse(ContainerIsolationPolicy.canRebindContainer(
            exePath: #"Z:\Users\tester\Library\Application Support\Port86\Prefixes\Steam\drive_c\Program Files\Foo\foo.exe"#,
            currentPrefix: steamPrefix,
            isSteamProduct: false
        ))
    }

    func testExternalPortableAppsCanRebindContainer() {
        XCTAssertTrue(ContainerIsolationPolicy.canRebindContainer(
            exePath: "/Users/tester/Games/PortableRPG/Game.exe",
            currentPrefix: steamPrefix,
            isSteamProduct: false
        ))
        XCTAssertTrue(ContainerIsolationPolicy.canRebindContainer(
            exePath: "/Volumes/ExternalSSD/VisualNovels/Demo/start.exe",
            currentPrefix: dailyPrefix,
            isSteamProduct: false
        ))
        XCTAssertTrue(ContainerIsolationPolicy.canRebindContainer(
            exePath: #"Z:\Users\tester\Games\PortableRPG\Game.exe"#,
            currentPrefix: steamPrefix,
            isSteamProduct: false
        ))
    }
}
