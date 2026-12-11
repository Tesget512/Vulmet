import CoreGraphics
import XCTest
@testable import VulmetKit

final class PerformanceHUDWindowTrackingTests: XCTestCase {
    func testConvertCGWindowBoundsToAppKitStandard1080p4KAndMultiMonitor() {
        // Standard 1080p primary display (origin (0,0), maxY = 1080)
        let cg1080 = CGRect(x: 100, y: 80, width: 1280, height: 720)
        let appKit1080 = HUDWindowAnchorCalculator.convertCGWindowBoundsToAppKit(
            cg1080,
            primaryScreenMaxY: 1080
        )
        XCTAssertEqual(appKit1080, CGRect(x: 100, y: 280, width: 1280, height: 720))

        // Fullscreen 4K primary display (3840x2160)
        let cg4K = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let appKit4K = HUDWindowAnchorCalculator.convertCGWindowBoundsToAppKit(
            cg4K,
            primaryScreenMaxY: 2160
        )
        XCTAssertEqual(appKit4K, CGRect(x: 0, y: 0, width: 3840, height: 2160))

        // Secondary monitor to the right (x = 1920, 2560x1440 top-aligned with primary 1080p)
        let cgRightMonitor = CGRect(x: 2020, y: 100, width: 1600, height: 900)
        let appKitRightMonitor = HUDWindowAnchorCalculator.convertCGWindowBoundsToAppKit(
            cgRightMonitor,
            primaryScreenMaxY: 1080
        )
        XCTAssertEqual(appKitRightMonitor, CGRect(x: 2020, y: 80, width: 1600, height: 900))

        // Secondary monitor stacked above primary 1080p (negative CG y -> AppKit y >= 1080)
        let cgTopMonitor = CGRect(x: 50, y: -900, width: 1280, height: 720)
        let appKitTopMonitor = HUDWindowAnchorCalculator.convertCGWindowBoundsToAppKit(
            cgTopMonitor,
            primaryScreenMaxY: 1080
        )
        XCTAssertEqual(appKitTopMonitor, CGRect(x: 50, y: 1260, width: 1280, height: 720))

        // Secondary monitor stacked below primary 1080p (CG y >= 1080 -> negative AppKit y)
        let cgBottomMonitor = CGRect(x: 0, y: 1080, width: 1920, height: 1080)
        let appKitBottomMonitor = HUDWindowAnchorCalculator.convertCGWindowBoundsToAppKit(
            cgBottomMonitor,
            primaryScreenMaxY: 1080
        )
        XCTAssertEqual(appKitBottomMonitor, CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    }

    func testIsWindowFullscreenRespectsTolerance() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        XCTAssertTrue(HUDWindowAnchorCalculator.isWindowFullscreen(screen, screenFrameAppKit: screen))

        let slightJitter = CGRect(x: 2, y: -2, width: 2557, height: 1443)
        XCTAssertTrue(HUDWindowAnchorCalculator.isWindowFullscreen(slightJitter, screenFrameAppKit: screen, tolerance: 4))

        let windowedWithMenuBar = CGRect(x: 0, y: 0, width: 2560, height: 1415)
        XCTAssertFalse(HUDWindowAnchorCalculator.isWindowFullscreen(windowedWithMenuBar, screenFrameAppKit: screen, tolerance: 4))

        XCTAssertFalse(HUDWindowAnchorCalculator.isWindowFullscreen(screen, screenFrameAppKit: .zero))
    }

    func testContentRectDeductsTitleBarOnlyInWindowedModeAndClampsShortWindows() {
        let windowFrame = CGRect(x: 200, y: 150, width: 1280, height: 748)

        let windowedContent = HUDWindowAnchorCalculator.contentRect(
            forWindowFrame: windowFrame,
            isFullscreen: false
        )
        XCTAssertEqual(windowedContent, CGRect(x: 200, y: 150, width: 1280, height: 720))

        let fullscreenContent = HUDWindowAnchorCalculator.contentRect(
            forWindowFrame: windowFrame,
            isFullscreen: true
        )
        XCTAssertEqual(fullscreenContent, windowFrame)

        let shortWindow = CGRect(x: 40, y: 60, width: 300, height: 18)
        let shortContent = HUDWindowAnchorCalculator.contentRect(
            forWindowFrame: shortWindow,
            isFullscreen: false,
            titleBarHeight: 28
        )
        XCTAssertEqual(shortContent, CGRect(x: 40, y: 60, width: 300, height: 0))
    }

