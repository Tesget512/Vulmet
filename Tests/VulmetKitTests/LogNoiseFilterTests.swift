import XCTest
@testable import VulmetKit

final class LogNoiseFilterTests: XCTestCase {
    func testSuppressesMacOSTasksetCpusetWarning() {
        let line = "winetricks: warning: taskset/cpuset not available on your platform!"
        XCTAssertTrue(LogNoiseFilter.shouldSuppress(line: line))
    }

    func testSuppressesBareTasksetWarningFromNestedWinetricks() {
        let line = "warning: taskset/cpuset not available on your platform!"
        XCTAssertTrue(LogNoiseFilter.shouldSuppress(line: line))
    }

    func testSuppressionIsCaseInsensitive() {
        let line = "Winetricks: WARNING: Taskset/Cpuset Not Available On Your Platform!"
        XCTAssertTrue(LogNoiseFilter.shouldSuppress(line: line))
    }

    func testPreservesActionableWinetricksErrors() {
        let line = "winetricks: error: failed to download corefonts"
        XCTAssertFalse(LogNoiseFilter.shouldSuppress(line: line))
    }

    func testClampsLargeLogsToBoundedTail() {
        let text = String(repeating: "a", count: 100) + "TAIL"
        let clamped = LogBuffer.clampedTail(
            text,
            limit: 80,
            keeping: 60
        )
        XCTAssertEqual(clamped.count, 60)
        XCTAssertTrue(clamped.hasSuffix("TAIL"))
    }

    func testKeepsShortLogsUnchanged() {
        XCTAssertEqual(
            LogBuffer.clampedTail("short", limit: 80, keeping: 60)
                ,
            "short"
        )
    }

    func testSuppressesCurlProgressButKeepsActionableErrors() {
        XCTAssertTrue(
            LogNoiseFilter.shouldSuppress(
                line: "% Total    % Received % Xferd  Average Speed   Time    Time     Time  Current"
            )
        )
        XCTAssertTrue(
            LogNoiseFilter.shouldSuppress(
                line: " 17  129M   17 22.3M    0     0   515k      0  0:04:16  0:00:44  0:03:32 681k"
            )
        )
        XCTAssertFalse(
            LogNoiseFilter.shouldSuppress(
                line: "curl: (22) The requested URL returned error: 404"
            )
        )
        XCTAssertTrue(
            LogNoiseFilter.shouldSuppress(
                line: "Dload  Upload   Total   Spent    Left  Speed"
            )
        )
    }

    func testSuppressesWgetProgressButKeepsProgressProtocol() {
        XCTAssertTrue(
            LogNoiseFilter.shouldSuppress(
                line: "  0K .......... .......... .......... .......... ..........  5%"
            )
        )
        XCTAssertTrue(
            LogNoiseFilter.shouldSuppress(
                line: "100%[======================================>] 12.3M  3.4MB/s"
            )
        )
        XCTAssertFalse(
            LogNoiseFilter.shouldSuppress(
                line: "VULMET_PROGRESS:3/6:winetricks: installing corefonts..."
            )
        )
        XCTAssertFalse(
            LogNoiseFilter.shouldSuppress(
                line: "PORT86_PROGRESS:3/6:winetricks: installing corefonts..."
            )
        )
    }

    func testSuppressesMoltenVKExtensionInventory() {
        XCTAssertTrue(
            LogNoiseFilter.shouldSuppress(
                line: "The following 145 Vulkan extensions are supported:"
            )
        )
        XCTAssertTrue(
            LogNoiseFilter.shouldSuppress(
                line: "\tVK_KHR_swapchain v70"
            )
        )
        XCTAssertFalse(
            LogNoiseFilter.shouldSuppress(
                line: "[mvk-info] GPU device:"
            )
        )
    }

    func testFilteredTextDropsOnlyNoise() {
        let text = """
        warning: taskset/cpuset not available on your platform!
        PORT86_PROGRESS:6/6:installing fonts
        curl: (22) The requested URL returned error: 404
        """
        XCTAssertEqual(
            LogNoiseFilter.filteredText(text),
            """
            PORT86_PROGRESS:6/6:installing fonts
            curl: (22) The requested URL returned error: 404
            """
        )
    }

    func testErrorSummaryKeepsActionableLineAndCapsTraceNoise() {
        let text = """
        0104:trace:macdrv:macdrv_SetDesktopWindow 0x20020
        0104:fixme:kernelbase:unrelated
        curl: (22) The requested URL returned error: 404
        """
        XCTAssertEqual(
            LogNoiseFilter.errorSummary(text),
            "curl: (22) The requested URL returned error: 404"
        )

        let noisy = String(repeating: "trace line\n", count: 1_000)
            + "fatal startup failure"
        let summary = LogNoiseFilter.errorSummary(noisy, limit: 40)
        XCTAssertLessThanOrEqual(summary.count, 40)
        XCTAssertTrue(summary.hasSuffix("fatal startup failure"))
    }

    func testOnlyActionableDiagnosticsBecomeOperationDetail() {
        XCTAssertFalse(
            LogNoiseFilter.isActionableDiagnostic(
                line: "0130:fixme:service:scmdatabase Auto-start service failed"
            )
        )
        XCTAssertFalse(
            LogNoiseFilter.isActionableDiagnostic(
                line: "Executing cd /Users/test/Library/Application Support/Port86"
            )
        )
        XCTAssertTrue(
            LogNoiseFilter.isActionableDiagnostic(
                line: "winetricks: error: failed to download corefonts"
            )
        )
    }

    func testSuppressesWinebthAndScmdatabaseServiceNoise() {
        let winebth = #"009c:err:ntoskrnl:ZwLoadDriver failed to create driver L"\Registry\Machine\System\CurrentControlSet\Services\winebth": c00000e5"#
        let scm = #"0034:fixme:service:scmdatabase_autostart_services Auto-start service L"winebth" failed to start: 1359"#
        let hid = "0044:err:hid:parse_descriptor failed to parse hid report"
        let plugplay = "0048:err:plugplay:try_add_device failed"
        let menubuilder = "0118:err:menubuilder:cx_wineshelllink wineshelllink returned -1073741772"

        for noise in [winebth, scm, hid, plugplay, menubuilder] {
            XCTAssertTrue(LogNoiseFilter.shouldSuppress(line: noise), "Should suppress: \(noise)")
            XCTAssertFalse(LogNoiseFilter.isActionableDiagnostic(line: noise), "Must not be actionable: \(noise)")
        }

        let combined = """
        \(winebth)
        \(scm)
        \(menubuilder)
        installer error: checksum mismatch for SteamSetup.exe
        """
        let summary = LogNoiseFilter.errorSummary(combined)
        XCTAssertEqual(summary, "installer error: checksum mismatch for SteamSetup.exe")
        XCTAssertFalse(summary.contains("winebth"))
        XCTAssertFalse(summary.contains("scmdatabase_autostart_services"))
    }
}
