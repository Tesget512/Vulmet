import XCTest
@testable import VulmetKit

final class ContainerPresentationTests: XCTestCase {
    func testLibraryDefaultsKeepDeveloperFeaturesOff() {
        XCTAssertFalse(LibraryItemDefaultOptions.standard.extendedHUD)
        XCTAssertFalse(LibraryItemDefaultOptions.standard.dxrRaytracing)
        XCTAssertFalse(LibraryItemDefaultOptions.standard.mtlDebugLayer)
        XCTAssertFalse(LibraryItemDefaultOptions.standard.amdGPUErrors)
        XCTAssertFalse(LibraryItemDefaultOptions.standard.profile)
    }

    func testOpenSourceCJKInventoryRequiresNotoModeAndBuiltinFiles() {
        let active = ContainerFontInventory(
            mode: "noto",
            smooth: "rgb",
            builtinFiles: [
                "SourceHanSansCN-Regular.ttf",
                "SourceHanSerifCN-Regular.ttf",
                "LXGWWenKaiMono-Regular.ttf",
            ],
            customFiles: ["Custom.ttf"]
        )
        XCTAssertTrue(active.usesOpenSourceCJK)
        XCTAssertTrue(active.usesStandardMultiStyleCJK)
        XCTAssertFalse(active.usesLXGWSingleCJK)
        XCTAssertEqual(active.installedRoles, Set([.sans, .serif, .mono]))
        XCTAssertEqual(active.builtinCount, 3)
        XCTAssertEqual(active.customCount, 1)

        let lxgw = ContainerFontInventory(
            mode: "lxgw",
            smooth: "rgb",
            builtinFiles: ["LXGWNeoXiHeiPlus.ttf"],
            customFiles: []
        )
        XCTAssertTrue(lxgw.usesOpenSourceCJK)
        XCTAssertTrue(lxgw.usesLXGWSingleCJK)
        XCTAssertFalse(lxgw.usesStandardMultiStyleCJK)
        XCTAssertEqual(lxgw.installedRoles, Set([.lxgwSingle]))

        let missingFiles = ContainerFontInventory(
            mode: "noto",
            smooth: "rgb",
            builtinFiles: [],
            customFiles: ["Custom.ttf"]
        )
        XCTAssertFalse(missingFiles.usesOpenSourceCJK)

        let ttcActive = ContainerFontInventory(
            mode: "noto",
            smooth: "rgb",
            builtinFiles: [
                "SourceHanSansCN-Regular.ttc",
                "SourceHanSerifCN-Regular.ttc",
                "LXGWWenKaiMono-Regular.ttc",
            ],
            customFiles: []
        )
        XCTAssertTrue(ttcActive.usesStandardMultiStyleCJK)
        XCTAssertEqual(ttcActive.installedRoles, Set([.sans, .serif, .mono]))
    }

    func testResetFontInventoryReportsWindowsNativeMode() {
        let inventory = ContainerFontInventory(
            mode: "reset",
            smooth: "gray",
            builtinFiles: [],
            customFiles: []
        )
        XCTAssertTrue(inventory.usesWindowsNativeFonts)
    }

    func testGalgameCNFontInventoryReportsForcedOverrideMode() {
        let active = ContainerFontInventory(
            mode: "galgame-cn",
            smooth: "rgb",
            builtinFiles: ["LXGWNeoXiHeiPlus.ttf"],
            customFiles: ["msgothic.ttc"]
        )
        XCTAssertTrue(active.usesGalgameCNOverride)
        XCTAssertFalse(active.usesOpenSourceCJK)
        XCTAssertFalse(active.usesWindowsNativeFonts)

        let native = ContainerFontInventory(
            mode: "windows-native",
            smooth: "rgb",
            builtinFiles: [],
            customFiles: ["msyh.ttc"]
        )
        XCTAssertTrue(native.usesWindowsNativeFonts)
    }

    func testHostExecutionModeDoesNotCallNativeExecutionRosetta() {
        XCTAssertEqual(HostExecutionMode(procTranslated: 0), .native)
        XCTAssertEqual(HostExecutionMode(procTranslated: 1), .translated)
    }
}
