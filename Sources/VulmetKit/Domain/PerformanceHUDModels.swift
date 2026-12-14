import Foundation

/// Standard Vulkan HUD presets backed by upstream Mesa `VK_LAYER_MESA_overlay`
/// (zero Metal.framework linkage, zero runtime overhead when `.off`).
public enum HUDDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case compact
    case detailed

    public var id: String { rawValue }

    public var nextMode: HUDDisplayMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .off }
        return all[(idx + 1) % all.count]
    }

    public static func fromPersisted(_ raw: String) -> HUDDisplayMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off", "0", "false", "none":
            return .off
        case "compact", "minimal", "minimalfps", "topbar", "simple":
            return .compact
        case "detailed", "full", "fullcard", "advanced":
            return .detailed
        default:
            return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        self = Self.fromPersisted(raw) ?? .off
    }
}

public enum HUDCorner: String, Codable, CaseIterable, Identifiable, Sendable {
    case topLeft
    case topRight
    case bottomRight
    case bottomLeft

    public var id: String { rawValue }

    public var nextCorner: HUDCorner {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .topLeft }
        return all[(idx + 1) % all.count]
    }

    public var mesaOverlayPosition: String {
        switch self {
        case .topLeft: return "top-left"
        case .topRight: return "top-right"
        case .bottomRight: return "bottom-right"
        case .bottomLeft: return "bottom-left"
        }
    }

    public static func fromCLI(_ raw: String) -> HUDCorner? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "top-left", "topleft", "tl": return .topLeft
        case "top-right", "topright", "tr": return .topRight
        case "bottom-right", "bottomright", "br": return .bottomRight
        case "bottom-left", "bottomleft", "bl": return .bottomLeft
        default: return nil
        }
    }
}

public enum HUDOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case inherit
    case off
    case compact
    case detailed

    public var id: String { rawValue }

    public func resolved(global: HUDDisplayMode) -> HUDDisplayMode {
        switch self {
        case .inherit: return global
        case .off: return .off
        case .compact: return .compact
        case .detailed: return .detailed
        }
    }

    public static func fromPersisted(_ raw: String) -> HUDOverride? {
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if low == "inherit" { return .inherit }
        if let mode = HUDDisplayMode.fromPersisted(low) {
            switch mode {
            case .off: return .off
            case .compact: return .compact
            case .detailed: return .detailed
            }
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        self = Self.fromPersisted(raw) ?? .inherit
    }
}

/// Shared persistence for global Vulkan HUD preset & corner (used by both GUI & vulmet-cli).
public enum HUDGlobalSettingsStore {
    public static func loadMode(from defaults: UserDefaults = .standard) -> HUDDisplayMode {
        guard let raw = VulmetDefaults.string(
            forKey: VulmetDefaults.Keys.hudGlobalMode,
            legacyKey: VulmetDefaults.Keys.legacyHUDGlobalMode,
            in: defaults
        ) else {
            return .off
        }
        return HUDDisplayMode.fromPersisted(raw) ?? .off
    }

    public static func loadCorner(from defaults: UserDefaults = .standard) -> HUDCorner {
        guard let raw = VulmetDefaults.string(
            forKey: VulmetDefaults.Keys.hudCorner,
            legacyKey: VulmetDefaults.Keys.legacyHUDCorner,
            in: defaults
        ) else {
            return .topLeft
        }
        return HUDCorner(rawValue: raw) ?? HUDCorner.fromCLI(raw) ?? .topLeft
    }

    public static func save(mode: HUDDisplayMode, corner: HUDCorner, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: VulmetDefaults.Keys.hudGlobalMode)
        defaults.set(corner.rawValue, forKey: VulmetDefaults.Keys.hudCorner)
    }
}

/// Configures official upstream Mesa `VK_LAYER_MESA_overlay` environment variables.
/// Zero Metal linkage, covers DX12 (`vkd3d-proton`), DX9-11 (`DXVK`), and native Vulkan;
/// injects nothing (zero overhead) when `mode == .off`.
public enum MesaOverlayHUDBuilder {
    public static let layerName = "VK_LAYER_MESA_overlay"
    public static let manifestFileName = "VkLayer_MESA_overlay.json"

