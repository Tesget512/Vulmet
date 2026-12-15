import CryptoKit
import Darwin
import Foundation

public enum VirtualGamepadError: LocalizedError, Equatable {
    case invalidMode(String)
    case invalidButton(String)
    case invalidStep(String)
    case emptyPressSequence
    case stateWriteFailed(path: String, errno: Int32)
    case runtimeMissing(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidMode(raw):
            return "Invalid virtual gamepad mode '\(raw)' (expected: off|all|xinput13|xinput14)"
        case let .invalidButton(raw):
            return "Unknown virtual gamepad button '\(raw)'"
        case let .invalidStep(raw):
            return "Invalid virtual gamepad step '\(raw)'"
        case .emptyPressSequence:
            return "At least one button or WAIT:<ms> step is required"
        case let .stateWriteFailed(path, code):
            let errStr = String(cString: strerror(code))
            return "Failed to update virtual gamepad state file at \(path): \(errStr) (errno=\(code))"
        case let .runtimeMissing(hint):
            return "Virtual gamepad DLLs were not found. \(hint)"
        }
    }
}

public enum VirtualGamepadMode: String, Codable, CaseIterable, Equatable, Sendable {
    case off
    case all
    case xinput13
    case xinput14

    public static func parse(_ raw: String) -> VirtualGamepadMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off", "none", "disabled", "0":
            return .off
        case "all", "auto", "both":
            return .all
        case "xinput13", "xinput1_3", "1.3", "13":
            return .xinput13
        case "xinput14", "xinput1_4", "1.4", "14":
            return .xinput14
        default:
            return nil
        }
    }

    public var requiredDLLNames: [String] {
        switch self {
        case .off:
            return []
        case .all:
            return ["xinput1_3.dll", "xinput1_4.dll", "xinput9_1_0.dll"]
        case .xinput13:
            return ["xinput1_3.dll"]
        case .xinput14:
            return ["xinput1_4.dll"]
        }
    }

    public var dllOverrides: [String: String] {
        switch self {
        case .off:
            return [:]
        case .all:
            return [
                "xinput1_3": "b",
                "xinput1_4": "b",
                "xinput9_1_0": "b",
            ]
        case .xinput13:
            return [
                "xinput1_3": "b",
                "xinput1_4": "d",
            ]
        case .xinput14:
            return [
                "xinput1_4": "b",
            ]
        }
    }
}

public enum VirtualGamepadButton {
    public static let up: UInt16 = 0x0001
    public static let down: UInt16 = 0x0002
    public static let left: UInt16 = 0x0004
    public static let right: UInt16 = 0x0008
    public static let start: UInt16 = 0x0010
    public static let back: UInt16 = 0x0020
    public static let leftThumb: UInt16 = 0x0040
    public static let rightThumb: UInt16 = 0x0080
    public static let leftShoulder: UInt16 = 0x0100
    public static let rightShoulder: UInt16 = 0x0200
    public static let guide: UInt16 = 0x0400
    public static let a: UInt16 = 0x1000
    public static let b: UInt16 = 0x2000
    public static let x: UInt16 = 0x4000
    public static let y: UInt16 = 0x8000

    private static let orderedMasks: [(mask: UInt16, name: String)] = [
        (up, "UP"),
        (down, "DOWN"),
        (left, "LEFT"),
        (right, "RIGHT"),
        (start, "START"),
        (back, "BACK"),
        (leftThumb, "LS"),
        (rightThumb, "RS"),
        (leftShoulder, "LB"),
        (rightShoulder, "RB"),
        (guide, "GUIDE"),
        (a, "A"),
        (b, "B"),
        (x, "X"),
        (y, "Y"),
    ]

