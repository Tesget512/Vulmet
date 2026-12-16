import Foundation

public enum HUDBackend: String, Codable, CaseIterable, Sendable {
    case off, mangohud, mesa
}

public enum MangoHUDPreset: String, Codable, CaseIterable, Sendable {
    case minimal, horizontal, detailed, custom
}

public enum MangoHUDLayout: String, Codable, CaseIterable, Sendable {
    case horizontal, card
}

public enum MangoHUDPosition: String, Codable, CaseIterable, Sendable {
    case topLeft = "top-left"
    case topCenter = "top-center"
    case topRight = "top-right"
    case bottomLeft = "bottom-left"
    case bottomCenter = "bottom-center"
    case bottomRight = "bottom-right"
}

/// Only metrics backed by the Darwin collector. A switch requests a metric; the
/// layer still hides fields that the current accelerator doesn't report.
public enum MangoHUDMetric: String, Codable, CaseIterable, Sendable {
    case fps, frametime
    case gpuStats = "gpu_stats"
    case gpuTemp = "gpu_temp"
    case gpuCoreClock = "gpu_core_clock"
    case gpuPower = "gpu_power"
    case vram
    case gpuMemClock = "gpu_mem_clock"
    case cpuStats = "cpu_stats"
    case ram
    case engineVersion = "engine_version"
    case frameTiming = "frame_timing"

    fileprivate var parents: [Self] {
        guard let parent else { return [] }
        return [parent] + parent.parents
    }

    // MangoHud draws these values inside the parent row, never independently.
    fileprivate var parent: Self? {
        switch self {
        case .gpuTemp, .gpuCoreClock, .gpuPower, .vram: return .gpuStats
        case .gpuMemClock: return .vram
        case .frametime, .engineVersion: return .fps
        default: return nil
        }
    }
}

public struct MangoHUDConfiguration: Codable, Equatable, Sendable {
    public var preset: MangoHUDPreset
    public var metrics: Set<MangoHUDMetric>
    public var layout: MangoHUDLayout = .card
    public var position: MangoHUDPosition = .topLeft
    public var fontSize = 22
    public var opacity = 65
    public var rounding = 10
    public var startHidden = false
    public var showCPUModel = false
    public var toggleHUD = "Shift_R+F12"
    public var extra = ""

    enum CodingKeys: String, CodingKey {
        case preset, metrics, layout, position, fontSize, opacity, rounding, startHidden, showCPUModel, toggleHUD, extra
    }

    public init(preset: MangoHUDPreset = .horizontal) {
        self.preset = preset
        switch preset {
        case .minimal:
            metrics = [.fps]
        case .horizontal:
            layout = .horizontal
            position = .topCenter
            fontSize = 20
            metrics = [.fps, .frametime, .gpuStats, .gpuTemp, .gpuPower, .cpuStats, .ram, .frameTiming]
        case .detailed:
            metrics = Set(MangoHUDMetric.allCases)
        case .custom:
            metrics = [.fps, .frametime, .frameTiming, .gpuStats, .cpuStats]
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPreset = try c.decodeIfPresent(MangoHUDPreset.self, forKey: .preset) ?? .horizontal
        let defaults = MangoHUDConfiguration(preset: decodedPreset)
        preset = decodedPreset
        metrics = try c.decodeIfPresent(Set<MangoHUDMetric>.self, forKey: .metrics) ?? defaults.metrics
        layout = try c.decodeIfPresent(MangoHUDLayout.self, forKey: .layout) ?? defaults.layout
        position = try c.decodeIfPresent(MangoHUDPosition.self, forKey: .position) ?? defaults.position
        fontSize = try c.decodeIfPresent(Int.self, forKey: .fontSize) ?? defaults.fontSize
        opacity = try c.decodeIfPresent(Int.self, forKey: .opacity) ?? defaults.opacity
        rounding = try c.decodeIfPresent(Int.self, forKey: .rounding) ?? defaults.rounding
        startHidden = try c.decodeIfPresent(Bool.self, forKey: .startHidden) ?? defaults.startHidden
        showCPUModel = try c.decodeIfPresent(Bool.self, forKey: .showCPUModel) ?? false
        toggleHUD = try c.decodeIfPresent(String.self, forKey: .toggleHUD) ?? defaults.toggleHUD
        extra = try c.decodeIfPresent(String.self, forKey: .extra) ?? defaults.extra
    }

    public var effectiveMetrics: Set<MangoHUDMetric> {
        metrics.reduce(into: metrics) { $0.formUnion($1.parents) }
    }

    public mutating func setMetric(_ metric: MangoHUDMetric, enabled: Bool) {
        preset = .custom
        if enabled {
            metrics.insert(metric)
            metrics = effectiveMetrics
        } else {
            metrics = metrics.filter { $0 != metric && !$0.parents.contains(metric) }
        }
    }

    /// The layer enables several rows by default, so absent switches must be
    /// explicit zeros. Declaration order (not Set order) fixes row order and
    /// integer hundredths avoid locale-dependent decimal separators.
    private func serializedFields(forceHidden: Bool, splitExtraLines: Bool) -> [String] {
        let enabled = effectiveMetrics
        let percent = min(100, max(0, opacity))
        let alpha = "\(percent / 100).\(percent / 10 % 10)\(percent % 10)"
        let bar = layout == .horizontal
        let hide = forceHidden || startHidden
        var fields = [
            "legacy_layout=0", "horizontal=\(bar ? 1 : 0)", "position=\(position.rawValue)",
            "font_size=\(min(48, max(12, fontSize)))", "background_alpha=\(alpha)",
            "round_corners=\(min(24, max(0, rounding)))", "no_display=\(hide ? 1 : 0)",
            "hide_engine_names=0", "engine_short_names=0",
            "fps_only=\(enabled == [.fps] ? 1 : 0)",
        ]
        fields += MangoHUDMetric.allCases.map { "\($0.rawValue)=\(enabled.contains($0) ? 1 : 0)" }
        // Default to concise "CPU" label unless full processor model name is explicitly enabled.
        if !showCPUModel {
            fields.append("cpu_text=CPU")
        }
        let key = toggleHUD.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, key.rangeOfCharacter(from: CharacterSet(charactersIn: ",:;=\n\r\0")) == nil {
            fields.append("toggle_hud=\(key)")
        }
        // Keep raw MangoHud escapes intact; the layer owns its option grammar.
        let raw = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty, !raw.contains("\0") {
            if splitExtraLines {
                let extras = raw
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .components(separatedBy: CharacterSet(charactersIn: ",\n"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                fields.append(contentsOf: extras)
            } else {
                fields.append(raw)
            }
        }
        return fields
    }

    public var configString: String {
        serializedFields(forceHidden: false, splitExtraLines: false).joined(separator: ",")
    }

    /// Newline-separated `MangoHud.conf` content for live `MANGOHUD_CONFIGFILE` hot-reload.
    public func configFileContent(forceHidden: Bool = false) -> String {
        serializedFields(forceHidden: forceHidden, splitExtraLines: true).joined(separator: "\n") + "\n"
    }
}
