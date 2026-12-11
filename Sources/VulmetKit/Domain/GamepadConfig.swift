import Foundation

public enum GamepadInputMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case auto
    case sdlOnly = "sdl_only"
    case hidrawPreferred = "hidraw_preferred"
    case xinputCompat = "xinput_compat"

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .auto: return "自动（默认）"
        case .sdlOnly: return "仅 SDL（禁用 hidraw 防双输入）"
        case .hidrawPreferred: return "优先 hidraw 原生直通"
        case .xinputCompat: return "XInput 兼容映射"
        }
    }

    public var labelEN: String {
        switch self {
        case .auto: return "Auto (Default)"
        case .sdlOnly: return "SDL Only (Disable hidraw)"
        case .hidrawPreferred: return "Prefer hidraw"
        case .xinputCompat: return "XInput Compatibility"
        }
    }

    public var descriptionZH: String {
        switch self {
        case .auto:
            return "使用 WineBus 默认策略，同时启用 SDL 并保留 hidraw 支持。"
        case .sdlOnly:
            return "启用 SDL 并禁用 hidraw，避免 DualSense / Switch Pro / Xbox 手柄在部分游戏中触发双输入。"
        case .hidrawPreferred:
            return "关闭 SDL 映射并优先使用 hidraw 原生设备通道，适合内置手柄驱动的游戏。"
        case .xinputCompat:
            return "启用 SDL XInput 控制器映射并禁用 hidraw，统一输出标准 Xbox 布局。"
        }
    }

    public var descriptionEN: String {
        switch self {
        case .auto:
            return "Uses WineBus defaults with SDL enabled and hidraw available."
        case .sdlOnly:
            return "Enables SDL and disables hidraw to prevent double-input issues with DualSense, Switch Pro, or Xbox controllers."
        case .hidrawPreferred:
            return "Disables SDL mapping and prefers direct hidraw passthrough for games with native controller drivers."
        case .xinputCompat:
            return "Enables SDL XInput controller mapping and disables hidraw for consistent Xbox-style button layouts."
        }
    }
}

public struct GamepadRegistrySpec: Equatable, Sendable {
    public static let wineBusKeyPath = #"HKLM\System\CurrentControlSet\Services\WineBus"#
    public static let wineBusSystemRegSection = "[System\\\\CurrentControlSet\\\\Services\\\\WineBus]"

    public let enableSDL: UInt32
    public let disableHidraw: UInt32
    public let mapControllers: UInt32

    public init(enableSDL: UInt32, disableHidraw: UInt32, mapControllers: UInt32) {
        self.enableSDL = enableSDL
        self.disableHidraw = disableHidraw
        self.mapControllers = mapControllers
    }
}

public enum GamepadConfig {
    public static func registrySpec(for mode: GamepadInputMode) -> GamepadRegistrySpec {
        switch mode {
        case .auto:
            return GamepadRegistrySpec(enableSDL: 1, disableHidraw: 0, mapControllers: 1)
        case .sdlOnly:
            return GamepadRegistrySpec(enableSDL: 1, disableHidraw: 1, mapControllers: 1)
        case .hidrawPreferred:
            return GamepadRegistrySpec(enableSDL: 0, disableHidraw: 0, mapControllers: 0)
        case .xinputCompat:
            return GamepadRegistrySpec(enableSDL: 1, disableHidraw: 1, mapControllers: 1)
        }
    }

    public static func regAddCommands(for mode: GamepadInputMode) -> [[String]] {
        let spec = registrySpec(for: mode)
        let key = GamepadRegistrySpec.wineBusKeyPath
        return [
            ["reg", "add", key, "/v", "Enable SDL", "/t", "REG_DWORD", "/d", "\(spec.enableSDL)", "/f"],
            ["reg", "add", key, "/v", "DisableHidraw", "/t", "REG_DWORD", "/d", "\(spec.disableHidraw)", "/f"],
            ["reg", "add", key, "/v", "Map Controllers", "/t", "REG_DWORD", "/d", "\(spec.mapControllers)", "/f"],
        ]
    }

    public static func parseMode(fromSystemReg text: String) -> GamepadInputMode {
        let section = GamepadRegistrySpec.wineBusSystemRegSection
        let enableSDL = parseDWORD(WineRegistryEditor.readRegValue(in: text, section: section, key: "\"Enable SDL\""))
        let disableHidraw = parseDWORD(WineRegistryEditor.readRegValue(in: text, section: section, key: "\"DisableHidraw\""))

        if enableSDL == 0 && (disableHidraw == nil || disableHidraw == 0) {
            return .hidrawPreferred
        }
        if disableHidraw == 1 && (enableSDL == nil || enableSDL == 1) {
            return .sdlOnly
        }
        return .auto
    }

    public static func applyEnvironment(
        mode: GamepadInputMode?,
        sdlGameControllerConfig: String?,
        to env: inout [String: String]
    ) {
        if let rawMapping = sdlGameControllerConfig?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawMapping.isEmpty {
            env["SDL_GAMECONTROLLERCONFIG"] = rawMapping
        }
        guard let mode else { return }
        switch mode {
        case .auto:
            break
        case .sdlOnly:
            if env["SDL_JOYSTICK_HIDAPI"] == nil {
                env["SDL_JOYSTICK_HIDAPI"] = "1"
            }
        case .hidrawPreferred:
            if env["SDL_JOYSTICK_HIDAPI"] == nil {
                env["SDL_JOYSTICK_HIDAPI"] = "0"
            }
        case .xinputCompat:
            if env["SDL_JOYSTICK_HIDAPI"] == nil {
                env["SDL_JOYSTICK_HIDAPI"] = "1"
            }
            if env["SDL_GAMECONTROLLER_USE_BUTTON_LABELS"] == nil {
                env["SDL_GAMECONTROLLER_USE_BUTTON_LABELS"] = "0"
            }
        }
    }

    private static func parseDWORD(_ raw: String?) -> UInt32? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleaned.hasPrefix("dword:") {
            return UInt32(cleaned.dropFirst("dword:".count), radix: 16)
        }
        return UInt32(cleaned)
    }
}