    public static func mask(forSingleName raw: String) -> UInt16? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch key {
        case "UP", "DPAD_UP":
            return up
        case "DOWN", "DPAD_DOWN":
            return down
        case "LEFT", "DPAD_LEFT":
            return left
        case "RIGHT", "DPAD_RIGHT":
            return right
        case "START", "MENU":
            return start
        case "BACK", "SELECT", "VIEW":
            return back
        case "LS", "L3", "LEFT_THUMB":
            return leftThumb
        case "RS", "R3", "RIGHT_THUMB":
            return rightThumb
        case "LB", "L1", "LEFT_SHOULDER":
            return leftShoulder
        case "RB", "R1", "RIGHT_SHOULDER":
            return rightShoulder
        case "GUIDE", "HOME", "XBOX":
            return guide
        case "A":
            return a
        case "B":
            return b
        case "X":
            return x
        case "Y":
            return y
        case "NONE", "CLEAR", "0":
            return 0
        default:
            return nil
        }
    }

    public static func parseMask(_ token: String) throws -> UInt16 {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VirtualGamepadError.invalidButton(token)
        }
        if let single = mask(forSingleName: trimmed) {
            return single
        }
        let parts = trimmed.split(separator: "+", omittingEmptySubsequences: false)
        guard parts.count > 1 else {
            throw VirtualGamepadError.invalidButton(token)
        }
        var combined: UInt16 = 0
        for part in parts {
            let partStr = String(part)
            guard let m = mask(forSingleName: partStr) else {
                throw VirtualGamepadError.invalidButton(partStr)
            }
            combined |= m
        }
        return combined
    }

    public static func activeButtonNames(for mask: UInt16) -> [String] {
        orderedMasks.compactMap { (mask & $0.mask) != 0 ? $0.name : nil }
    }
}

public enum VirtualGamepadStep: Equatable, Sendable {
    case buttons(mask: UInt16, label: String)
    case wait(milliseconds: Int)

    public static func parseSteps(_ tokens: [String]) throws -> [VirtualGamepadStep] {
        guard !tokens.isEmpty else {
            throw VirtualGamepadError.emptyPressSequence
        }
        var steps: [VirtualGamepadStep] = []
        for raw in tokens {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw VirtualGamepadError.invalidStep(raw)
            }
            let upper = trimmed.uppercased()
            if upper.hasPrefix("WAIT:") || upper.hasPrefix("SLEEP:") {
                let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2,
                      let ms = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)),
                      ms >= 0 else {
                    throw VirtualGamepadError.invalidStep(raw)
                }
                steps.append(.wait(milliseconds: ms))
            } else {
                let mask = try VirtualGamepadButton.parseMask(trimmed)
                steps.append(.buttons(mask: mask, label: upper))
            }
        }
        return steps
    }
}

public struct VirtualGamepadState: Codable, Equatable, Sendable {
    public static let magic: UInt32 = 0x5647_5031 // 'VGP1'
    public static let byteSize: Int = 24

    public var seq: UInt32
    public var buttons: UInt16
    public var leftTrigger: UInt8
    public var rightTrigger: UInt8
    public var thumbLX: Int16
    public var thumbLY: Int16
    public var thumbRX: Int16
    public var thumbRY: Int16
    public var connected: Bool

    public init(
        seq: UInt32 = 1,
        buttons: UInt16 = 0,
        leftTrigger: UInt8 = 0,
        rightTrigger: UInt8 = 0,
        thumbLX: Int16 = 0,
        thumbLY: Int16 = 0,
        thumbRX: Int16 = 0,
        thumbRY: Int16 = 0,
        connected: Bool = true
    ) {
        self.seq = seq
        self.buttons = buttons
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
        self.thumbLX = thumbLX
        self.thumbLY = thumbLY
        self.thumbRX = thumbRX
        self.thumbRY = thumbRY
        self.connected = connected
    }

    public static func clampedTrigger(_ value: Double) -> UInt8 {
        if value <= 0 { return 0 }
        if value <= 1.0 {
            return UInt8(min(255, max(0, Int((value * 255.0).rounded()))))
        }
        return UInt8(min(255, Int(value.rounded())))
    }

