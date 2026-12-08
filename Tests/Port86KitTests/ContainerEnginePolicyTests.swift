import XCTest
@testable import Port86Kit

final class ContainerEnginePolicyTests: XCTestCase {
    private let engineA = "/Users/tester/Library/Application Support/Port86/Engines/winecx-26.3-r35/engine"
    private let engineB = "/Users/tester/Library/Application Support/Port86/Engines/winecx-rebased-runtime-v4.9.0/Libraries/Wine"
    private let engineC = "/Users/tester/Library/Application Support/Port86/Engines/gcenx-11.23/usr"

    func testThreeTierResolutionPrioritizesItemOverrideThenContainerPinnedThenGlobalDefault() {
        let itemOverride = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: engineC,
            containerWineRoot: engineB,
            containerFollowsGlobal: false,
            globalDefaultWineRoot: engineA
        )
        XCTAssertEqual(itemOverride, EngineResolution(wineRoot: engineC, source: .itemOverride))

        let containerPinned = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: "",
            containerWineRoot: engineB,
            containerFollowsGlobal: false,
            globalDefaultWineRoot: engineA
        )
        XCTAssertEqual(containerPinned, EngineResolution(wineRoot: engineB, source: .containerPinned))

        let followGlobal = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: "",
            containerWineRoot: engineB,
            containerFollowsGlobal: true,
            globalDefaultWineRoot: engineA
        )
        XCTAssertEqual(followGlobal, EngineResolution(wineRoot: engineA, source: .globalDefault))

        let autoItemInheritsContainer = ContainerEnginePolicy.resolveEffectiveWineRoot(
            itemWineRoot: "auto",
            containerWineRoot: engineB,
            containerFollowsGlobal: false,
            globalDefaultWineRoot: engineA
        )
        XCTAssertEqual(autoItemInheritsContainer, EngineResolution(wineRoot: engineB, source: .containerPinned))
    }

    func testSlotConfigParsesLegacyAndModernPrefixMetadata() {
        // Legacy metadata with only wine_root -> treated as pinned, last_booted defaults to wine_root.
        let legacy = ContainerEngineSlotConfig.parse(metadata: [
            "wine_root": engineA + "/",
        ])
        XCTAssertFalse(legacy.followGlobalEngine)
        XCTAssertEqual(legacy.pinnedWineRoot, engineA)
        XCTAssertEqual(legacy.lastBootedWineRoot, engineA)

        // Modern metadata following global default with recorded last_booted_wine_root.
        let modern = ContainerEngineSlotConfig.parse(metadata: [
            "follow_global_engine": true,
            "wine_root": "",
            "last_booted_wine_root": engineA,
        ])
        XCTAssertTrue(modern.followGlobalEngine)
        XCTAssertNil(modern.pinnedWineRoot)
        XCTAssertEqual(modern.lastBootedWineRoot, engineA)

        // Empty metadata -> follows global default, nil last_booted.
        let empty = ContainerEngineSlotConfig.parse(metadata: [:])
        XCTAssertTrue(empty.followGlobalEngine)
        XCTAssertNil(empty.pinnedWineRoot)
        XCTAssertNil(empty.lastBootedWineRoot)
    }

    func testNeedsWinebootUpdateDetectsEngineChangeAndNormalizesTrailingSlashes() {
        XCTAssertFalse(ContainerEnginePolicy.needsWinebootUpdate(
            lastBootedWineRoot: nil,
            effectiveWineRoot: engineA
        ))
        XCTAssertFalse(ContainerEnginePolicy.needsWinebootUpdate(
            lastBootedWineRoot: "",
            effectiveWineRoot: engineA
        ))
        XCTAssertFalse(ContainerEnginePolicy.needsWinebootUpdate(
            lastBootedWineRoot: engineA + "/",
            effectiveWineRoot: engineA
        ))
        XCTAssertTrue(ContainerEnginePolicy.needsWinebootUpdate(
            lastBootedWineRoot: engineA,
            effectiveWineRoot: engineB
        ))
        XCTAssertFalse(ContainerEnginePolicy.needsWinebootUpdate(
            lastBootedWineRoot: engineA,
            effectiveWineRoot: ""
        ))
    }

    func testEngineMigrationPlannerNormalizesManagedContainersAndItemsWhileSkippingCrossOver() {
        let steamPrefix = "/Users/tester/Library/Application Support/Port86/Prefixes/Steam"
        let dailyPrefix = "/Users/tester/Library/Application Support/Port86/Prefixes/DailyApps"
        let cxBottle = "/Users/tester/Library/Application Support/CrossOver/Bottles/Win11"

        let containers: [EngineMigrationPlanner.ContainerRecord] = [
            .init(path: steamPrefix, name: "Steam", followGlobalEngine: false, wineRoot: engineA, lastBootedWineRoot: engineA, isCrossOver: false),
            .init(path: dailyPrefix, name: "DailyApps", followGlobalEngine: true, wineRoot: nil, lastBootedWineRoot: engineA, isCrossOver: false),
            .init(path: cxBottle, name: "Win11", followGlobalEngine: false, wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/CrossOver-Hosted Application", isCrossOver: true),
        ]

        let itemHardcoded = EngineMigrationPlanner.ItemRecord(
            id: UUID(),
            title: "Natsunosakari",
            wineRoot: engineA,
            winePrefix: steamPrefix,
            isCrossOver: false
        )
        let itemAlreadyInheriting = EngineMigrationPlanner.ItemRecord(
            id: UUID(),
            title: "AlreadyFollowing",
            wineRoot: "",
            winePrefix: steamPrefix,
            isCrossOver: false
        )
        let itemCrossOver = EngineMigrationPlanner.ItemRecord(
            id: UUID(),
            title: "CrossOverApp",
            wineRoot: engineA,
            winePrefix: cxBottle,
            isCrossOver: true
        )

        let plan = EngineMigrationPlanner.plan(
            containers: containers,
            items: [itemHardcoded, itemAlreadyInheriting, itemCrossOver]
        )

        XCTAssertTrue(plan.hasPendingChanges)
        XCTAssertEqual(plan.containersToFollowGlobal.map(\.name), ["Steam"])
        XCTAssertEqual(plan.itemsToInheritContainer.map(\.title), ["Natsunosakari"])
        XCTAssertEqual(plan.totalAffectedCount, 2)

        let singleContainerItems = EngineMigrationPlanner.hardcodedItems(
            inContainerPath: steamPrefix + "/",
            items: [itemHardcoded, itemAlreadyInheriting, itemCrossOver]
        )
        XCTAssertEqual(singleContainerItems.map(\.id), [itemHardcoded.id])
    }
}
