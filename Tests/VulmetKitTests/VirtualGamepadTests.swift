import Darwin
import Foundation
import VulmetKit
import XCTest

final class VirtualGamepadTests: XCTestCase {
    private func makeTempDir(_ label: String = #function) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("vulmet-vgp-test-\(UUID().uuidString.prefix(8))-\(label)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath()
    }

    func testButtonAndComboAndStepParsing() throws {
        XCTAssertEqual(try VirtualGamepadButton.parseMask("a"), VirtualGamepadButton.a)
        XCTAssertEqual(try VirtualGamepadButton.parseMask("DPAD_DOWN"), VirtualGamepadButton.down)
        XCTAssertEqual(
            try VirtualGamepadButton.parseMask("lb+A+right"),
            VirtualGamepadButton.leftShoulder | VirtualGamepadButton.a | VirtualGamepadButton.right
        )
        XCTAssertEqual(try VirtualGamepadButton.parseMask("NONE"), 0)
        XCTAssertThrowsError(try VirtualGamepadButton.parseMask("UNKNOWN_BTN"))
        XCTAssertThrowsError(try VirtualGamepadButton.parseMask("A+"))

        let names = VirtualGamepadButton.activeButtonNames(
            for: VirtualGamepadButton.up | VirtualGamepadButton.leftShoulder | VirtualGamepadButton.a
        )
        XCTAssertEqual(names, ["UP", "LB", "A"])

        let steps = try VirtualGamepadStep.parseSteps(["A", "WAIT:250", "LB+X"])
        XCTAssertEqual(steps, [
            .buttons(mask: VirtualGamepadButton.a, label: "A"),
            .wait(milliseconds: 250),
            .buttons(mask: VirtualGamepadButton.leftShoulder | VirtualGamepadButton.x, label: "LB+X"),
        ])
        XCTAssertThrowsError(try VirtualGamepadStep.parseSteps([]))
        XCTAssertThrowsError(try VirtualGamepadStep.parseSteps(["WAIT:abc"]))
    }

    func testBinaryCodecVGP1AndLegacyFallback() {
        let original = VirtualGamepadState(
            seq: 42,
            buttons: VirtualGamepadButton.a | VirtualGamepadButton.rightShoulder,
            leftTrigger: VirtualGamepadState.clampedTrigger(0.5),
            rightTrigger: VirtualGamepadState.clampedTrigger(1.0),
            thumbLX: VirtualGamepadState.clampedStick(-1.0),
            thumbLY: VirtualGamepadState.clampedStick(0.5),
            thumbRX: 12345,
            thumbRY: -23456,
            connected: false
        )
        let encoded = original.encode()
        XCTAssertEqual(encoded.count, VirtualGamepadState.byteSize)
        XCTAssertEqual(VirtualGamepadState.decode(encoded), original)

        // Legacy 8-byte {uint32 seq, uint32 buttons} format
        var legacy = Data()
        var seqLE = UInt32(9).littleEndian
        var btnLE = UInt32(VirtualGamepadButton.b).littleEndian
        withUnsafeBytes(of: &seqLE) { legacy.append(contentsOf: $0) }
        withUnsafeBytes(of: &btnLE) { legacy.append(contentsOf: $0) }
        let decodedLegacy = VirtualGamepadState.decode(legacy)
        XCTAssertEqual(decodedLegacy?.seq, 9)
        XCTAssertEqual(decodedLegacy?.buttons, VirtualGamepadButton.b)
        XCTAssertEqual(decodedLegacy?.connected, true)

        XCTAssertNil(VirtualGamepadState.decode(Data([1, 2, 3])))
    }

    func testStateStorePreservesInodeAndMonotonicSequence() throws {
        let dir = try makeTempDir("inode")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateFile = dir.appendingPathComponent("state.bin").path

        let s1 = try VirtualGamepadStateStore.reset(at: stateFile)
        XCTAssertEqual(s1.seq, 1)
        XCTAssertEqual(s1.buttons, 0)
        XCTAssertTrue(s1.connected)

        let attr1 = try FileManager.default.attributesOfItem(atPath: stateFile)
        let ino1 = try XCTUnwrap((attr1[.systemFileNumber] as? NSNumber)?.uint64Value)

        let s2 = try VirtualGamepadStateStore.executePressSequence(
            [.buttons(mask: VirtualGamepadButton.a, label: "A")],
            statePath: stateFile,
            holdMs: 25,
            gapMs: 0
        )
        // press (seq=2) + release (seq=3)
        XCTAssertEqual(s2.seq, 3)
        XCTAssertEqual(s2.buttons, 0)

        let attr2 = try FileManager.default.attributesOfItem(atPath: stateFile)
        let ino2 = try XCTUnwrap((attr2[.systemFileNumber] as? NSNumber)?.uint64Value)
        XCTAssertEqual(ino1, ino2, "State updates must write in place to preserve inode")
    }