    func testPanelFrameAllFourCornersWindowedAndFullscreen() {
        let windowFrame = CGRect(x: 100, y: 100, width: 1280, height: 748)
        let panelSize = CGSize(width: 268, height: 158)
        let metrics = HUDWindowAnchorMetrics(titleBarHeight: 28, innerInset: 12)
        // Windowed content rect: x=100..1380, y=100..820 (height 720)
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: windowFrame,
                isFullscreen: false,
                panelSize: panelSize,
                corner: .topLeft,
                metrics: metrics
            ),
            CGRect(x: 112, y: 820 - 158 - 12, width: 268, height: 158)
        )
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: windowFrame,
                isFullscreen: false,
                panelSize: panelSize,
                corner: .topRight,
                metrics: metrics
            ),
            CGRect(x: 1380 - 268 - 12, y: 820 - 158 - 12, width: 268, height: 158)
        )
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: windowFrame,
                isFullscreen: false,
                panelSize: panelSize,
                corner: .bottomLeft,
                metrics: metrics
            ),
            CGRect(x: 112, y: 112, width: 268, height: 158)
        )
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: windowFrame,
                isFullscreen: false,
                panelSize: panelSize,
                corner: .bottomRight,
                metrics: metrics
            ),
            CGRect(x: 1380 - 268 - 12, y: 112, width: 268, height: 158)
        )

        // Fullscreen content rect: full 1920x1080 with 0pt title bar deduction and 12pt inner inset
        let fullFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: fullFrame,
                isFullscreen: true,
                panelSize: panelSize,
                corner: .topLeft,
                metrics: metrics
            ),
            CGRect(x: 12, y: 1080 - 158 - 12, width: 268, height: 158)
        )
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: fullFrame,
                isFullscreen: true,
                panelSize: panelSize,
                corner: .topRight,
                metrics: metrics
            ),
            CGRect(x: 1920 - 268 - 12, y: 1080 - 158 - 12, width: 268, height: 158)
        )
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: fullFrame,
                isFullscreen: true,
                panelSize: panelSize,
                corner: .bottomLeft,
                metrics: metrics
            ),
            CGRect(x: 12, y: 12, width: 268, height: 158)
        )
        XCTAssertEqual(
            HUDWindowAnchorCalculator.panelFrame(
                forWindowFrame: fullFrame,
                isFullscreen: true,
                panelSize: panelSize,
                corner: .bottomRight,
                metrics: metrics
            ),
            CGRect(x: 1920 - 268 - 12, y: 12, width: 268, height: 158)
        )
    }

    func testPanelFrameBoundaryClampingForSmallAndOffScreenWindows() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let topBarSize = CGSize(width: 560, height: 32)

        // Window narrower than panel + 2*inset: centers horizontally within window and stays on screen
        let narrowWindow = CGRect(x: 500, y: 300, width: 400, height: 300)
        let narrowResult = HUDWindowAnchorCalculator.panelFrame(
            forWindowFrame: narrowWindow,
            isFullscreen: false,
            panelSize: topBarSize,
            corner: .topLeft,
            clampBounds: screen
        )
        XCTAssertEqual(narrowResult.origin.x, 500 + (400 - 560) / 2, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(narrowResult.minX, screen.minX)
        XCTAssertLessThanOrEqual(narrowResult.maxX, screen.maxX)

        // Window pushed partially past the right and bottom edges of the screen
        let offScreenRightBottom = CGRect(x: 1700, y: -120, width: 800, height: 600)
        let clampedRightBottom = HUDWindowAnchorCalculator.panelFrame(
            forWindowFrame: offScreenRightBottom,
            isFullscreen: false,
            panelSize: topBarSize,
            corner: .bottomRight,
            clampBounds: screen
        )
        XCTAssertEqual(clampedRightBottom.maxX, screen.maxX, accuracy: 0.01)
        XCTAssertEqual(clampedRightBottom.minY, screen.minY, accuracy: 0.01)

        // Window pushed partially past left and top edges of the screen
        let offScreenLeftTop = CGRect(x: -300, y: 900, width: 800, height: 600)
        let clampedLeftTop = HUDWindowAnchorCalculator.panelFrame(
            forWindowFrame: offScreenLeftTop,
            isFullscreen: false,
            panelSize: CGSize(width: 268, height: 158),
            corner: .topLeft,
            clampBounds: screen
        )
        XCTAssertEqual(clampedLeftTop.minX, screen.minX, accuracy: 0.01)
        XCTAssertEqual(clampedLeftTop.maxY, screen.maxY, accuracy: 0.01)
    }

    func testScreenPreviewPanelFrameAnchorsToVisibleScreen() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)
        let size = CGSize(width: 128, height: 34)

        let topLeft = HUDWindowAnchorCalculator.screenPreviewPanelFrame(
            visibleScreenFrame: visible,
            panelSize: size,
            corner: .topLeft
        )
        XCTAssertEqual(topLeft, CGRect(x: 14, y: 875 - 34 - 14, width: 128, height: 34))

        let bottomRight = HUDWindowAnchorCalculator.screenPreviewPanelFrame(
            visibleScreenFrame: visible,
            panelSize: size,
            corner: .bottomRight
        )
        XCTAssertEqual(bottomRight, CGRect(x: 1440 - 128 - 14, y: 70 + 14, width: 128, height: 34))
    }

    func testSelectBestGameWindowFiltersNoiseAndPrefersLargestMatchingWindow() {
        let ownPID: Int32 = 100
        let gamePID: Int32 = 4200
        let otherAppPID: Int32 = 9000

        let candidates: [HUDWindowCandidate] = [
            // Own app window must be ignored
            HUDWindowCandidate(
                windowNumber: 1,
                ownerPID: ownPID,
                ownerName: "Port86",
                title: "Port86",
                boundsCG: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                layer: 0,
                alpha: 1,
                isOnScreen: true,
                zOrderIndex: 0
            ),
            // Non-zero layer overlay from matching PID must be ignored
            HUDWindowCandidate(
                windowNumber: 2,
                ownerPID: gamePID,
                ownerName: "wine64-preloader",
                title: "Overlay",
                boundsCG: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                layer: 25,
                alpha: 1,
                isOnScreen: true,
                zOrderIndex: 1
            ),
            // Tiny utility window from matching PID must be ignored
            HUDWindowCandidate(
                windowNumber: 3,
                ownerPID: gamePID,
                ownerName: "wine64-preloader",
                title: "Tooltip",
                boundsCG: CGRect(x: 10, y: 10, width: 80, height: 40),
                layer: 0,
                alpha: 1,
                isOnScreen: true,
                zOrderIndex: 2
            ),
            // Smaller launcher window from matching PID
            HUDWindowCandidate(
                windowNumber: 4,
                ownerPID: gamePID,
                ownerName: "wine64-preloader",
                title: "Launcher",
                boundsCG: CGRect(x: 200, y: 200, width: 640, height: 400),
                layer: 0,
                alpha: 1,
                isOnScreen: true,
                zOrderIndex: 3
            ),
            // Unrelated browser window (larger, but not in matchingPIDs)
            HUDWindowCandidate(
                windowNumber: 5,
                ownerPID: otherAppPID,
                ownerName: "Safari",
                title: "Browser",
                boundsCG: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                layer: 0,
                alpha: 1,
                isOnScreen: true,
                zOrderIndex: 4
            ),
            // Actual game viewport window
            HUDWindowCandidate(
                windowNumber: 6,
                ownerPID: gamePID,
                ownerName: "wine64-preloader",
                title: "Cyberpunk 2077",
                boundsCG: CGRect(x: 120, y: 80, width: 1600, height: 900),
                layer: 0,
                alpha: 1,
                isOnScreen: true,
                zOrderIndex: 5
            ),
            // Offscreen giant window must be ignored
            HUDWindowCandidate(
                windowNumber: 7,
                ownerPID: gamePID,
                ownerName: "wine64-preloader",
                title: "Hidden",
                boundsCG: CGRect(x: 0, y: 0, width: 3840, height: 2160),
                layer: 0,
                alpha: 1,
                isOnScreen: false,
                zOrderIndex: 6
            )
        ]

        let selected = HUDWindowAnchorCalculator.selectBestGameWindow(
            from: candidates,
            matchingPIDs: [gamePID],
            executableHint: "Cyberpunk2077.exe",
            ownPID: ownPID
        )
        XCTAssertEqual(selected?.windowNumber, 6)

        // Fallback by executable hint when PID set is empty
        let hintSelected = HUDWindowAnchorCalculator.selectBestGameWindow(
            from: candidates,
            matchingPIDs: [],
            executableHint: "C:\\Games\\Cyberpunk\\Cyberpunk.exe",
            ownPID: ownPID
        )
        XCTAssertEqual(hintSelected?.windowNumber, 6)
    }

    func testIsTargetWindowForegroundHandlesFrontmostWineGroupAndOcclusion() {
        let ownPID: Int32 = 100
        let launcherPID: Int32 = 4100
        let gamePID: Int32 = 4200
        let safariPID: Int32 = 9000

        let gameWindow = HUDWindowCandidate(
            windowNumber: 10,
            ownerPID: gamePID,
            ownerName: "wine64-preloader",
            title: "Game",
            boundsCG: CGRect(x: 100, y: 100, width: 1280, height: 720),
            layer: 0,
            alpha: 1,
            isOnScreen: true,
            zOrderIndex: 2
        )
        let hudOverlay = HUDWindowCandidate(
            windowNumber: 11,
            ownerPID: ownPID,
            ownerName: "Port86",
            title: "",
            boundsCG: CGRect(x: 112, y: 140, width: 268, height: 158),
            layer: 25,
            alpha: 1,
            isOnScreen: true,
            zOrderIndex: 0
        )
        let smallSideWindow = HUDWindowCandidate(
            windowNumber: 12,
            ownerPID: safariPID,
            ownerName: "Notes",
            title: "Note",
            boundsCG: CGRect(x: 1500, y: 100, width: 300, height: 300),
            layer: 0,
            alpha: 1,
            isOnScreen: true,
            zOrderIndex: 1
        )
        let occludingWindow = HUDWindowCandidate(
            windowNumber: 13,
            ownerPID: safariPID,
            ownerName: "Safari",
            title: "Docs",
            boundsCG: CGRect(x: 80, y: 80, width: 1400, height: 800),
            layer: 0,
            alpha: 1,
            isOnScreen: true,
            zOrderIndex: 1
        )

        // Frontmost app is gamePID and unoccluded -> true
        XCTAssertTrue(
            HUDWindowAnchorCalculator.isTargetWindowForeground(
                target: gameWindow,
                allCandidates: [hudOverlay, smallSideWindow, gameWindow],
                frontmostAppPID: gamePID,
                ownPID: ownPID
            )
        )

        // Frontmost app is another PID in the same Wine process group -> true
        XCTAssertTrue(
            HUDWindowAnchorCalculator.isTargetWindowForeground(
                target: gameWindow,
                allCandidates: [hudOverlay, gameWindow],
                frontmostAppPID: launcherPID,
                matchingPIDs: [launcherPID, gamePID],
                ownPID: ownPID
            )
        )

        // Another app is frontmost -> false
        XCTAssertFalse(
            HUDWindowAnchorCalculator.isTargetWindowForeground(
                target: gameWindow,
                allCandidates: [hudOverlay, gameWindow],
                frontmostAppPID: safariPID,
                matchingPIDs: [launcherPID, gamePID],
                ownPID: ownPID
            )
        )

        // Unrelated normal-layer window fully occludes target -> false
        XCTAssertFalse(
            HUDWindowAnchorCalculator.isTargetWindowForeground(
                target: gameWindow,
                allCandidates: [hudOverlay, occludingWindow, gameWindow],
                frontmostAppPID: gamePID,
                matchingPIDs: [launcherPID, gamePID],
                ownPID: ownPID
            )
        )
    }

    func testShouldDisplayHUDRejectsSmallDialogsAndUpdaters() {
        let minimalSize = CGSize(width: 128, height: 34)
        let topBarSize = CGSize(width: 560, height: 32)
        let fullCardSize = CGSize(width: 268, height: 158)

        // Small Steam updater bars -> false for all modes
        for updaterBounds in [
            CGRect(x: 500, y: 400, width: 380, height: 140),
            CGRect(x: 500, y: 400, width: 420, height: 200),
        ] {
            for panelSize in [minimalSize, topBarSize, fullCardSize] {
                XCTAssertFalse(
                    HUDWindowAnchorCalculator.shouldDisplayHUD(
                        forWindowBounds: updaterBounds,
                        panelSize: panelSize
                    )
                )
            }
        }

        // Small dialogs just below the 480x320 minimum floor -> false
        XCTAssertFalse(
            HUDWindowAnchorCalculator.shouldDisplayHUD(
                forWindowBounds: CGRect(x: 200, y: 200, width: 479, height: 320),
                panelSize: minimalSize
            )
        )
        XCTAssertFalse(
            HUDWindowAnchorCalculator.shouldDisplayHUD(
                forWindowBounds: CGRect(x: 200, y: 200, width: 480, height: 319),
                panelSize: minimalSize
            )
        )

        // Invalid / non-positive / non-finite bounds -> false
        XCTAssertFalse(
            HUDWindowAnchorCalculator.shouldDisplayHUD(
                forWindowBounds: .zero,
                panelSize: minimalSize
            )
        )
        XCTAssertFalse(
            HUDWindowAnchorCalculator.shouldDisplayHUD(
                forWindowBounds: CGRect(x: 0, y: 0, width: 1280, height: 720),
                panelSize: .zero
            )
        )
    }

    func testShouldDisplayHUDSteamLoginAndFullGameWindows() {
        let minimalSize = CGSize(width: 128, height: 34)
        let topBarSize = CGSize(width: 560, height: 32)
        let fullCardSize = CGSize(width: 268, height: 158)

        // Normal Steam login window (525x330 logical pts = 1050x660 Retina):
        // - minimalFPS (128x34): passes width/height/multiplier and 2.5% area <= 20% -> true
        // - topBar (560x32): fails width >= 560*1.8 -> false
        // - fullCard (268x158): fails area ratio (24.4% > 20%) -> false
        let steamLoginBounds = CGRect(x: 300, y: 200, width: 525, height: 330)
        XCTAssertTrue(
            HUDWindowAnchorCalculator.shouldDisplayHUD(
                forWindowBounds: steamLoginBounds,
                panelSize: minimalSize
            )
        )
        XCTAssertFalse(
            HUDWindowAnchorCalculator.shouldDisplayHUD(
                forWindowBounds: steamLoginBounds,
                panelSize: topBarSize
            )
        )
        XCTAssertFalse(
            HUDWindowAnchorCalculator.shouldDisplayHUD(
                forWindowBounds: steamLoginBounds,
                panelSize: fullCardSize
            )
        )

        // Full game windows (1280x720, 1920x1080) -> true for all modes
        for gameBounds in [
            CGRect(x: 100, y: 80, width: 1280, height: 720),
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
        ] {
            for panelSize in [minimalSize, topBarSize, fullCardSize] {
                XCTAssertTrue(
                    HUDWindowAnchorCalculator.shouldDisplayHUD(
                        forWindowBounds: gameBounds,
                        panelSize: panelSize
                    )
                )
            }
        }
    }
}
