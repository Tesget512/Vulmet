import Foundation

public struct DesktopAppShortcutInput: Equatable, Sendable {
    public let title: String
    public let wineBinary: String
    public let exePath: String
    public let workingDir: String?
    public let arguments: [String]
    public let preLaunchCommand: String
    public let virtualDesktopResolution: String?
    public let environment: [String: String]

    public init(
        title: String,
        wineBinary: String,
        exePath: String,
        workingDir: String? = nil,
        arguments: [String] = [],
        preLaunchCommand: String = "",
        virtualDesktopResolution: String? = nil,
        environment: [String: String] = [:]
    ) {
        self.title = title
        self.wineBinary = wineBinary
        self.exePath = exePath
        self.workingDir = workingDir
        self.arguments = arguments
        self.preLaunchCommand = preLaunchCommand
        self.virtualDesktopResolution = virtualDesktopResolution
        self.environment = environment
    }
}

/// Generates self-contained macOS `.app` launcher scripts that invoke the resolved Wine binary
/// directly with the configured graphics layer & prefix environment.
public enum DesktopAppShortcutBuilder {
    public static let exportedEnvKeys: Set<String> = [
        "WINEPREFIX",
        "WINEARCH",
        "WINEDLLOVERRIDES",
        "WINEDLLPATH",
        "DYLD_LIBRARY_PATH",
        "DYLD_FALLBACK_LIBRARY_PATH",
        "DYLD_INSERT_LIBRARIES",
        "VK_ICD_FILENAMES",
        "VK_DRIVER_FILES",
        "VK_ADD_LAYER_PATH",
        "VK_INSTANCE_LAYERS",
        "VK_LAYER_MESA_OVERLAY_CONFIG",
        "MANGOHUD",
        "MANGOHUD_CONFIG",
        "MANGOHUD_CONFIGFILE",
        "MESA_SHADER_CACHE_DIR",
        "MESA_SHADER_CACHE_MAX_SIZE",
        "VKD3D_SHADER_CACHE_PATH",
        "DRIRC_CONFIGDIR",
        "VKD3D_CONFIG",
        "DXVK_STATE_CACHE_PATH",
        "DXVK_CONFIG",
        "DXVK_ENABLE_NVAPI",
        "WINE_NVK_HUD",
        "NVK_HUD",
        "WINE_NVK_EXPERIMENTAL",
        "NVK_EXPERIMENTAL",
        "ACCELVK_GPU_INDEX",
        "ACCELVK_WSI_STATS",
        "MTL_HUD_ENABLED",
        "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS",
        "DXVK_HUD",
        "DXVK_FRAME_RATE",
        "DXMT_HUD",
        "WINEESYNC",
        "WINEMSYNC",
        "LC_ALL",
        "LANG",
        "WINEDEBUG",
        "NO_PROXY",
        "no_proxy",
    ]

