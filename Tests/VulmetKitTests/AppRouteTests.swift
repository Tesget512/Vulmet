import XCTest
@testable import VulmetKit

final class AppRouteTests: XCTestCase {
    func testTopLevelRoutesAreExactlyThree() {
        XCTAssertEqual(AppRoute.allCases, [.library, .containers, .settings])
        XCTAssertEqual(AppRoute.library.systemImage, "house")
    }

    func testSettingsContainsOnlyGlobalSections() {
        XCTAssertEqual(
            SettingsSection.allCases,
            [.general, .engines, .layers, .cache, .diagnostics]
        )
    }

    func testLibraryViewModesCoverGridAndList() {
        XCTAssertEqual(LibraryViewMode.allCases, [.grid, .list])
    }

    func testContainerSelectionUsesWinePathIdentifiers() {
        XCTAssertEqual(ContainerSelection.wine("/tmp/A").id, "wine:/tmp/A")
        XCTAssertEqual(ContainerSelection.wine("/tmp/B").id, "wine:/tmp/B")
        XCTAssertNotEqual(
            ContainerSelection.wine("/tmp/A").id,
            ContainerSelection.wine("/tmp/B").id
        )
    }
}
