import XCTest
@testable import VulmetKit

final class AccelVKAndLayerCatalogTests: XCTestCase {
    func testDetectsAMDRDNAFromIOAcceleratorClassAndPlugin() {
        let byClass = HardwareProbe.detectAMDRDNA(
            classNames: ["AMDRadeonX6000_AMDNavi23GraphicsAccelerator"],
            pluginNames: ["AMDRadeonX6000MTLDriver"]
        )
        XCTAssertTrue(byClass.isAMDRDNA)
        XCTAssertEqual(byClass.metalPluginName, "AMDRadeonX6000MTLDriver")

        let intel = HardwareProbe.detectAMDRDNA(
            classNames: ["IntelAccelerator"],
            pluginNames: ["AppleIntelKBLGraphicsMTLDriver"]
        )
        XCTAssertFalse(intel.isAMDRDNA)
    }

    func testDefaultGraphicsBackendPolicyPrefersAccelVKOnRDNAExceptElectron() {
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: true,
                accelVKInstalled: true,
                d3dMetalAvailable: true,
                isElectron: false
            ),
            .accelvk
        )
        // Electron / Chromium respects the container/system hardware backend by default.
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: true,
                accelVKInstalled: true,
                d3dMetalAvailable: true,
                isElectron: true
            ),
            .accelvk
        )
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: false,
                accelVKInstalled: true,
                d3dMetalAvailable: true,
                isElectron: false
            ),
            .d3dmetal
        )
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: false,
                accelVKInstalled: false,
                d3dMetalAvailable: false,
                isElectron: false
            ),
            .wine
        )
    }

    func testLayerAssetMatchingAndSha256Parsing() {
        XCTAssertTrue(LayerCatalog.matchesArchiveAsset(kind: .accelvk, assetName: "AccelVK-v0.1.0-macos-x86_64.tar.gz"))
        XCTAssertFalse(LayerCatalog.matchesArchiveAsset(kind: .accelvk, assetName: "AccelVK-v0.1.0-macos-x86_64.tar.gz.sha256"))

        XCTAssertTrue(LayerCatalog.matchesArchiveAsset(kind: .vkd3dProton, assetName: "vkd3d-proton-3.2.tar.zst"))
        XCTAssertFalse(LayerCatalog.matchesArchiveAsset(kind: .vkd3dProton, assetName: "vkd3d-proton-3.2.tar.gz"))

        XCTAssertTrue(LayerCatalog.matchesArchiveAsset(kind: .dxvkUpstream, assetName: "dxvk-2.6.tar.gz"))
        XCTAssertFalse(LayerCatalog.matchesArchiveAsset(kind: .dxvkUpstream, assetName: "dxvk-native-2.6.tar.gz"))

        XCTAssertTrue(LayerCatalog.matchesArchiveAsset(kind: .d3dmetal, assetName: "D3DMetal-x86-v0.2.0-macos-x86_64.tar.gz"))
        XCTAssertFalse(LayerCatalog.matchesArchiveAsset(kind: .d3dmetal, assetName: "D3DMetal-x86-v0.2.0-macos-x86_64.tar.gz.sha256"))

        let shaText = """
        1111111111111111111111111111111111111111111111111111111111111111  other.tar.gz
        2251e96760969c52fae5d6c6ce22491ea522b4c27ad89d5d966e040c53a66d09  *AccelVK-v0.1.0-macos-x86_64.tar.gz
        """
        XCTAssertEqual(
            LayerCatalog.parseSha256(from: shaText, expectedFilename: "AccelVK-v0.1.0-macos-x86_64.tar.gz"),
            "2251e96760969c52fae5d6c6ce22491ea522b4c27ad89d5d966e040c53a66d09"
        )
    }

    func testBackendCompatibilitySupportsAccelVKWithoutD3DMetal() {
        let res = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: "accelvk",
            installedLayers: ["accelvk"],
            d3dMetalAvailable: false
        )
        XCTAssertEqual(res.effective, .accelvk)
        XCTAssertEqual(res.allowed, [.accelvk, .wine])
        XCTAssertNil(res.warning)
    }
}
