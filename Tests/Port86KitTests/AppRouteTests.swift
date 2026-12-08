import XCTest
@testable import Port86Kit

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

    func testContainerSelectionSeparatesPrefixAndBottleNamespaces() {
        XCTAssertEqual(ContainerSelection.wine("/tmp/A").id, "wine:/tmp/A")
        XCTAssertEqual(ContainerSelection.crossover("A").id, "crossover:A")
        XCTAssertNotEqual(
            ContainerSelection.wine("A").id,
            ContainerSelection.crossover("A").id
        )
    }
}