    public static func resolveLayerManifestDirectory(accelVKDir: String?) -> String? {
        guard let accelVKDir, !accelVKDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: accelVKDir, isDirectory: true)
        let explicitDir = root.appendingPathComponent("explicit_layer.d", isDirectory: true)
        if fm.fileExists(atPath: explicitDir.appendingPathComponent(manifestFileName).path) {
            return explicitDir.path
        }
        if fm.fileExists(atPath: root.appendingPathComponent(manifestFileName).path) {
            return root.path
        }
        return nil
    }

    public static func overlayConfigString(mode: HUDDisplayMode, corner: HUDCorner) -> String? {
        let pos = corner.mesaOverlayPosition
        switch mode {
        case .off:
            return nil
        case .compact:
            return "fps=1,frame_timing=1,device=0,format=0,position=\(pos),width=280,height=110,fps_sampling_period=500"
        case .detailed:
            return "fps=1,frame_timing=1,device=1,format=1,submit=1,draw=1,gpu_timing=1,position=\(pos),width=420,height=260,fps_sampling_period=500"
        }
    }

    /// Applies `VK_ADD_LAYER_PATH`, `VK_INSTANCE_LAYERS`, and `VK_LAYER_MESA_OVERLAY_CONFIG`
    /// when `mode != .off`. Returns `true` if overlay env was activated.
    @discardableResult
    public static func applyEnvironment(
        mode: HUDDisplayMode,
        corner: HUDCorner,
        accelVKDir: String?,
        to env: inout [String: String],
        userEnv: [String: String] = [:]
    ) -> Bool {
        guard mode != .off, let configStr = overlayConfigString(mode: mode, corner: corner) else {
            return false
        }

        if let manifestDir = resolveLayerManifestDirectory(accelVKDir: accelVKDir) {
            let existingPath = (userEnv["VK_ADD_LAYER_PATH"] ?? env["VK_ADD_LAYER_PATH"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if existingPath.isEmpty {
                env["VK_ADD_LAYER_PATH"] = manifestDir
            } else {
                let parts = existingPath.split(separator: ":").map(String.init)
                if !parts.contains(manifestDir) {
                    env["VK_ADD_LAYER_PATH"] = "\(manifestDir):\(existingPath)"
                }
            }
        }

        let existingLayers = (userEnv["VK_INSTANCE_LAYERS"] ?? env["VK_INSTANCE_LAYERS"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if existingLayers.isEmpty {
            env["VK_INSTANCE_LAYERS"] = layerName
        } else {
            let parts = existingLayers.split(separator: ":").map(String.init)
            if !parts.contains(layerName) {
                env["VK_INSTANCE_LAYERS"] = "\(existingLayers):\(layerName)"
            }
        }

        let userCustomConfig = userEnv["VK_LAYER_MESA_OVERLAY_CONFIG"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if userCustomConfig.isEmpty {
            env["VK_LAYER_MESA_OVERLAY_CONFIG"] = configStr
        }
        return true
    }
}

public struct AccelVKWSIStatsSample: Equatable, Sendable {
    public let frame: UInt64?
    public let fps: Double
    public let frameTimeMs: Double
    public let width: Int?
    public let height: Int?

    public init(
        frame: UInt64? = nil,
        fps: Double,
        frameTimeMs: Double,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.frame = frame
        self.fps = fps
        self.frameTimeMs = frameTimeMs
        self.width = width
        self.height = height
    }
}

public enum AccelVKWSIStatsParser {
    /// Parses lines emitted by `ACCELVK_WSI_STATS=1`, e.g.:
    /// `radv-wsi-macos: frame=120 fps=144.20 dt_last=6.93ms (1920x1080)`
    /// or `radv-perf-wsi: fps=60.12 ...`
    public static func parse(line: String) -> AccelVKWSIStatsSample? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("fps=") else { return nil }
        guard trimmed.contains("radv-wsi-macos:") || trimmed.contains("radv-perf-wsi:") else {
            return nil
        }

        guard let fps = extractDouble(after: "fps=", in: trimmed), fps >= 0 else {
            return nil
        }
        let dtLast = extractDouble(after: "dt_last=", in: trimmed)
            ?? (fps > 0.01 ? (1000.0 / fps) : 0.0)
        let frame = extractUInt64(after: "frame=", in: trimmed)

        var width: Int? = nil
        var height: Int? = nil
        if let openParen = trimmed.lastIndex(of: "("),
           let closeParen = trimmed.lastIndex(of: ")"),
           openParen < closeParen {
            let inner = String(trimmed[trimmed.index(after: openParen)..<closeParen])
            let dims = inner.split(separator: "x")
            if dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]), w > 0, h > 0 {
                width = w
                height = h
            }
        }

        return AccelVKWSIStatsSample(
            frame: frame,
            fps: fps,
            frameTimeMs: dtLast,
            width: width,
            height: height
        )
    }

    private static func extractDouble(after key: String, in line: String) -> Double? {
        guard let range = line.range(of: key) else { return nil }
        let suffix = line[range.upperBound...]
        var token = ""
        for ch in suffix {
            if ch.isNumber || ch == "." || (token.isEmpty && ch == "-") {
                token.append(ch)
            } else {
                break
            }
        }
        return Double(token)
    }

    private static func extractUInt64(after key: String, in line: String) -> UInt64? {
        guard let range = line.range(of: key) else { return nil }
        let suffix = line[range.upperBound...]
        var token = ""
        for ch in suffix {
            if ch.isNumber {
                token.append(ch)
            } else {
                break
            }
        }
        return UInt64(token)
    }
}

// MARK: - Process Negative Cache & Generation Guards (shared with ContainerProcessMonitor)

/// Process incarnation fingerprint used to safely negative-cache non-Wine host processes.
public struct ProcessIncarnationKey: Hashable, Sendable {
    public let pid: Int32
    public let startTimeSec: Int64
    public let startTimeUsec: Int32
    public let comm: String

    public init(
        pid: Int32,
        startTimeSec: Int64,
        startTimeUsec: Int32,
        comm: String = ""
    ) {
        self.pid = pid
        self.startTimeSec = startTimeSec
        self.startTimeUsec = startTimeUsec
        self.comm = comm
    }

    public var hasValidStartTime: Bool {
        startTimeSec > 0 || startTimeUsec > 0
    }
}

/// Bounded negative cache of confirmed non-Wine host processes keyed by PID + incarnation metadata.
public struct ProcessPIDNegativeCache: Equatable, Sendable {
    public struct Incarnation: Equatable, Sendable {
        public let startTimeSec: Int64
        public let startTimeUsec: Int32
        public let comm: String

        public init(startTimeSec: Int64, startTimeUsec: Int32, comm: String = "") {
            self.startTimeSec = startTimeSec
            self.startTimeUsec = startTimeUsec
            self.comm = comm
        }
    }

    public let maxEntries: Int
    private var entriesByPID: [Int32: Incarnation] = [:]
    private var insertionOrder: [Int32] = []

    public init(maxEntries: Int = 2048) {
        self.maxEntries = max(16, maxEntries)
    }

    public var count: Int { entriesByPID.count }
    public var isEmpty: Bool { entriesByPID.isEmpty }

    public func contains(_ key: ProcessIncarnationKey) -> Bool {
        guard let cached = entriesByPID[key.pid] else { return false }
        return cached.startTimeSec == key.startTimeSec
            && cached.startTimeUsec == key.startTimeUsec
            && cached.comm == key.comm
    }

    public mutating func insert(_ key: ProcessIncarnationKey) {
        guard key.pid > 0, key.hasValidStartTime else { return }
        let incarnation = Incarnation(
            startTimeSec: key.startTimeSec,
            startTimeUsec: key.startTimeUsec,
            comm: key.comm
        )
        if entriesByPID[key.pid] == nil {
            insertionOrder.append(key.pid)
        }
        entriesByPID[key.pid] = incarnation
        enforceCapacity()
    }

    public mutating func remove(pid: Int32) {
        if entriesByPID.removeValue(forKey: pid) != nil {
            insertionOrder.removeAll { $0 == pid }
        }
    }

    public mutating func prune(retaining livePIDs: Set<Int32>) {
        guard !entriesByPID.isEmpty else { return }
        var removedAny = false
        for pid in Array(entriesByPID.keys) where !livePIDs.contains(pid) {
            entriesByPID.removeValue(forKey: pid)
            removedAny = true
        }
        if removedAny {
            insertionOrder.removeAll { entriesByPID[$0] == nil }
        }
    }

    public mutating func removeAll() {
        entriesByPID.removeAll()
        insertionOrder.removeAll()
    }

    private mutating func enforceCapacity() {
        while entriesByPID.count > maxEntries, !insertionOrder.isEmpty {
            let oldest = insertionOrder.removeFirst()
            entriesByPID.removeValue(forKey: oldest)
        }
        if entriesByPID.count > maxEntries {
            let overflow = entriesByPID.count - maxEntries
            for pid in entriesByPID.keys.prefix(overflow) {
                entriesByPID.removeValue(forKey: pid)
            }
        }
    }
}

/// Pure-Swift per-domain monotonic generation tracker that rejects stale out-of-order async completions.
public struct AsyncGenerationTracker<Domain: Hashable & Sendable>: Equatable, Sendable {
    private var generations: [Domain: UInt64] = [:]

    public init() {}

    @discardableResult
    public mutating func begin(_ domain: Domain) -> UInt64 {
        let next = (generations[domain] ?? 0) &+ 1
        let safeNext = next == 0 ? 1 : next
        generations[domain] = safeNext
        return safeNext
    }

    public func isLatest(_ token: UInt64, for domain: Domain) -> Bool {
        generations[domain] == token
    }

    @discardableResult
    public mutating func invalidate(_ domain: Domain) -> UInt64 {
        begin(domain)
    }

    public func currentGeneration(for domain: Domain) -> UInt64 {
        generations[domain] ?? 0
    }
}