    public static func clampedStick(_ value: Double) -> Int16 {
        if abs(value) <= 1.0 {
            let scaled = (value * 32767.0).rounded()
            return Int16(max(-32767, min(32767, Int(scaled))))
        }
        return Int16(max(Int(Int16.min), min(Int(Int16.max), Int(value.rounded()))))
    }

    public func encode() -> Data {
        var data = Data(capacity: Self.byteSize)
        func appendLE<T: FixedWidthInteger>(_ val: T) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        appendLE(Self.magic)
        appendLE(seq == 0 ? UInt32(1) : seq)
        appendLE(buttons)
        appendLE(leftTrigger)
        appendLE(rightTrigger)
        appendLE(thumbLX)
        appendLE(thumbLY)
        appendLE(thumbRX)
        appendLE(thumbRY)
        appendLE(UInt32(connected ? 1 : 0))
        return data
    }

    public static func decode(_ data: Data) -> VirtualGamepadState? {
        func readU32(_ offset: Int) -> UInt32 {
            var v: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &v) { dst in
                data.copyBytes(to: dst, from: offset..<(offset + 4))
            }
            return UInt32(littleEndian: v)
        }
        func readU16(_ offset: Int) -> UInt16 {
            var v: UInt16 = 0
            _ = withUnsafeMutableBytes(of: &v) { dst in
                data.copyBytes(to: dst, from: offset..<(offset + 2))
            }
            return UInt16(littleEndian: v)
        }
        func readI16(_ offset: Int) -> Int16 {
            Int16(bitPattern: readU16(offset))
        }

        if data.count >= Self.byteSize && readU32(0) == Self.magic {
            return VirtualGamepadState(
                seq: max(1, readU32(4)),
                buttons: readU16(8),
                leftTrigger: data[10],
                rightTrigger: data[11],
                thumbLX: readI16(12),
                thumbLY: readI16(14),
                thumbRX: readI16(16),
                thumbRY: readI16(18),
                connected: readU32(20) != 0
            )
        }

        if data.count >= 8 {
            return VirtualGamepadState(
                seq: max(1, readU32(0)),
                buttons: UInt16(readU32(4) & 0xFFFF),
                connected: true
            )
        }

        return nil
    }
}

public enum VirtualGamepadStateStore {
    public static let defaultStatePath = "/tmp/vulmet_gamepad_state.bin"

