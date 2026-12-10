import Foundation

public struct DesktopAppShortcutInput: Equatable, Sendable {
    public let title: String
    public let wineBinary: String
    public let exePath: String
    public let workingDir: String?
    public let arguments: [String]
    public let preLaunchCommand: String
    public let virtualDesktopResolution: String?
    public let crossoverBottle: String?
    public let environment: [String: String]

    public init(
        title: String,
        wineBinary: String,
        exePath: String,
        workingDir: String? = nil,
        arguments: [String] = [],
        preLaunchCommand: String = "",
        virtualDesktopResolution: String? = nil,
        crossoverBottle: String? = nil,
        environment: [String: String] = [:]
    ) {
        self.title = title
        self.wineBinary = wineBinary
        self.exePath = exePath
        self.workingDir = workingDir
        self.arguments = arguments
        self.preLaunchCommand = preLaunchCommand
        self.virtualDesktopResolution = virtualDesktopResolution
        self.crossoverBottle = crossoverBottle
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
        "DYLD_FALLBACK_LIBRARY_PATH",
        "VK_ICD_FILENAMES",
        "VK_DRIVER_FILES",
        "MESA_SHADER_CACHE_DIR",
        "MESA_SHADER_CACHE_MAX_SIZE",
        "VKD3D_SHADER_CACHE_PATH",
        "DRIRC_CONFIGDIR",
        "VKD3D_CONFIG",
        "DXVK_STATE_CACHE_PATH",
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
        "CX_BOTTLE",
        "CX_BOTTLE_PATH",
        "NO_PROXY",
        "no_proxy",
    ]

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
        for (k, v) in fullEnv where allowed.contains(k) && !k.isEmpty {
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
            "  /usr/bin/osascript -e 'display alert \"Port86 快捷方式错误\" message \"未找到可用的 Wine 引擎可执行文件。请打开 Port86 重新检查 Wine 引擎设置。\" as critical'",
            "  exit 1",
            "fi",
        ]

        for key in input.environment.keys.sorted() {
            guard let value = input.environment[key] else { continue }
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
        if let bottle = input.crossoverBottle?.trimmingCharacters(in: .whitespacesAndNewlines), !bottle.isEmpty {
            wineArgs += ["--bottle", bottle]
        }
        if let vres = input.virtualDesktopResolution?.trimmingCharacters(in: .whitespacesAndNewlines), !vres.isEmpty {
            wineArgs += ["explorer", "/desktop=Port86,\(vres)"]
        }
        wineArgs.append(input.exePath)
        wineArgs.append(contentsOf: input.arguments)

        let argStr = wineArgs.map(shellQuote).joined(separator: " ")
        lines.append("exec \"$WINE_BIN\" \(argStr)")
        return lines.joined(separator: "\n") + "\n"
    }
}
