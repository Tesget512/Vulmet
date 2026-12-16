import Foundation

public enum WineSyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case msync
    case esync
    case none

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .auto: return "自动（推荐）"
        case .msync: return "MSync"
        case .esync: return "ESync"
        case .none: return "关闭"
        }
    }

    public var labelEN: String {
        switch self {
        case .auto: return "Auto (Recommended)"
        case .msync: return "MSync"
        case .esync: return "ESync"
        case .none: return "None"
        }
    }

    public var descriptionZH: String {
        switch self {
        case .auto: return "AccelVK 默认自动启用 WINEMSYNC=1（不支持 MSync 的引擎自动降级 ESync），并为 Electron/Chromium 抑制 MSync 防止 Mojo IPC 死锁。"
        case .msync: return "强制开启 WINEMSYNC=1（macOS Mach 信号量同步，多数 3D 游戏帧时间更低）。"
        case .esync: return "强制开启 WINEESYNC=1（eventfd 同步，适合部分 MSync 异常的老程序）。"
        case .none: return "关闭 MSync 与 ESync，使用标准 wineserver 同步以换取最高兼容性。"
        }
    }

    public var descriptionEN: String {
        switch self {
        case .auto: return "Enables WINEMSYNC=1 by default on AccelVK (downgrades to ESync if unsupported) while suppressing MSync for Electron/Chromium apps."
        case .msync: return "Forces WINEMSYNC=1 (macOS Mach semaphore sync for lower overhead in 3D games)."
        case .esync: return "Forces WINEESYNC=1 (eventfd sync, useful when MSync causes issues)."
        case .none: return "Disables both MSync and ESync for maximum compatibility."
        }
    }

    public static func apply(
        mode: WineSyncMode,
        legacyMSync: Bool,
        legacyESync: Bool,
        isElectronOrChromium: Bool,
        defaultAutoMSync: Bool = false,
        to env: inout [String: String]
    ) {
        switch mode {
        case .auto:
            // Electron/Chromium always suppresses automatic msync to prevent Mojo IPC stalls.
            if isElectronOrChromium {
                env.removeValue(forKey: "WINEMSYNC")
                if legacyESync {
                    env["WINEESYNC"] = "1"
                }
            } else if legacyESync && !legacyMSync {
                env["WINEESYNC"] = "1"
                env.removeValue(forKey: "WINEMSYNC")
            } else if legacyMSync || defaultAutoMSync {
                env["WINEMSYNC"] = "1"
                env.removeValue(forKey: "WINEESYNC")
            }
        case .msync:
            env["WINEMSYNC"] = "1"
            env.removeValue(forKey: "WINEESYNC")
        case .esync:
            env["WINEESYNC"] = "1"
            env.removeValue(forKey: "WINEMSYNC")
        case .none:
            env.removeValue(forKey: "WINEMSYNC")
            env.removeValue(forKey: "WINEESYNC")
        }
    }
}

public enum VirtualDesktopPreset: String, CaseIterable, Identifiable, Sendable {
    case hd720 = "1280x720"
    case hd900 = "1600x900"
    case fhd1080 = "1920x1080"
    case qhd1440 = "2560x1440"
    case custom = "custom"

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .hd720: return "1280×720"
        case .hd900: return "1600×900"
        case .fhd1080: return "1920×1080"
        case .qhd1440: return "2560×1440"
        case .custom: return "自定义"
        }
    }

    public var labelEN: String {
        switch self {
        case .hd720: return "1280×720"
        case .hd900: return "1600×900"
        case .fhd1080: return "1920×1080"
        case .qhd1440: return "2560×1440"
        case .custom: return "Custom"
        }
    }

    public static func matching(resolution: String) -> VirtualDesktopPreset {
        let normalized = resolution
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "×", with: "x")
        switch normalized {
        case "1280x720": return .hd720
        case "1600x900": return .hd900
        case "1920x1080": return .fhd1080
        case "2560x1440": return .qhd1440
        default: return .custom
        }
    }
}

public enum FrameRateCapPreset: Int, CaseIterable, Identifiable, Sendable {
    case unlimited = 0
    case fps30 = 30
    case fps60 = 60
    case fps90 = 90
    case fps120 = 120
    case fps144 = 144

    public var id: Int { rawValue }

    public func label(isChinese: Bool) -> String {
        if self == .unlimited {
            return isChinese ? "不限" : "Unlimited"
        }
        return "\(rawValue) FPS"
    }
}

