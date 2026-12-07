import XCTest
@testable import Port86Kit

final class TerminalLaunchScriptTests: XCTestCase {
    func testCustomWineScriptExportsContainerEnvironment() {
        let script = TerminalLaunchScript(
            containerName: "Daily Apps",
            prefixPath: "/Users/test/Library/Application Support/Port86/Prefixes/Daily Apps",
            wineRoot: "/Applications/Wine Stable.app/Contents/Resources/wine",
            runtimePath: "/Applications/Port86.app/Contents/Resources/runtime",
            cliPath: "/legacy/ignored/gptk-x86"
        ).script

        XCTAssertTrue(script.hasPrefix("#!/bin/zsh\n"))
        XCTAssertTrue(script.contains("export WINEPREFIX='/Users/test/Library/Application Support/Port86/Prefixes/Daily Apps'"))
        XCTAssertTrue(script.contains("export PATH='/Applications/Wine Stable.app/Contents/Resources/wine/bin':\"$PATH\""))
        XCTAssertTrue(script.contains("export GPTK_X86_RUNTIME_DIR='/Applications/Port86.app/Contents/Resources/runtime'"))
        XCTAssertTrue(script.contains("export WINEDLLPATH='/Applications/Port86.app/Contents/Resources/runtime:/Applications/Wine Stable.app/Contents/Resources/wine/lib/wine'"))
        XCTAssertTrue(script.contains("export WINEDEBUG='-vulkan'"))
        XCTAssertTrue(script.contains("cd '/Users/test/Library/Application Support/Port86/Prefixes/Daily Apps/drive_c'"))
        XCTAssertTrue(script.contains("rm -f \"$0\""))
        XCTAssertFalse(script.contains("python3"), "TerminalLaunchScript must have zero python3 references")
        XCTAssertFalse(script.contains("gptk-x86"), "TerminalLaunchScript must have zero gptk-x86 references")
        XCTAssertTrue(script.contains("exec '/Applications/Wine Stable.app/Contents/Resources/wine/bin/wine' cmd"))
    }

    func testCrossOverScriptScopesTheInteractiveShellToBottle() {
        let script = TerminalLaunchScript(
            containerName: "Steam",
            prefixPath: "/Users/test/Library/Application Support/CrossOver/Bottles/Steam",
            wineRoot: "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver",
            runtimePath: nil,
            cliPath: "/legacy/ignored/gptk-x86",
            crossoverBottle: "Steam"
        ).script

        XCTAssertTrue(script.contains("export CX_BOTTLE='Steam'"))
        XCTAssertTrue(script.contains("export WINEPREFIX='/Users/test/Library/Application Support/CrossOver/Bottles/Steam'"))
        XCTAssertTrue(script.contains("export PATH='/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin':\"$PATH\""))
        XCTAssertFalse(script.contains("GPTK_X86_RUNTIME_DIR"))
        XCTAssertFalse(script.contains("python3"))
        XCTAssertFalse(script.contains("gptk-x86"))
        XCTAssertTrue(script.contains("exec '/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine' --bottle 'Steam' cmd"))
    }

    func testShellQuotingEscapesSingleQuotes() {
        XCTAssertEqual(
            TerminalLaunchScript.shellQuote("/tmp/O'Reilly"),
            "'/tmp/O'\"'\"'Reilly'"
        )
    }
}