    /// Strict POSIX/zsh environment variable identifier validation (`^[A-Za-z_][A-Za-z0-9_]*$`).
    public static func isValidEnvironmentVariableKey(_ key: String) -> Bool {
        let scalars = key.unicodeScalars
        guard let first = scalars.first else { return false }
        let firstVal = first.value
        let validStart = (firstVal >= 65 && firstVal <= 90)
            || (firstVal >= 97 && firstVal <= 122)
            || firstVal == 95
        guard validStart else { return false }
        for scalar in scalars.dropFirst() {
            let v = scalar.value
            let validBody = (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || (v >= 48 && v <= 57)
                || v == 95
            if !validBody {
                return false
            }
        }
        return true
    }

    /// Builds an isolated shortcut bundle identifier outside `org.vulmet.app.*`.
    public static func bundleIdentifier(for shortID: String) -> String {
        let cleaned = shortID.lowercased().unicodeScalars.filter { scalar in
            let v = scalar.value
            return (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 45
        }
        let suffix = cleaned.isEmpty ? "item" : String(String.UnicodeScalarView(cleaned))
        return "org.vulmet.shortcut.\(suffix)"
    }

    /// Resolves a non-impersonating shortcut display/bundle title. Never falls back to `"VulmetApp"`.
    public static func resolveBundleTitle(title: String, exePath: String) -> String {
        let cleanTitle = title
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            return cleanTitle
        }

        let normalizedExe = exePath
            .replacingOccurrences(of: "\\", with: "/")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedExe.isEmpty {
            let fileName = (normalizedExe as NSString).lastPathComponent
            let stem = (fileName as NSString).deletingPathExtension
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stem.isEmpty,
               stem != ".",
               stem != "..",
               stem.caseInsensitiveCompare("VulmetApp") != .orderedSame,
               stem.caseInsensitiveCompare("Vulmet") != .orderedSame {
                return stem
            }
        }
        return "Windows App"
    }

    /// Builds the isolated `Info.plist` dictionary for a desktop shortcut `.app` bundle.
    public static func buildInfoPlist(
        shortID: String,
        title: String,
        exePath: String,
        hasCustomIcon: Bool = false
    ) -> [String: Any] {
        let bundleTitle = resolveBundleTitle(title: title, exePath: exePath)
        var plist: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleExecutable": "launcher",
            "CFBundleIdentifier": bundleIdentifier(for: shortID),
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": bundleTitle,
            "CFBundleDisplayName": bundleTitle,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSBackgroundOnly": true,
            "NSHighResolutionCapable": true,
        ]
        if hasCustomIcon {
            plist["CFBundleIconFile"] = "AppIcon"
        }
        return plist
    }

    public static func shellQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public static func selectExportedEnvironment(
        from fullEnv: [String: String],
        userEnvKeys: Set<String> = []
    ) -> [String: String] {
        let allowed = exportedEnvKeys.union(userEnvKeys)
        var out: [String: String] = [:]
        for (k, v) in fullEnv where allowed.contains(k) && isValidEnvironmentVariableKey(k) {
            out[k] = v
        }
        return out
    }

    public static func buildLauncherScript(_ input: DesktopAppShortcutInput) -> String {
        var lines: [String] = [
            "#!/bin/zsh",
            "set -e",
            "export PATH=\"/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}\"",
            "unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY",
            "WINE_BIN=\(shellQuote(input.wineBinary))",
            "if [ ! -x \"$WINE_BIN\" ]; then",
            "  /usr/bin/osascript -e 'display alert \"Vulmet 快捷方式错误\" message \"未找到可用的 Wine 引擎可执行文件。请打开 Vulmet 重新检查 Wine 引擎设置。\" as critical'",
            "  exit 1",
            "fi",
        ]

        for key in input.environment.keys.sorted() {
            guard isValidEnvironmentVariableKey(key), let value = input.environment[key] else { continue }
            lines.append("export \(key)=\(shellQuote(value))")
        }

        if let wd = input.workingDir?.trimmingCharacters(in: .whitespacesAndNewlines), !wd.isEmpty {
            lines.append("if [ -d \(shellQuote(wd)) ]; then cd \(shellQuote(wd)); fi")
        }

        let preCmd = input.preLaunchCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if !preCmd.isEmpty {
            lines.append("/bin/zsh -lc \(shellQuote(preCmd)) || exit $?")
        }

        var wineArgs: [String] = []
        if let vres = input.virtualDesktopResolution?.trimmingCharacters(in: .whitespacesAndNewlines), !vres.isEmpty {
            wineArgs += ["explorer", "/desktop=Vulmet,\(vres)"]
        }
        wineArgs.append(input.exePath)
        wineArgs.append(contentsOf: input.arguments)

        let argStr = wineArgs.map(shellQuote).joined(separator: " ")
        lines.append("exec \"$WINE_BIN\" \(argStr)")
        return lines.joined(separator: "\n") + "\n"
    }
}
