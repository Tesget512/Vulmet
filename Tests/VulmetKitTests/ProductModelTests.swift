import XCTest
@testable import VulmetKit

final class ProductModelTests: XCTestCase {
    func testStableProductIdentifiersDoNotDependOnRandomUUID() {
        XCTAssertEqual(ProductID.steamClient, "steam:client")
        XCTAssertEqual(ProductID.steamGame("570"), "steam:570")
        XCTAssertEqual(
            ProductID.manual(path: "/tmp/Game/Game.exe"),
            "manual:/tmp/Game/Game.exe"
        )
    }

    func testContainerIdentifiersSeparateWineAndBottles() {
        XCTAssertEqual(
            ContainerID.wine("/tmp/Prefix").rawValue,
            "wine:/tmp/Prefix"
        )
        XCTAssertEqual(
            ContainerID.crossover("Steam").rawValue,
            "crossover:Steam"
        )
    }

    func testContainerRecordRetainsKindAndReadiness() {
        let record = ContainerRecord(
            id: ContainerID.wine("/tmp/Prefix"),
            name: "DefaultApps",
            path: "/tmp/Prefix",
            kind: .wine,
            ready: true,
            backend: .d3dmetal
        )
        XCTAssertEqual(record.kind, .wine)
        XCTAssertTrue(record.ready)
        XCTAssertEqual(record.backend, .d3dmetal)
    }

    func testStrictlyDistinguishesSteamClientFromSyncedSteamGames() {
        XCTAssertTrue(
            ProductID.isManagedSteamClient(
                provider: .steam,
                productKind: .launcher,
                productID: ProductID.steamClient
            )
        )
        XCTAssertFalse(
            ProductID.isSyncedSteamGame(
                provider: .steam,
                productKind: .launcher,
                productID: ProductID.steamClient,
                steamAppID: ""
            )
        )

        XCTAssertFalse(
            ProductID.isManagedSteamClient(
                provider: .steam,
                productKind: .game,
                productID: ProductID.steamGame("231350")
            )
        )
        XCTAssertTrue(
            ProductID.isSyncedSteamGame(
                provider: .steam,
                productKind: .game,
                productID: ProductID.steamGame("231350"),
                steamAppID: "231350"
            )
        )

        XCTAssertFalse(
            ProductID.isManagedSteamClient(
                provider: .manual,
                productKind: .game,
                productID: ProductID.manual(path: "/tmp/Game.exe")
            )
        )
        XCTAssertFalse(
            ProductID.isSyncedSteamGame(
                provider: .manual,
                productKind: .game,
                productID: ProductID.manual(path: "/tmp/Game.exe"),
                steamAppID: "231350"
            )
        )
    }
}
