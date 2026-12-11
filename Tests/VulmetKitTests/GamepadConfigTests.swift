import Foundation
import XCTest
@testable import VulmetKit

final class GamepadConfigTests: XCTestCase {
    func testRegistrySpecsAndRegAddCommandsForAllModes() {
        let sdlOnlySpec = GamepadConfig.registrySpec(for: .sdlOnly)
        XCTAssertEqual(sdlOnlySpec.enableSDL, 1)
        XCTAssertEqual(sdlOnlySpec.disableHidraw, 1)

        let hidrawSpec = GamepadConfig.registrySpec(for: .hidrawPreferred)
        XCTAssertEqual(hidrawSpec.enableSDL, 0)
        XCTAssertEqual(hidrawSpec.disableHidraw, 0)

        let commands = GamepadConfig.regAddCommands(for: .sdlOnly)
        XCTAssertEqual(commands.count, 3)
        XCTAssertTrue(commands.contains([
            "reg", "add", #"HKLM\System\CurrentControlSet\Services\WineBus"#,
            "/v", "Enable SDL", "/t", "REG_DWORD", "/d", "1", "/f",
        ]))
        XCTAssertTrue(commands.contains([
            "reg", "add", #"HKLM\System\CurrentControlSet\Services\WineBus"#,
            "/v", "DisableHidraw", "/t", "REG_DWORD", "/d", "1", "/f",
        ]))
    }

    func testApplyGamepadModeWritesSystemRegAndRoundTrips() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("port86-gamepad-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try WineRegistryEditor.applyGamepadMode(prefixPath: tmp.path, mode: .sdlOnly)
        let sysReg = try String(contentsOf: tmp.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(GamepadConfig.parseMode(fromSystemReg: sysReg), .sdlOnly)

        try WineRegistryEditor.applyGamepadMode(prefixPath: tmp.path, mode: .hidrawPreferred)
        let sysReg2 = try String(contentsOf: tmp.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertEqual(GamepadConfig.parseMode(fromSystemReg: sysReg2), .hidrawPreferred)
    }

    func testLaunchEnvironmentInjectsSDLGameControllerConfigAndModeHints() {
        let mapping = "030000004c050000e60c000000010000,DualSense,a:b0,b:b1,platform:Mac OS X"
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/prefix",
            gamepadMode: .xinputCompat,
            sdlGameControllerConfig: mapping
        ))
        XCTAssertEqual(env["SDL_GAMECONTROLLERCONFIG"], mapping)
        XCTAssertEqual(env["SDL_JOYSTICK_HIDAPI"], "1")
        XCTAssertEqual(env["SDL_GAMECONTROLLER_USE_BUTTON_LABELS"], "0")
    }
}
