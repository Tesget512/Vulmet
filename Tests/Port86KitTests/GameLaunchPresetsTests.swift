import Foundation
import XCTest
@testable import Port86Kit

final class GameLaunchPresetsTests: XCTestCase {
    func testFourLaunchPresetsGenerateExpectedPatches() {
        let vn = GameLaunchPresets.buildPatch(for: .japaneseVN)
        XCTAssertEqual(vn.locale, "ja_JP.UTF-8")
        XCTAssertEqual(vn.graphicsBackend, .wine)

        let unityWithMsync = GameLaunchPresets.buildPatch(
            for: .unityBepInEx,
            context: GameLaunchPresetContext(engineSupportsMsync: true)
        )
        XCTAssertEqual(unityWithMsync.mergedDLLOverrides["winhttp"], "n,b")
        XCTAssertEqual(unityWithMsync.syncMode, .msync)

        let unityWithoutMsync = GameLaunchPresets.buildPatch(
            for: .unityBepInEx,
            context: GameLaunchPresetContext(engineSupportsMsync: false)
        )
        XCTAssertEqual(unityWithoutMsync.syncMode, .esync)
        XCTAssertEqual(unityWithoutMsync.msync, false)
        XCTAssertEqual(unityWithoutMsync.esync, true)

        let aaaRDNA = GameLaunchPresets.buildPatch(
            for: .dx11dx12AAA,
            context: GameLaunchPresetContext(hasAMDRDNA: true, accelVKInstalled: true, engineSupportsMsync: true)
        )
        XCTAssertEqual(aaaRDNA.graphicsBackend, .accelvk)
        XCTAssertEqual(aaaRDNA.noCache, false)

        let aaaMetal = GameLaunchPresets.buildPatch(
            for: .dx11dx12AAA,
            context: GameLaunchPresetContext(hasAMDRDNA: false, accelVKInstalled: false, engineSupportsMsync: true)
        )
        XCTAssertEqual(aaaMetal.graphicsBackend, .d3dmetal)

        let electron = GameLaunchPresets.buildPatch(for: .electronCEF)
        XCTAssertNil(electron.graphicsBackend)
        XCTAssertEqual(electron.chromiumCompatMode, .off)
        XCTAssertTrue(electron.appendArguments.contains("--no-sandbox"))
        XCTAssertFalse(electron.appendArguments.contains("--disable-gpu-compositing"))
        XCTAssertFalse(electron.appendArguments.contains("--in-process-gpu"))
    }

    func testCommunityCompatLinksUseAppIDForSteamAndURLEncodeForNonSteam() {
        let steamProton = CommunityCompatLinks.protonDBURL(title: "Hades", steamAppID: "1145360")
        XCTAssertEqual(steamProton?.absoluteString, "https://www.protondb.com/app/1145360")

        let steamPCGW = CommunityCompatLinks.pcGamingWikiURL(title: "Hades", steamAppID: "1145360")
        XCTAssertEqual(steamPCGW?.absoluteString, "https://www.pcgamingwiki.com/api/appid.php?appid=1145360")

        let nonSteamProton = CommunityCompatLinks.protonDBURL(title: "ts 魔王 & Plus", steamAppID: nil)
        XCTAssertEqual(nonSteamProton?.host, "www.protondb.com")
        XCTAssertTrue(nonSteamProton?.absoluteString.contains("search?q=") == true)
        XCTAssertFalse(nonSteamProton?.absoluteString.contains(" ") == true)

        let nonSteamPCGW = CommunityCompatLinks.pcGamingWikiURL(title: "Natsunosakari", steamAppID: "")
        XCTAssertEqual(nonSteamPCGW?.absoluteString, "https://www.pcgamingwiki.com/w/index.php?search=Natsunosakari")
    }

    func testLastRunFormatterReturnsJustNowUnderSixtySeconds() {
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        XCTAssertEqual(LastRunFormatter.format(nil, now: now, isChinese: true), "从未运行")
        XCTAssertEqual(LastRunFormatter.format(nil, now: now, isChinese: false), "Never")

        // Exact launch moment (0s delta) must show "刚刚" / "Just now", never "0秒后"
        XCTAssertEqual(LastRunFormatter.format(now, now: now, isChinese: true), "刚刚")
        XCTAssertEqual(LastRunFormatter.format(now, now: now, isChinese: false), "Just now")
        XCTAssertEqual(LastRunFormatter.format(now.addingTimeInterval(-45), now: now, isChinese: true), "刚刚")
        XCTAssertEqual(LastRunFormatter.format(now.addingTimeInterval(-59), now: now, isChinese: false), "Just now")

        // >= 60s falls back to relative formatter
        let older = LastRunFormatter.format(now.addingTimeInterval(-180), now: now, isChinese: true)
        XCTAssertNotEqual(older, "刚刚")
        XCTAssertFalse(older.contains("0秒后"))
    }
}
