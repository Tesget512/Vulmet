import XCTest
@testable import VulmetKit

final class PageSwitchPerformanceTests: XCTestCase {
    func testRouteMountStateLazilyMountsTopLevelRoutesAndKeepsVisitedAlive() {
        var state = RouteMountState<AppRoute>(initialRoute: .library)
        XCTAssertEqual(state.activeRoute, .library)
        XCTAssertTrue(state.isMounted(.library))
        XCTAssertTrue(state.isActive(.library))
        XCTAssertFalse(state.isMounted(.containers))
        XCTAssertFalse(state.isMounted(.settings))
        XCTAssertEqual(state.mountedCount, 1)

        // First visit to containers is a cold mount.
        XCTAssertTrue(state.select(.containers))
        XCTAssertEqual(state.activeRoute, .containers)
        XCTAssertTrue(state.isMounted(.library))
        XCTAssertTrue(state.isMounted(.containers))
        XCTAssertFalse(state.isMounted(.settings))
        XCTAssertEqual(state.mountedCount, 2)

        // Returning to library is a warm switch (already mounted).
        XCTAssertFalse(state.select(.library))
        XCTAssertTrue(state.isActive(.library))
        XCTAssertFalse(state.isActive(.containers))
        XCTAssertTrue(state.isMounted(.containers))
        XCTAssertEqual(state.mountedCount, 2)

        // First visit to settings mounts it; subsequent visits across all 3 stay warm.
        XCTAssertTrue(state.select(.settings))
        XCTAssertEqual(state.mountedCount, 3)
        XCTAssertFalse(state.select(.containers))
        XCTAssertFalse(state.select(.library))
        XCTAssertFalse(state.select(.settings))

        // Evicting inactive routes retains only the active route.
        state.evictInactiveRoutes()
        XCTAssertEqual(state.mountedCount, 1)
        XCTAssertTrue(state.isMounted(.settings))
        XCTAssertFalse(state.isMounted(.library))
        XCTAssertFalse(state.isMounted(.containers))
    }

    func testRouteMountStateWorksForSettingsSections() {
        var sections = RouteMountState<SettingsSection>(initialRoute: .general)
        XCTAssertEqual(sections.mountedCount, 1)
        XCTAssertTrue(sections.isActive(.general))

        XCTAssertTrue(sections.select(.engines))
        XCTAssertTrue(sections.select(.layers))
        XCTAssertFalse(sections.select(.general))
        XCTAssertFalse(sections.select(.engines))
        XCTAssertEqual(sections.mountedCount, 3)
        XCTAssertFalse(sections.isMounted(.cache))
        XCTAssertFalse(sections.isMounted(.diagnostics))
    }

    func testContainerFlowLayoutPlannerWrapsRowsAndComputesBounds() {
        let sizes = [
            FlowItemSize(width: 80, height: 24),
            FlowItemSize(width: 90, height: 24),
            FlowItemSize(width: 70, height: 28),
            FlowItemSize(width: 60, height: 24),
        ]
        let result = ContainerFlowLayoutPlanner.layout(
            itemSizes: sizes,
            maxWidth: 200,
            horizontalSpacing: 8,
            verticalSpacing: 6
        )
        // Row 1: 80 + 8 + 90 = 178 <= 200 (height 24)
        // Row 2: 70 + 8 + 60 = 138 <= 200 (y = 30, height 28)
        XCTAssertEqual(result.totalWidth, 200)
        XCTAssertEqual(result.totalHeight, 58)
        XCTAssertEqual(result.placements, [
            FlowItemPlacement(x: 0, y: 0, width: 80, height: 24),
            FlowItemPlacement(x: 88, y: 0, width: 90, height: 24),
            FlowItemPlacement(x: 0, y: 30, width: 70, height: 28),
            FlowItemPlacement(x: 78, y: 30, width: 60, height: 24),
        ])
    }

    func testContainerFlowLayoutPlannerHandlesEmptyAndUnboundedWidths() {
        let empty = ContainerFlowLayoutPlanner.layout(
            itemSizes: [],
            maxWidth: 320,
            horizontalSpacing: 8,
            verticalSpacing: 8
        )
        XCTAssertEqual(empty.totalWidth, 320)
        XCTAssertEqual(empty.totalHeight, 0)
        XCTAssertTrue(empty.placements.isEmpty)

        let unbounded = ContainerFlowLayoutPlanner.layout(
            itemSizes: [
                FlowItemSize(width: 50, height: 20),
                FlowItemSize(width: 60, height: 30),
            ],
            maxWidth: nil,
            horizontalSpacing: 10,
            verticalSpacing: 6
        )
        XCTAssertEqual(unbounded.totalWidth, 120)
        XCTAssertEqual(unbounded.totalHeight, 30)
        XCTAssertEqual(unbounded.placements.count, 2)
    }

    func testContainerFontInventorySortedAllInstalledFontsDeduplicatesDeterministically() {
        let inventory = ContainerFontInventory(
            mode: "noto",
            smooth: "rgb",
            builtinFiles: [
                "SourceHanSerifCN-Regular.ttf",
                "SourceHanSansCN-Regular.ttf",
                "LXGWWenKaiMono-Regular.ttf",
            ],
            customFiles: [
                "CustomFont.ttf",
                "SourceHanSansCN-Regular.ttf",
            ]
        )
        XCTAssertEqual(inventory.sortedAllInstalledFonts, [
            "CustomFont.ttf",
            "LXGWWenKaiMono-Regular.ttf",
            "SourceHanSansCN-Regular.ttf",
            "SourceHanSerifCN-Regular.ttf",
        ])
    }
}