public struct EffectiveLaunchEnvEntry: Equatable, Identifiable, Sendable {
    public let key: String
    public let value: String
    public var id: String { key }

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct EffectiveLaunchCommandPreview: Equatable, Sendable {
    public let workingDirectory: String?
    public let preLaunchCommand: String?
    public let environmentEntries: [EffectiveLaunchEnvEntry]
    public let executablePath: String
    public let arguments: [String]
    public let copyableShellPreview: String

    public init(
        workingDirectory: String?,
        preLaunchCommand: String?,
        environmentEntries: [EffectiveLaunchEnvEntry],
        executablePath: String,
        arguments: [String],
        copyableShellPreview: String
    ) {
        self.workingDirectory = workingDirectory
        self.preLaunchCommand = preLaunchCommand
        self.environmentEntries = environmentEntries
        self.executablePath = executablePath
        self.arguments = arguments
        self.copyableShellPreview = copyableShellPreview
    }
}

public enum LaunchCommandPreviewBuilder {
    private static let priorityEnvOrder: [String] = [
        "WINEPREFIX",
        "WINEARCH",
        "LANG",
        "LC_ALL",
        "WINEMSYNC",
        "WINEESYNC",
        "WINEDLLOVERRIDES",
        "VK_ICD_FILENAMES",
        "VK_DRIVER_FILES",
        "VK_ADD_LAYER_PATH",
        "VK_INSTANCE_LAYERS",
        "VK_LAYER_MESA_OVERLAY_CONFIG",
        "MANGOHUD",
        "MANGOHUD_CONFIG",
        "MANGOHUD_CONFIGFILE",
        "FSR4_UPGRADE",
        "FSR4_MODEL",
        "MLFG_UPGRADE",
        "PROTON_FSR4_INDICATOR",
        "VULMET_FSR4_PREFER_FFX_240",
        "VULMET_AMDXCFFX64_PATH",
        "MESA_SHADER_CACHE_DIR",
        "MESA_SHADER_CACHE_MAX_SIZE",
        "VKD3D_SHADER_CACHE_PATH",
        "VKD3D_CONFIG",
        "DRIRC_CONFIGDIR",
        "DXVK_FRAME_RATE",
        "DXVK_HUD",
        "DXMT_HUD",
        "MTL_HUD_ENABLED",
        "ACCELVK_WSI_STATS",
        "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS",
        "WINE_D3D_CONFIG",
        "WINEDEBUG",
        "WINEDLLPATH",
        "DYLD_FALLBACK_LIBRARY_PATH",
        "ELECTRON_NO_ATTACH_CONSOLE",
        "STEAM_FORCE_DESKTOPUI_SCALING",
        "SDL_GAMECONTROLLERCONFIG",
        "SDL_JOYSTICK_HIDAPI",
        "SDL_GAMECONTROLLER_USE_BUTTON_LABELS",
        "NO_PROXY",
        "no_proxy",
    ]

    private static let interestingEnvKeys: Set<String> = Set(priorityEnvOrder)

    public static func shellQuote(_ raw: String) -> String {
        if raw.isEmpty { return "''" }
        let safeChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:=,+@")
        if raw.unicodeScalars.allSatisfy({ safeChars.contains($0) }) {
            return raw
        }
        return "'" + raw.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func build(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        userEnvKeys: Set<String> = [],
        workingDirectory: String? = nil,
        preLaunchCommand: String? = nil
    ) -> EffectiveLaunchCommandPreview {
        let relevantKeys = environment.keys.filter { key in
            interestingEnvKeys.contains(key) || userEnvKeys.contains(key)
        }

        let orderedKeys = relevantKeys.sorted { lhs, rhs in
            let li = priorityEnvOrder.firstIndex(of: lhs)
            let ri = priorityEnvOrder.firstIndex(of: rhs)
            switch (li, ri) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs < rhs
            }
        }

        let entries = orderedKeys.compactMap { key -> EffectiveLaunchEnvEntry? in
            guard let value = environment[key] else { return nil }
            return EffectiveLaunchEnvEntry(key: key, value: value)
        }

        var lines: [String] = []
        let trimmedCwd = workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedCwd, !trimmedCwd.isEmpty {
            lines.append("cd \(shellQuote(trimmedCwd))")
        }
        let trimmedPre = preLaunchCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedPre, !trimmedPre.isEmpty {
            lines.append("# Pre-launch hook")
            lines.append(trimmedPre)
        }

        var commandBlock: [String] = []
        for entry in entries {
            commandBlock.append("  \(entry.key)=\(shellQuote(entry.value)) \\")
        }
        let quotedParts = ([executablePath] + arguments).map(shellQuote)
        if commandBlock.isEmpty {
            lines.append(quotedParts.joined(separator: " "))
        } else {
            lines.append("env \\")
            lines.append(contentsOf: commandBlock)
            lines.append("  " + quotedParts.joined(separator: " "))
        }

        return EffectiveLaunchCommandPreview(
            workingDirectory: trimmedCwd?.isEmpty == false ? trimmedCwd : nil,
            preLaunchCommand: trimmedPre?.isEmpty == false ? trimmedPre : nil,
            environmentEntries: entries,
            executablePath: executablePath,
            arguments: arguments,
            copyableShellPreview: lines.joined(separator: "\n")
        )
    }
}