    public static func read(from path: String) -> VirtualGamepadState? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return VirtualGamepadState.decode(data)
    }

    @discardableResult
    public static func write(_ state: VirtualGamepadState, to path: String) throws -> VirtualGamepadState {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        var normalized = state
        if normalized.seq == 0 {
            normalized.seq = 1
        }
        let payload = normalized.encode()

        let fd = Darwin.open(url.path, O_RDWR | O_CREAT, 0o644)
        if fd < 0 {
            throw VirtualGamepadError.stateWriteFailed(path: url.path, errno: errno)
        }
        defer { Darwin.close(fd) }

        let written: Int = payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.pwrite(fd, base, payload.count, 0)
        }
        if written != payload.count {
            throw VirtualGamepadError.stateWriteFailed(path: url.path, errno: errno)
        }
        if Darwin.ftruncate(fd, off_t(payload.count)) != 0 {
            throw VirtualGamepadError.stateWriteFailed(path: url.path, errno: errno)
        }
        return normalized
    }

    @discardableResult
    public static func update(
        at path: String,
        mutate: (inout VirtualGamepadState) -> Void
    ) throws -> VirtualGamepadState {
        var state = read(from: path) ?? VirtualGamepadState(seq: 0)
        mutate(&state)
        state.seq = max(1, state.seq &+ 1)
        return try write(state, to: path)
    }

    @discardableResult
    public static func reset(at path: String, connected: Bool = true) throws -> VirtualGamepadState {
        return try update(at: path) { state in
            state.buttons = 0
            state.leftTrigger = 0
            state.rightTrigger = 0
            state.thumbLX = 0
            state.thumbLY = 0
            state.thumbRX = 0
            state.thumbRY = 0
            state.connected = connected
        }
    }

    @discardableResult
    public static func executePressSequence(
        _ steps: [VirtualGamepadStep],
        statePath: String,
        holdMs: Int = 180,
        gapMs: Int = 450
    ) throws -> VirtualGamepadState {
        let clampedHoldMs = max(20, min(10_000, holdMs))
        let clampedGapMs = max(0, min(10_000, gapMs))
        var lastState = read(from: statePath) ?? VirtualGamepadState(seq: 0)

        for (index, step) in steps.enumerated() {
            switch step {
            case let .wait(ms):
                if ms > 0 {
                    Thread.sleep(forTimeInterval: Double(ms) / 1000.0)
                }
            case let .buttons(mask, _):
                lastState = try update(at: statePath) { state in
                    state.buttons = mask
                    state.connected = true
                }
                if mask != 0 {
                    Thread.sleep(forTimeInterval: Double(clampedHoldMs) / 1000.0)
                    lastState = try update(at: statePath) { state in
                        state.buttons = 0
                        state.connected = true
                    }
                    let hasNextPress = index + 1 < steps.count
                    if hasNextPress && clampedGapMs > 0 {
                        Thread.sleep(forTimeInterval: Double(clampedGapMs) / 1000.0)
                    }
                }
            }
        }
        return lastState
    }
}

public struct VirtualGamepadDLLInfo: Codable, Equatable, Sendable {
    public let name: String
    public let path: String
    public let sizeBytes: UInt64
    public let sha256: String
    public let hasWineBuiltinMarker: Bool
}

public struct VirtualGamepadStatusReport: Codable, Equatable, Sendable {
    public let installed: Bool
    public let dllDirectory: String?
    public let dlls: [VirtualGamepadDLLInfo]
    public let stateFile: String
    public let stateExists: Bool
    public let state: VirtualGamepadState?
    public let activeButtons: [String]
}

public enum VirtualGamepadRuntime {
    public static let wineBuiltinMarker = Data("Wine builtin DLL\0".utf8)
    public static let allDLLNames = ["xinput1_3.dll", "xinput1_4.dll", "xinput9_1_0.dll"]

