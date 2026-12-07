import Foundation

public enum HUDDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off
    case minimalFPS
    case topBar
    case fullCard

    public var id: String { rawValue }

    public var nextMode: HUDDisplayMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .off }
        return all[(idx + 1) % all.count]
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
}

public enum HUDOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case inherit
    case off
    case minimalFPS
    case topBar
    case fullCard

    public var id: String { rawValue }

    public func resolved(global: HUDDisplayMode) -> HUDDisplayMode {
        switch self {
        case .inherit: return global
        case .off: return .off
        case .minimalFPS: return .minimalFPS
        case .topBar: return .topBar
        case .fullCard: return .fullCard
        }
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

public struct PerformanceTelemetrySample: Equatable, Sendable {
    public var timestamp: Date
    public var gpuName: String
    public var gpuUtilizationPercent: Double
    public var vramUsedBytes: UInt64
    public var vramTotalBytes: UInt64
    public var gpuTempCelsius: Double?
    public var gpuClockMHz: Int?
    public var gpuPowerWatts: Double?
    public var cpuUtilizationPercent: Double
    public var fps: Double?
    public var frameTimeMs: Double?

    public init(
        timestamp: Date = Date(),
        gpuName: String = "",
        gpuUtilizationPercent: Double = 0,
        vramUsedBytes: UInt64 = 0,
        vramTotalBytes: UInt64 = 0,
        gpuTempCelsius: Double? = nil,
        gpuClockMHz: Int? = nil,
        gpuPowerWatts: Double? = nil,
        cpuUtilizationPercent: Double = 0,
        fps: Double? = nil,
        frameTimeMs: Double? = nil
    ) {
        self.timestamp = timestamp
        self.gpuName = gpuName
        self.gpuUtilizationPercent = gpuUtilizationPercent
        self.vramUsedBytes = vramUsedBytes
        self.vramTotalBytes = vramTotalBytes
        self.gpuTempCelsius = gpuTempCelsius
        self.gpuClockMHz = gpuClockMHz
        self.gpuPowerWatts = gpuPowerWatts
        self.cpuUtilizationPercent = cpuUtilizationPercent
        self.fps = fps
        self.frameTimeMs = frameTimeMs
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
            if dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]) {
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

    private static func extractDouble(after prefix: String, in text: String) -> Double? {
        guard let range = text.range(of: prefix) else { return nil }
        let rest = text[range.upperBound...]
        var num = ""
        for ch in rest {
            if ch.isNumber || ch == "." || (num.isEmpty && ch == "-") {
                num.append(ch)
            } else {
                break
            }
        }
        return Double(num)
    }

    private static func extractUInt64(after prefix: String, in text: String) -> UInt64? {
        guard let range = text.range(of: prefix) else { return nil }
        let rest = text[range.upperBound...]
        var num = ""
        for ch in rest {
            if ch.isNumber {
                num.append(ch)
            } else {
                break
            }
        }
        return UInt64(num)
    }
}