    func testModeDLLOverridesAndMergeRespectsExplicitUserOverride() {
        XCTAssertEqual(VirtualGamepadMode.xinput13.requiredDLLNames, ["xinput1_3.dll"])
        XCTAssertEqual(VirtualGamepadMode.xinput13.dllOverrides, ["xinput1_3": "b", "xinput1_4": "d"])
        XCTAssertEqual(VirtualGamepadMode.xinput14.requiredDLLNames, ["xinput1_4.dll"])
        XCTAssertEqual(VirtualGamepadMode.all.requiredDLLNames, ["xinput1_3.dll", "xinput1_4.dll", "xinput9_1_0.dll"])

        let merged = WineLaunchEnvironment.mergeDLLOverrides(
            defaults: WineLaunchEnvironment.accelVKModeDefaultOverrides,
            userMap: VirtualGamepadMode.xinput13.dllOverrides,
            existingEnvValue: nil
        )
        XCTAssertTrue(merged.contains("xinput1_3=b"))
        XCTAssertTrue(merged.contains("xinput1_4=d"))
        XCTAssertTrue(merged.contains("d3d12=n"))

        let mergedWithUser = WineLaunchEnvironment.mergeDLLOverrides(
            defaults: WineLaunchEnvironment.accelVKModeDefaultOverrides,
            userMap: ["xinput1_3": "b"],
            existingEnvValue: "xinput1_4=d"
        )
        XCTAssertTrue(mergedWithUser.hasPrefix("xinput1_4=d;xinput1_3=b"))
        XCTAssertTrue(mergedWithUser.contains("d3d12=n"))
    }

    func testWineBuiltinSignatureDetection() throws {
        let dir = try makeTempDir("sig")
        defer { try? FileManager.default.removeItem(at: dir) }

        var fakePE = Data(count: 0x100)
        fakePE[0] = 0x4D // M
        fakePE[1] = 0x5A // Z
        fakePE[0x3C] = 0x78 // e_lfanew = 0x78
        fakePE.replaceSubrange(0x40..<0x51, with: Data("Wine builtin DLL\0".utf8))
        let goodURL = dir.appendingPathComponent("good.dll")
        try fakePE.write(to: goodURL)
        XCTAssertTrue(VirtualGamepadRuntime.hasWineBuiltinSignature(at: goodURL))

        fakePE[0x40] = 0x00
        let badURL = dir.appendingPathComponent("bad.dll")
        try fakePE.write(to: badURL)
        XCTAssertFalse(VirtualGamepadRuntime.hasWineBuiltinSignature(at: badURL))
    }

    func testCLIGamepadParserAndLaunchFlags() throws {
        XCTAssertEqual(
            try VulmetCLICommand.parse(["gamepad", "status", "--state", "/tmp/s.bin", "--virtual-gamepad-dir", "/tmp/d", "--json"]),
            .gamepadStatus(statePath: "/tmp/s.bin", dllDir: "/tmp/d", json: true)
        )
        XCTAssertEqual(
            try VulmetCLICommand.parse(["gamepad", "reset", "--state", "/tmp/s.bin", "--disconnected", "--json"]),
            .gamepadReset(statePath: "/tmp/s.bin", disconnected: true, json: true)
        )
        XCTAssertEqual(
            try VulmetCLICommand.parse(["gamepad", "press", "A", "WAIT:500", "LB+DOWN", "--hold-ms", "150", "--gap-ms", "300", "--state", "/tmp/s.bin"]),
            .gamepadPress(tokens: ["A", "WAIT:500", "LB+DOWN"], statePath: "/tmp/s.bin", holdMs: 150, gapMs: 300, json: false)
        )
        XCTAssertEqual(
            try VulmetCLICommand.parse(["gamepad", "hold", "A", "RB", "--lt", "0.75", "--lx", "-0.5", "--state", "/tmp/s.bin"]),
            .gamepadHold(buttons: ["A", "RB"], statePath: "/tmp/s.bin", lt: 0.75, rt: nil, lx: -0.5, ly: nil, rx: nil, ry: nil, json: false)
        )
        XCTAssertEqual(
            try VulmetCLICommand.parse(["gamepad", "stick", "--lx", "-0.8", "--rt", "1.0", "--hold-ms", "200", "--json"]),
            .gamepadStick(statePath: VirtualGamepadStateStore.defaultStatePath, lx: -0.8, ly: nil, rx: nil, ry: nil, lt: nil, rt: 1.0, holdMs: 200, json: true)
        )

        let execCmd = try VulmetCLICommand.parse([
            "exec", "--prefix", "DailyApps", "--exe", "/tmp/game.exe",
            "--virtual-gamepad", "xinput13",
            "--virtual-gamepad-state", "/tmp/g.bin",
            "--virtual-gamepad-trace", "/tmp/g.log",
            "--virtual-gamepad-dir", "/tmp/vg",
        ])
        if case let .exec(opts, _) = execCmd {
            XCTAssertEqual(opts.virtualGamepadMode, .xinput13)
            XCTAssertEqual(opts.virtualGamepadStatePath, "/tmp/g.bin")
            XCTAssertEqual(opts.virtualGamepadTracePath, "/tmp/g.log")
            XCTAssertEqual(opts.virtualGamepadDir, "/tmp/vg")
        } else {
            XCTFail("Expected .exec")
        }

        XCTAssertThrowsError(try VulmetCLICommand.parse(["gamepad", "press"]))
        XCTAssertThrowsError(try VulmetCLICommand.parse(["gamepad", "stick"]))
        XCTAssertThrowsError(try VulmetCLICommand.parse(["exec", "--prefix", "DailyApps", "--exe", "/tmp/a.exe", "--virtual-gamepad", "bogus"]))
    }
}