    public static func hasWineBuiltinSignature(at url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? fh.close() }
        guard let header = try? fh.read(upToCount: 0x80),
              header.count >= 0x58 else {
            return false
        }
        guard header[0] == 0x4D && header[1] == 0x5A else { // 'MZ'
            return false
        }
        var eLfanew: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &eLfanew) { dst in
            header.copyBytes(to: dst, from: 0x3C..<0x40)
        }
        let peOffset = UInt32(littleEndian: eLfanew)
        guard peOffset >= 0x58 else {
            return false
        }
        return header.subdata(in: 0x40..<0x51) == wineBuiltinMarker
    }

    public static func resolveDLLDirectory(
        explicit: String? = nil,
        supportDir: URL = VulmetPaths.supportDirectory(),
        bundle: Bundle = .main,
        executablePath: String? = CommandLine.arguments.first,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        var candidates: [URL] = []
        if let explicit, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append(URL(fileURLWithPath: explicit, isDirectory: true))
        }
        if let envDir = environment["VULMET_VIRTUAL_GAMEPAD_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            candidates.append(URL(fileURLWithPath: envDir, isDirectory: true))
        }
        if let executablePath, !executablePath.isEmpty {
            let exeURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
            let contentsDir = exeURL.deletingLastPathComponent().deletingLastPathComponent()
            candidates.append(
                contentsDir.appendingPathComponent("Resources/tools/virtual-gamepad", isDirectory: true)
            )
        }
        candidates.append(
            bundle.bundleURL.appendingPathComponent("Contents/Resources/tools/virtual-gamepad", isDirectory: true)
        )
        candidates.append(
            URL(fileURLWithPath: "/Applications/Vulmet.app/Contents/Resources/tools/virtual-gamepad", isDirectory: true)
        )
        candidates.append(
            supportDir.appendingPathComponent("Tools/virtual-gamepad", isDirectory: true)
        )

        let fm = FileManager.default
        for cand in candidates {
            let win64 = cand.appendingPathComponent("x86_64-windows", isDirectory: true)
            if fm.fileExists(atPath: win64.appendingPathComponent("xinput1_3.dll").path) {
                return win64.standardizedFileURL
            }
            if fm.fileExists(atPath: cand.appendingPathComponent("xinput1_3.dll").path) {
                return cand.standardizedFileURL
            }
        }
        return nil
    }

    @discardableResult
    public static func stageOverlayDLLs(
        mode: VirtualGamepadMode,
        sourceDir: URL,
        destinationDir: URL
    ) throws -> [String] {
        let fm = FileManager.default
        let srcWin64 = fm.fileExists(atPath: sourceDir.appendingPathComponent("x86_64-windows/xinput1_3.dll").path)
            ? sourceDir.appendingPathComponent("x86_64-windows", isDirectory: true)
            : sourceDir
        let dstWin64 = destinationDir.appendingPathComponent("x86_64-windows", isDirectory: true)
        try fm.createDirectory(at: dstWin64, withIntermediateDirectories: true)

        var staged: [String] = []
        for dllName in mode.requiredDLLNames {
            let src = srcWin64.appendingPathComponent(dllName)
            guard fm.fileExists(atPath: src.path) else {
                throw VirtualGamepadError.runtimeMissing(
                    "Missing \(dllName) in \(srcWin64.path). Run scripts/virtual-gamepad/build-virtual-gamepad.sh."
                )
            }
            let dst = dstWin64.appendingPathComponent(dllName)
            if fm.fileExists(atPath: dst.path) {
                try fm.removeItem(at: dst)
            }
            try fm.copyItem(at: src, to: dst)
            staged.append(dllName)
        }
        return staged
    }

    public static func inspectStatus(
        statePath: String,
        explicitDir: String? = nil,
        supportDir: URL = VulmetPaths.supportDirectory(),
        bundle: Bundle = .main,
        executablePath: String? = CommandLine.arguments.first
    ) -> VirtualGamepadStatusReport {
        let fm = FileManager.default
        let resolvedDir = resolveDLLDirectory(
            explicit: explicitDir,
            supportDir: supportDir,
            bundle: bundle,
            executablePath: executablePath
        )

        var dllInfos: [VirtualGamepadDLLInfo] = []
        if let dir = resolvedDir {
            for name in allDLLNames {
                let dllURL = dir.appendingPathComponent(name)
                guard fm.fileExists(atPath: dllURL.path),
                      let data = try? Data(contentsOf: dllURL) else {
                    continue
                }
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                dllInfos.append(VirtualGamepadDLLInfo(
                    name: name,
                    path: dllURL.path,
                    sizeBytes: UInt64(data.count),
                    sha256: digest,
                    hasWineBuiltinMarker: hasWineBuiltinSignature(at: dllURL)
                ))
            }
        }

        let stateExists = fm.fileExists(atPath: statePath)
        let state = stateExists ? VirtualGamepadStateStore.read(from: statePath) : nil
        let active = state.map { VirtualGamepadButton.activeButtonNames(for: $0.buttons) } ?? []

        return VirtualGamepadStatusReport(
            installed: dllInfos.count == allDLLNames.count && dllInfos.allSatisfy(\.hasWineBuiltinMarker),
            dllDirectory: resolvedDir?.path,
            dlls: dllInfos,
            stateFile: statePath,
            stateExists: stateExists,
            state: state,
            activeButtons: active
        )
    }
}
