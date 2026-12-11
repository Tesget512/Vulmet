import XCTest
@testable import VulmetKit

final class BackendCompatibilityTests: XCTestCase {
    func testCrossoverRejectsExternalPort86Layers() {
        let resolution = BackendCompatibility.resolve(
            containerKind: .crossover,
            requested: "dxvk",
            installedLayers: ["dxvk", "dxmt"]
        )
        XCTAssertEqual(resolution.effective, .wine)
        XCTAssertEqual(resolution.allowed, [.wine])
        XCTAssertNotNil(resolution.warning)
    }

    func testWineKeepsAvailableRequestedLayer() {
        let resolution = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "dxvk",
            installedLayers: ["dxvk"]
        )
        XCTAssertEqual(resolution.effective, .dxvk)
        XCTAssertNil(resolution.warning)
    }

    func testWineFallsBackWhenRequestedLayerIsMissing() {
        let resolution = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "dxmt",
            installedLayers: []
        )
        XCTAssertEqual(resolution.effective, .d3dmetal)
        XCTAssertNotNil(resolution.warning)
    }
}
