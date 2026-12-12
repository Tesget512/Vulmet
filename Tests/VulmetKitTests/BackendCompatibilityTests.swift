import XCTest
@testable import VulmetKit

final class BackendCompatibilityTests: XCTestCase {
    func testWineKeepsAvailableRequestedLayer() {
        let resolution = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "accelvk",
            installedLayers: ["accelvk"]
        )
        XCTAssertEqual(resolution.effective, .accelvk)
        XCTAssertNil(resolution.warning)
    }

    func testWineFallsBackWhenRequestedLayerIsMissing() {
        let resolution = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "accelvk",
            installedLayers: []
        )
        XCTAssertEqual(resolution.effective, .d3dmetal)
        XCTAssertNotNil(resolution.warning)
    }

    func testWineRetiresLegacyDXVKAndDXMTWithAutomaticFallback() {
        let dxvkRes = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "dxvk",
            installedLayers: ["dxvk", "dxmt"],
            d3dMetalAvailable: true
        )
        XCTAssertEqual(dxvkRes.requested, .dxvk)
        XCTAssertEqual(dxvkRes.effective, .d3dmetal)
        XCTAssertFalse(dxvkRes.allowed.contains(.dxvk))
        XCTAssertFalse(dxvkRes.allowed.contains(.dxmt))
        XCTAssertNotNil(dxvkRes.warning)

        let dxmtRes = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "dxmt",
            installedLayers: ["accelvk", "dxmt"],
            d3dMetalAvailable: false
        )
        XCTAssertEqual(dxmtRes.requested, .dxmt)
        XCTAssertEqual(dxmtRes.effective, .accelvk)
        XCTAssertEqual(dxmtRes.allowed, [.accelvk, .wine])
        XCTAssertNotNil(dxmtRes.warning)
    }
}
