import Foundation

public struct WineDirectLaunchInput: Equatable, Sendable {
    public let backend: GraphicsBackendKind
    public let wineRoot: String
    public let frameworksDir: String?
    public let prefixPath: String
    public let accelVKDir: String?
    public let vkd3dCacheDir: String?
    public let mesaShaderCacheDir: String?
    public let mesaShaderCacheMaxSize: String?
    public let d3dMetalRuntimeDir: String?
    public let locale: String
    public let userDLLOverrides: [String: String]
    public let userEnv: [String: String]
    public let baseEnv: [String: String]
    public let hudSettings: HUDLaunchSettings?
    public let hudEnabled: Bool
    public let hudMode: HUDDisplayMode
    public let hudCorner: HUDCorner
    public let metalHUDEnabled: Bool
    public let extraWineDLLPaths: [String]
    public let syncMode: WineSyncMode
    public let msync: Bool
    public let esync: Bool
    public let dxvkDisableMetalArgBuffers: Bool
    public let dxvkHud: String
    public let dxvkFrameRate: Int
    public let dxmtHud: Bool
    public let isElectronOrChromium: Bool
    public let deferAccelVKBaseOverridesToRegistry: Bool?
    public let appLocalProxyOverrides: [String: String]
    public let workingDir: String?
    public let engineCapabilities: WineEngineCapabilities?
    public let gamepadMode: GamepadInputMode?
    public let sdlGameControllerConfig: String
    public let systemProxy: SystemProxyConfiguration?
    public let emulateTiledResources: Bool
    public let amdShimDir: String?
    public let macDrvInputShimPath: String?
    public let nvkProviderDir: String?
    public let nvkSupportsD3D12: Bool
    public let nvkSupportsDLSS: Bool
    public let nvkNativeHUDEnabled: Bool
    public let nvkDLSSEnabled: Bool
    public let nvkMacDrvInputShimEnabled: Bool

    public init(
        backend: GraphicsBackendKind,
        wineRoot: String,
        frameworksDir: String? = nil,
        prefixPath: String,
        accelVKDir: String? = nil,
        vkd3dCacheDir: String? = nil,
        mesaShaderCacheDir: String? = nil,
        mesaShaderCacheMaxSize: String? = nil,
        d3dMetalRuntimeDir: String? = nil,
        locale: String = "zh_CN.UTF-8",
        userDLLOverrides: [String: String] = [:],
        userEnv: [String: String] = [:],
        baseEnv: [String: String] = [:],
        hudSettings: HUDLaunchSettings? = nil,
        hudEnabled: Bool = false,
        hudMode: HUDDisplayMode = .off,
        hudCorner: HUDCorner = .topLeft,
        metalHUDEnabled: Bool = false,
        extraWineDLLPaths: [String] = [],
        syncMode: WineSyncMode = .auto,
        msync: Bool = false,
        esync: Bool = false,
        dxvkDisableMetalArgBuffers: Bool = true,
        dxvkHud: String = "",
        dxvkFrameRate: Int = 0,
        dxmtHud: Bool = false,
        isElectronOrChromium: Bool = false,
        deferAccelVKBaseOverridesToRegistry: Bool? = nil,
        appLocalProxyOverrides: [String: String] = [:],
        workingDir: String? = nil,
        engineCapabilities: WineEngineCapabilities? = nil,
        gamepadMode: GamepadInputMode? = nil,
        sdlGameControllerConfig: String = "",
        systemProxy: SystemProxyConfiguration? = nil,
        emulateTiledResources: Bool = false,
        amdShimDir: String? = nil,
        macDrvInputShimPath: String? = nil,
        nvkProviderDir: String? = nil,
        nvkSupportsD3D12: Bool = false,
        nvkSupportsDLSS: Bool = false,
        nvkNativeHUDEnabled: Bool = false,
        nvkDLSSEnabled: Bool = false,
        nvkMacDrvInputShimEnabled: Bool = true
    ) {
        self.backend = backend
        self.wineRoot = wineRoot
        self.frameworksDir = frameworksDir
        self.prefixPath = prefixPath
        self.accelVKDir = accelVKDir
        self.vkd3dCacheDir = vkd3dCacheDir
        self.mesaShaderCacheDir = mesaShaderCacheDir
        self.mesaShaderCacheMaxSize = mesaShaderCacheMaxSize
        self.d3dMetalRuntimeDir = d3dMetalRuntimeDir
        self.locale = locale
        self.userDLLOverrides = userDLLOverrides
        self.userEnv = userEnv
        self.baseEnv = baseEnv
        self.hudSettings = hudSettings
        self.hudEnabled = hudEnabled
        self.hudMode = hudMode
        self.hudCorner = hudCorner
        self.metalHUDEnabled = metalHUDEnabled
        self.extraWineDLLPaths = extraWineDLLPaths
        self.syncMode = syncMode
        self.msync = msync
        self.esync = esync
        self.dxvkDisableMetalArgBuffers = dxvkDisableMetalArgBuffers
        self.dxvkHud = dxvkHud
        self.dxvkFrameRate = dxvkFrameRate
        self.dxmtHud = dxmtHud
        self.isElectronOrChromium = isElectronOrChromium
        self.deferAccelVKBaseOverridesToRegistry = deferAccelVKBaseOverridesToRegistry
        self.appLocalProxyOverrides = appLocalProxyOverrides
        self.workingDir = workingDir
        self.engineCapabilities = engineCapabilities
        self.gamepadMode = gamepadMode
        self.sdlGameControllerConfig = sdlGameControllerConfig
        self.systemProxy = systemProxy
        self.emulateTiledResources = emulateTiledResources
        self.amdShimDir = amdShimDir
        self.macDrvInputShimPath = macDrvInputShimPath
        self.nvkProviderDir = nvkProviderDir
        self.nvkSupportsD3D12 = nvkSupportsD3D12
        self.nvkSupportsDLSS = nvkSupportsDLSS
        self.nvkNativeHUDEnabled = nvkNativeHUDEnabled
        self.nvkDLSSEnabled = nvkDLSSEnabled
        self.nvkMacDrvInputShimEnabled = nvkMacDrvInputShimEnabled
    }
}

/// Persists per-container opt-in AccelVK `vkd3d-proton` settings in `.vulmet-prefix.json`.
public enum ContainerAccelVKPolicy {
    public static let emulateTiledResourcesMetadataKey = "accelvk_emulate_tiled_resources"
    public static let defaultEmulateTiledResources = false

    public static func resolveEmulateTiledResources(metadata: [String: Any]) -> Bool {
        if let flag = metadata[emulateTiledResourcesMetadataKey] as? Bool {
            return flag
        }
        if let num = metadata[emulateTiledResourcesMetadataKey] as? NSNumber {
            return num.boolValue
        }
        return defaultEmulateTiledResources
    }

    public static func readEmulateTiledResources(prefixPath: String) -> Bool {
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let meta = WineFontManager.readPrefixMetadata(root: root)
        return resolveEmulateTiledResources(metadata: meta)
    }

    public static func saveEmulateTiledResources(_ enabled: Bool, prefixPath: String) {
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        WineFontManager.updatePrefixMetadata(
            root: root,
            fields: [emulateTiledResourcesMetadataKey: enabled]
        )
    }
}

/// Persists optional container-level macOS Metal HUD (`MTL_HUD_ENABLED=1`) preference in `.vulmet-prefix.json`
/// for Metal-backed fallback backends (`d3dmetal`, `dxmt`, `dxvk`, `wine`).
/// Old prefix metadata without this key decodes safely to `false`.
public enum ContainerMetalHUDPolicy {
    public static let metalHUDMetadataKey = "metal_hud_enabled"
    public static let defaultMetalHUDEnabled = false

    public static func resolveMetalHUDEnabled(metadata: [String: Any]) -> Bool {
        if let flag = metadata[metalHUDMetadataKey] as? Bool { return flag }
        if let num = metadata[metalHUDMetadataKey] as? NSNumber { return num.boolValue }
        return defaultMetalHUDEnabled
    }

    public static func readMetalHUDEnabled(prefixPath: String) -> Bool {
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        return resolveMetalHUDEnabled(metadata: WineFontManager.readPrefixMetadata(root: root))
    }

    public static func saveMetalHUDEnabled(_ enabled: Bool, prefixPath: String) {
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        WineFontManager.updatePrefixMetadata(
            root: root,
            fields: [metalHUDMetadataKey: enabled]
        )
    }
}

public struct AppLocalProxyDiscoveryItem: Equatable, Sendable {
    public let stem: String
    public let mode: String
    public let dllPath: String
    public let directoryPath: String
    public let depth: Int
    public let modHints: [String]

    public init(
        stem: String,
        mode: String = "n,b",
        dllPath: String,
        directoryPath: String,
        depth: Int,
        modHints: [String] = []
    ) {
        self.stem = stem
        self.mode = mode
        self.dllPath = dllPath
        self.directoryPath = directoryPath
        self.depth = depth
        self.modHints = modHints
    }
}

public struct AppLocalProxyDiscoveryResult: Equatable, Sendable {
    public let overrides: [String: String]
    public let items: [AppLocalProxyDiscoveryItem]
    public let modHints: [String]
    public let scannedDirectories: [String]

    public init(
        overrides: [String: String] = [:],
        items: [AppLocalProxyDiscoveryItem] = [],
        modHints: [String] = [],
        scannedDirectories: [String] = []
    ) {
        self.overrides = overrides
        self.items = items
        self.modHints = modHints
        self.scannedDirectories = scannedDirectories
    }
}

public enum WineLaunchEnvironment {
    /// Default Mesa shader cache cap (prevents AAA titles from exhausting Mesa's 1G default and
    /// triggering repeated shader eviction/recompilation). Follows Mesa upstream default multi-file mode.
    public static let defaultMesaShaderCacheMaxSize: String = "12G"

    /// Opt-in vkd3d-proton config flags for AccelVK (macOS AMDRadeonX6000.kext has no hardware
    /// sparse/PRT support: decouple FL 12_0/12_1 cleanly without enabling tiled-resource emulation
    /// globally; titles requiring committed reserved-resource fallback opt in via `emulate_tiled_resources`).
    /// Native DXR stays enabled by default; legacy D3DMetal-x86 switches are never mapped to `nodxr`.
    public static let defaultAccelVKVKD3DConfig: String = "allow_fl_without_sparse"

    /// Parses a comma-separated `VKD3D_CONFIG` string into unique ordered tokens (case-insensitive dedup).
    public static func parseVKD3DConfigTokens(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        var out: [String] = []
        var seen = Set<String>()
        for piece in raw.split(separator: ",") {
            let tok = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tok.isEmpty else { continue }
            let low = tok.lowercased()
            if seen.insert(low).inserted {
                out.append(tok)
            }
        }
        return out
    }

    /// Resolves the effective `VKD3D_CONFIG` value for AccelVK by combining base/default tokens,
    /// user overrides, and optional opt-in `emulate_tiled_resources` without duplicating tokens
    /// and without ever injecting `nodxr`. An explicit empty `userConfig == ""` opts out cleanly.
    public static func resolveAccelVKVKD3DConfig(
        emulateTiledResources: Bool,
        baseConfig: String?,
        userConfig: String?
    ) -> String {
        if let userConfig {
            let trimmed = userConfig.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return ""
            }
            var tokens = parseVKD3DConfigTokens(trimmed)
            let lowerSet = Set(tokens.map { $0.lowercased() })
            if emulateTiledResources && !lowerSet.contains("emulate_tiled_resources") {
                tokens.append("emulate_tiled_resources")
            }
            return tokens.joined(separator: ",")
        }

        let baseTokens = parseVKD3DConfigTokens(baseConfig)
        var tokens = baseTokens.isEmpty ? parseVKD3DConfigTokens(defaultAccelVKVKD3DConfig) : baseTokens

        if emulateTiledResources && !tokens.contains(where: { $0.caseInsensitiveCompare("emulate_tiled_resources") == .orderedSame }) {
            tokens.append("emulate_tiled_resources")
        }

        return tokens.joined(separator: ",")
    }

    /// Standard Windows non-KnownDLL proxy DLL stems commonly shipped next to an app executable
    /// (UnityDoorstop/BepInEx/MelonLoader/UE4SS/ASI loaders, localization hooks, input/audio/legacy DX wrappers).
    /// Deliberately excludes Wine KnownDLLs and D3D9-D3D12 graphics backend DLLs.
    public static let appLocalProxyDLLStems: [String] = [
        "winmm", "version", "dinput8", "winhttp", "dsound", "msimg32", "dbghelp",
        "dwmapi", "iphlpapi", "dinput",
        "xinput1_1", "xinput1_2", "xinput1_3", "xinput1_4", "xinput9_1_0",
        "wsock32", "binkw32", "bink2w64", "vorbisfile",
        "uxtheme", "wtsapi32", "hid", "msacm32", "dplayx", "xlive",
        "d3d8", "ddraw",
    ]

    private static let skippedProxyScanExecutables: Set<String> = [
        "steam.exe",
        "steamwebhelper.exe",
        "explorer.exe",
        "msiexec.exe",
        "winecfg.exe",
        "regedit.exe",
        "cmd.exe",
        "powershell.exe",
        "conhost.exe",
        "rundll32.exe",
        "regsvr32.exe",
        "wineboot.exe",
        "unins000.exe",
        "uninstall.exe",
    ]

    private static let skippedNestedScanDirectoryNames: Set<String> = [
        "bepinex", "melonloader", "monobleedingedge", "il2cpp_data",
        "streamingassets", "managed", "plugins", "patchers",
        "translation", "translations", "save", "saves", "saved",
        "screenshot", "screenshots", "logs", "log", "cache", "caches",
        "temp", "tmp", "locales", "locale", "resources", "assets",
        "content", "movies", "movie", "video", "videos", "audio",
        "sound", "sounds", "music", "textures", "texture", "shaders",
        "shader", "dlc", "redist", "_commonredist", "commonredist",
        "directx", "vcredist", "dotnet", "support", "crashpad", "crashreporter", "crashhandler", "__macosx",
        "node_modules", ".git",
    ]

    private static let conventionalBinarySubdirNames: Set<String> = [
        "bin", "binaries", "win64", "win32", "x64", "x86", "x86_64", "amd64", "release", "shipping",
    ]

    private static let maxNestedProxyScanDepth = 3
    private static let maxNestedProxyScanDirectories = 64

    private static let wineBuiltinDLLSignature = Data("Wine builtin DLL".utf8)
    private static let winePlaceholderDLLSignature = Data("Wine placeholder DLL".utf8)

    /// Builtin overrides forced by default in `.wine` mode to guarantee deployed DXVK/vkd3d/D3DMetal
    /// DLLs in a shared prefix can never hijack WineD3D or Electron software rendering.
    public static let wineModeDefaultOverrides: [(dll: String, mode: String)] = [
        ("d3d12", "b"),
        ("d3d12core", "b"),
        ("dxgi", "b"),
        ("d3d11", "b"),
        ("d3d10", "b"),
        ("d3d10_1", "b"),
        ("d3d10core", "b"),
        ("d3d9", "b"),
        ("d3d8", "b"),
        ("winevulkan", ""),
    ]

    /// Native overrides forced by default in `.accelvk` mode so Wine loads vkd3d-proton & DXVK.
    public static let accelVKModeDefaultOverrides: [(dll: String, mode: String)] = [
        ("d3d12", "n"),
        ("d3d12core", "n"),
        ("dxgi", "n"),
        ("d3d11", "n"),
        ("d3d10core", "n"),
        ("d3d9", "n"),
    ]

    /// Base graphics DLL overrides persisted to `HKCU\Software\Wine\DllOverrides` by `deployAccelVKToPrefix`.
    /// Storing these in the prefix registry allows per-executable
    /// `HKCU\Software\Wine\AppDefaults\<exe>\DllOverrides` (e.g. `steamwebhelper.exe`) to win naturally.
    public static let accelVKRegistryBaseOverrides: [(dll: String, mode: String)] = [
        ("d3d12", "native,builtin"),
        ("d3d12core", "native,builtin"),
        ("dxgi", "native,builtin"),
        ("d3d11", "native,builtin"),
        ("d3d10core", "native,builtin"),
        ("d3d9", "native,builtin"),
    ]

    public static let d3dMetalModeDefaultOverrides: [(dll: String, mode: String)] = [
        ("d3d12", "n"),
        ("d3d12core", "n"),
        ("dxgi", "n"),
        ("d3d11", "n"),
        ("d3d10", "n"),
        ("d3d10_1", "n"),
        ("d3d10core", "n"),
        ("d3d9", "b"),
        ("d3d8", "b"),
    ]

    /// Detects `<accelVKDir>/drirc.d/00-radv-defaults.conf` inside an AccelVK package and returns the
    /// unquoted `drirc.d` directory path suitable for `DRIRC_CONFIGDIR`, or `nil` if absent.
    public static func resolveAccelVKDrircConfigDir(accelVKDir: String?) -> String? {
        guard let rawDir = accelVKDir?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDir.isEmpty else {
            return nil
        }
        let baseURL = URL(fileURLWithPath: rawDir, isDirectory: true).standardizedFileURL
        let drircDir = baseURL.appendingPathComponent("drirc.d", isDirectory: true)
        let defaultsConf = drircDir.appendingPathComponent("00-radv-defaults.conf", isDirectory: false)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: defaultsConf.path, isDirectory: &isDir),
              !isDir.boolValue else {
            return nil
        }
        return drircDir.path
    }

    private static func injectDefaultEnvIfUnset(
        key: String,
        value: String,
        into env: inout [String: String],
        userEnv: [String: String]
    ) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !trimmed.isEmpty else { return }
        if userEnv[key] != nil { return }
        if let existing = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            return
        }
        env[key] = trimmed
    }

    /// Resolves a Windows drive path (e.g. `C:\VulmetApps\App\app.exe`) or POSIX path to a host path
    /// using `<prefixPath>/dosdevices/<drive>:` (with `drive_c` fallback for `C:`).
    public static func resolveWindowsPath(_ rawPath: String, prefixPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL.path
        }

        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        let chars = Array(normalized)
        guard chars.count >= 2,
              chars[0].isASCII, chars[0].isLetter,
              chars[1] == ":",
              chars.count == 2 || chars[2] == "/" else {
            return nil
        }

        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty else { return nil }

        let driveLetter = String(chars[0]).lowercased()
        let relPath = String(normalized.dropFirst(2).drop(while: { $0 == "/" }))
        let fm = FileManager.default
        let prefixURL = URL(fileURLWithPath: trimmedPrefix, isDirectory: true).standardizedFileURL
        let dosDeviceURL = prefixURL.appendingPathComponent("dosdevices/\(driveLetter):", isDirectory: true)

        let baseURL: URL
        if let linkDest = try? fm.destinationOfSymbolicLink(atPath: dosDeviceURL.path) {
            if linkDest.hasPrefix("/") {
                baseURL = URL(fileURLWithPath: linkDest, isDirectory: true).standardizedFileURL
            } else {
                baseURL = URL(
                    fileURLWithPath: linkDest,
                    relativeTo: dosDeviceURL.deletingLastPathComponent()
                ).standardizedFileURL
            }
        } else {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dosDeviceURL.path, isDirectory: &isDir), isDir.boolValue {
                baseURL = dosDeviceURL.standardizedFileURL
            } else if driveLetter == "c" {
                baseURL = prefixURL.appendingPathComponent("drive_c", isDirectory: true).standardizedFileURL
            } else {
                return nil
            }
        }

        var resolved = baseURL
        for component in relPath.split(separator: "/").map(String.init) where !component.isEmpty && component != "." {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    /// Normalizes a Wine DLL override name for deduplication / conflict checks:
    /// strips whitespace, lowercases, drops a leading `*` wildcard prefix, and strips `.dll`.
    public static func normalizeDLLOverrideKey(_ raw: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasPrefix("*") {
            key.removeFirst()
            key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if key.hasSuffix(".dll") {
            key = String(key.dropLast(4))
        }
        return key
    }

    /// Resolves a launch working directory while preserving logical symlink paths inside the prefix
    /// (e.g. `<prefix>/drive_c/VulmetApps/<Game>` instead of dereferencing out to `/Volumes/...`),
    /// so Wine's `GetCurrentDirectoryW()` stays on `C:` alongside `GetModuleFileNameW(NULL)`.
    /// If an ancestor `workingDir` lacks mod-loader files while the nested `exeDir` hosts a
    /// UnityDoorstop / BepInEx / MelonLoader / UE4SS root, prefers `exeDir` so relative mod configs load.
    public static func resolveLaunchWorkingDirectory(
        workingDir: String?,
        exePath: String,
        prefixPath: String
    ) -> String? {
        let fm = FileManager.default
        let existingDir: (String?) -> String? = { rawPath in
            guard let rawPath, !rawPath.isEmpty else { return nil }
            let logical = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: logical, isDirectory: &isDir), isDir.boolValue {
                return logical
            }
            let resolved = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath().standardizedFileURL.path
            isDir = false
            if fm.fileExists(atPath: resolved, isDirectory: &isDir), isDir.boolValue {
                return resolved
            }
            return nil
        }

        let trimmedCwd = (workingDir ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCwdCandidate = trimmedCwd.isEmpty
            ? nil
            : resolveWindowsPath(trimmedCwd, prefixPath: prefixPath)
        let cwdDir = existingDir(resolvedCwdCandidate)

        let resolvedExe = resolveExecutableHostPath(
            exePath: exePath,
            prefixPath: prefixPath,
            resolvedWorkDir: cwdDir
        )
        let exeDir = resolvedExe.flatMap { existingDir(URL(fileURLWithPath: $0).deletingLastPathComponent().path) }

        if let cwdDir, let exeDir {
            let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefixLogical = trimmedPrefix.isEmpty
                ? nil
                : URL(fileURLWithPath: trimmedPrefix, isDirectory: true).standardizedFileURL.path.lowercased()
            let canonicalCwd = URL(fileURLWithPath: cwdDir).resolvingSymlinksInPath().standardizedFileURL.path
            let canonicalExe = URL(fileURLWithPath: exeDir).resolvingSymlinksInPath().standardizedFileURL.path

            if canonicalCwd == canonicalExe, let prefixLogical {
                let exeInPrefix = exeDir.lowercased().hasPrefix(prefixLogical + "/")
                let cwdInPrefix = cwdDir.lowercased().hasPrefix(prefixLogical + "/")
                if exeInPrefix && !cwdInPrefix {
                    return exeDir
                }
            }

            if canonicalCwd != canonicalExe,
               canonicalExe.lowercased().hasPrefix(canonicalCwd.lowercased() + "/") {
                let canonicalExeURL = URL(fileURLWithPath: canonicalExe, isDirectory: true)
                let canonicalCwdURL = URL(fileURLWithPath: canonicalCwd, isDirectory: true)
                let exeHasModOrProxy = !inspectModLoaderHints(in: canonicalExeURL).isEmpty || hasNativeProxyDLL(in: canonicalExeURL)
                let cwdHasModOrProxy = !inspectModLoaderHints(in: canonicalCwdURL).isEmpty || hasNativeProxyDLL(in: canonicalCwdURL)
                if exeHasModOrProxy && !cwdHasModOrProxy {
                    return exeDir
                }
            }
            return cwdDir
        }
        return cwdDir ?? exeDir
    }

    private static func resolveExecutableHostPath(
        exePath: String,
        prefixPath: String,
        resolvedWorkDir: String?
    ) -> String? {
        if let direct = resolveWindowsPath(exePath, prefixPath: prefixPath) {
            return direct
        }
        guard let resolvedWorkDir, !resolvedWorkDir.isEmpty else { return nil }
        let trimmed = exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        var candidate = URL(fileURLWithPath: resolvedWorkDir, isDirectory: true)
        for component in normalized.split(separator: "/").map(String.init) where !component.isEmpty && component != "." {
            candidate.appendPathComponent(component)
        }
        return candidate.standardizedFileURL.path
    }

    private static func isInsideWindowsDirectory(_ dirURL: URL, prefixPath: String) -> Bool {
        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty else { return false }
        let winDirURL = URL(fileURLWithPath: trimmedPrefix, isDirectory: true)
            .appendingPathComponent("drive_c/windows", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let targetLower = dirURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let winLower = winDirURL.path.lowercased()
        return targetLower == winLower || targetLower.hasPrefix(winLower + "/")
    }

    private static func isBroadSharedRoot(_ canonicalDirURL: URL, prefixPath: String) -> Bool {
        let path = canonicalDirURL.standardizedFileURL.path
        let lower = path.lowercased()
        if path == "/" || lower == "/volumes" || lower == "/tmp" || lower == "/private/tmp" || lower == "/var/tmp" || lower == "/private/var/tmp" {
            return true
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        if lower == home {
            return true
        }
        let parts = path.split(separator: "/").map(String.init)
        if parts.count == 2 && parts[0].lowercased() == "volumes" {
            return true
        }
        let last = canonicalDirURL.lastPathComponent.lowercased()
        // Treat `VulmetApps` (and legacy `Port86Apps`) as shared broad roots so proxy scanning never recurses into sibling games.
        if last == "vulmetapps" || last == "port86apps" || last == "program files" || last == "program files (x86)" || last == "drive_c" {
            return true
        }
        if lower.hasSuffix("/steamapps/common") {
            return true
        }
        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrefix.isEmpty {
            let prefixCanonical = URL(fileURLWithPath: trimmedPrefix, isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
                .lowercased()
            if lower == prefixCanonical || lower == prefixCanonical + "/drive_c" {
                return true
            }
        }
        return false
    }

    private static func inspectModLoaderHints(in dirURL: URL) -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: []) else {
            return []
        }
        var hints: [String] = []
        for entry in entries {
            let lower = entry.lastPathComponent.lowercased()
            if lower == "doorstop_config.ini" {
                hints.append("UnityDoorstop")
            } else if lower == "bepinex" {
                hints.append("BepInEx")
            } else if lower == "melonloader" {
                hints.append("MelonLoader")
            } else if lower == "ue4ss" || lower == "ue4ss-settings.ini" {
                hints.append("UE4SS")
            }
        }
        return Array(Set(hints)).sorted()
    }

    private static func hasNativeProxyDLL(in dirURL: URL) -> Bool {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: []) else {
            return false
        }
        let proxyFileNames = Set(appLocalProxyDLLStems.map { "\($0).dll" })
        for entry in entries {
            let lower = entry.lastPathComponent.lowercased()
            guard proxyFileNames.contains(lower) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: entry.path, isDirectory: &isDir), !isDir.boolValue else {
                continue
            }
            if isNativePEProxyDLL(at: entry) {
                return true
            }
        }
        return false
    }

    private static func isNativePEProxyDLL(at dllURL: URL) -> Bool {
        let sigLen = max(wineBuiltinDLLSignature.count, winePlaceholderDLLSignature.count)
        let headerBytesNeeded = 0x40 + sigLen
        guard let handle = try? FileHandle(forReadingFrom: dllURL) else {
            return false
        }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: headerBytesNeeded),
              header.count >= 2,
              header[0] == 0x4D,
              header[1] == 0x5A else {
            return false
        }
        if header.count >= 0x40 + wineBuiltinDLLSignature.count,
           header[0x40..<(0x40 + wineBuiltinDLLSignature.count)] == wineBuiltinDLLSignature {
            return false
        }
        if header.count >= 0x40 + winePlaceholderDLLSignature.count,
           header[0x40..<(0x40 + winePlaceholderDLLSignature.count)] == winePlaceholderDLLSignature {
            return false
        }
        return true
    }

    /// Scans `exeDir`, `workingDir`, conventional binary parent dirs (e.g. `Binaries/Win64`),
    /// and bounded nested executable/mod subdirectories (up to depth 3) for native Windows PE
    /// proxy DLLs so Wine loads them with `n,b` across flat and nested Unity/Unreal/mod layouts.
    public static func detectAppLocalProxyDetails(
        exePath: String,
        prefixPath: String,
        workingDir: String?
    ) -> AppLocalProxyDiscoveryResult {
        let normalizedExe = exePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        let exeBaseName = URL(fileURLWithPath: normalizedExe).lastPathComponent.lowercased()
        if skippedProxyScanExecutables.contains(exeBaseName) {
            return AppLocalProxyDiscoveryResult()
        }

        let fm = FileManager.default
        let resolveDir: (String?) -> URL? = { path in
            guard let path, !path.isEmpty else { return nil }
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
            return nil
        }

        let workDirURL = resolveDir(workingDir.flatMap { resolveWindowsPath($0, prefixPath: prefixPath) })
        let exeHostPath = resolveExecutableHostPath(
            exePath: exePath,
            prefixPath: prefixPath,
            resolvedWorkDir: workDirURL?.path
        )
        let exeDirURL = resolveDir(exeHostPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })

        var seedDirs: [URL] = []
        var seedSet = Set<String>()
        for candidate in [exeDirURL, workDirURL].compactMap({ $0 }) {
            guard !isInsideWindowsDirectory(candidate, prefixPath: prefixPath) else { continue }
            if seedSet.insert(candidate.path).inserted {
                seedDirs.append(candidate)
            }
        }
        guard !seedDirs.isEmpty else {
            return AppLocalProxyDiscoveryResult()
        }

        let proxyStemSet = Set(appLocalProxyDLLStems)
        var detectedOverrides: [String: String] = [:]
        var discoveredItems: [AppLocalProxyDiscoveryItem] = []
        var allModHints = Set<String>()
        var scannedDirs: [String] = []
        var visitedCanonical = Set<String>()

        var queue: [(url: URL, depth: Int, requireHostMarker: Bool)] = []
        for seed in seedDirs {
            queue.append((seed, 0, false))
        }

        // If the executable sits inside a conventional binary subfolder (e.g. `Binaries/Win64` or `bin`),
        // also check immediate ancestor directories (up to 2 levels) if they host mod-loader markers.
        if let exeDirURL {
            var cursor = exeDirURL
            for step in 1...2 {
                let folderName = cursor.lastPathComponent.lowercased()
                guard conventionalBinarySubdirNames.contains(folderName) else { break }
                let parent = cursor.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                guard !isInsideWindowsDirectory(parent, prefixPath: prefixPath),
                      !isBroadSharedRoot(parent, prefixPath: prefixPath) else {
                    break
                }
                let parentHints = inspectModLoaderHints(in: parent)
                if !parentHints.isEmpty {
                    queue.append((parent, -step, true))
                }
                cursor = parent
            }
        }

        var queueIndex = 0
        while queueIndex < queue.count && scannedDirs.count < maxNestedProxyScanDirectories {
            let current = queue[queueIndex]
            queueIndex += 1

            let canonicalURL = current.url.resolvingSymlinksInPath().standardizedFileURL
            guard visitedCanonical.insert(canonicalURL.path).inserted else { continue }
            guard !isInsideWindowsDirectory(canonicalURL, prefixPath: prefixPath) else { continue }
            scannedDirs.append(canonicalURL.path)

            guard let entries = try? fm.contentsOfDirectory(at: canonicalURL, includingPropertiesForKeys: nil, options: []) else {
                continue
            }

            var filesByLowerName: [String: URL] = [:]
            var subdirs: [URL] = []
            var hasExecutable = false
            var hasUnityPlayer = false
            var localHints: [String] = []

            for entry in entries {
                let name = entry.lastPathComponent
                let lower = name.lowercased()
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: entry.path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if lower == "bepinex" {
                        localHints.append("BepInEx")
                    } else if lower == "melonloader" {
                        localHints.append("MelonLoader")
                    } else if lower == "ue4ss" {
                        localHints.append("UE4SS")
                    }
                    if current.depth >= 0,
                       current.depth < maxNestedProxyScanDepth,
                       !isBroadSharedRoot(canonicalURL, prefixPath: prefixPath),
                       !name.hasPrefix("."),
                       !lower.hasSuffix("_data"),
                       !skippedNestedScanDirectoryNames.contains(lower) {
                        subdirs.append(entry)
                    }
                } else {
                    filesByLowerName[lower] = entry
                    if lower.hasSuffix(".exe") {
                        hasExecutable = true
                    } else if lower == "unityplayer.dll" {
                        hasUnityPlayer = true
                    } else if lower == "doorstop_config.ini" {
                        localHints.append("UnityDoorstop")
                    } else if lower == "ue4ss-settings.ini" {
                        localHints.append("UE4SS")
                    }
                }
            }

            let uniqueLocalHints = Array(Set(localHints)).sorted()
            for hint in uniqueLocalHints {
                allModHints.insert(hint)
            }

            let qualifiedForProxyCollection = !current.requireHostMarker
                || hasExecutable
                || hasUnityPlayer
                || !uniqueLocalHints.isEmpty

            if qualifiedForProxyCollection {
                for stem in appLocalProxyDLLStems where proxyStemSet.contains(stem) {
                    guard detectedOverrides[stem] == nil,
                          let dllURL = filesByLowerName["\(stem).dll"],
                          isNativePEProxyDLL(at: dllURL) else {
                        continue
                    }
                    detectedOverrides[stem] = "n,b"
                    discoveredItems.append(AppLocalProxyDiscoveryItem(
                        stem: stem,
                        mode: "n,b",
                        dllPath: dllURL.path,
                        directoryPath: canonicalURL.path,
                        depth: current.depth,
                        modHints: uniqueLocalHints
                    ))
                }
            }

            for sub in subdirs.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
                queue.append((sub, current.depth + 1, true))
            }
        }

        return AppLocalProxyDiscoveryResult(
            overrides: detectedOverrides,
            items: discoveredItems,
            modHints: Array(allModHints).sorted(),
            scannedDirectories: scannedDirs
        )
    }

    /// Detects real native PE proxy DLLs sitting beside the target Windows executable so Wine loads
    /// them with `n,b` (matching Windows non-KnownDLL search order) unless explicitly overridden.
    public static func detectAppLocalProxyOverrides(
        exePath: String,
        prefixPath: String,
        workingDir: String?
    ) -> [String: String] {
        detectAppLocalProxyDetails(
            exePath: exePath,
            prefixPath: prefixPath,
            workingDir: workingDir
        ).overrides
    }

    /// Reads lowercased DLL override entries from `<prefixPath>/user.reg` `[Software\\Wine\\DllOverrides]`.
    public static func readPrefixRegistryDLLOverrides(prefixPath: String) -> [String: String] {
        let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        let userRegURL = URL(fileURLWithPath: trimmed, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent("user.reg")
        let userReg = WineRegistryEditor.readRegistryFileIfExists(at: userRegURL)
        guard !userReg.isEmpty else {
            return [:]
        }
        let raw = WineRegistryEditor.readSectionValues(in: userReg, section: "[Software\\\\Wine\\\\DllOverrides]")
        var normalized: [String: String] = [:]
        for (key, value) in raw {
            let stem = normalizeDLLOverrideKey(key)
            if !stem.isEmpty {
                normalized[stem] = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
        }
        return normalized
    }

    /// Returns the fallback `WINEDLLOVERRIDES` defaults for `.accelvk`.
    /// Any base graphics DLL already configured in `[Software\\Wine\\DllOverrides]` is omitted from global
    /// `WINEDLLOVERRIDES` so per-executable `[Software\\Wine\\AppDefaults\\<exe>\\DllOverrides]` takes precedence.
    public static func effectiveAccelVKDefaultOverrides(
        prefixPath: String,
        deferToRegistry: Bool? = nil
    ) -> [(dll: String, mode: String)] {
        if let deferToRegistry {
            return deferToRegistry ? [] : accelVKModeDefaultOverrides
        }
        let registryOverrides = readPrefixRegistryDLLOverrides(prefixPath: prefixPath)
        guard !registryOverrides.isEmpty else {
            return accelVKModeDefaultOverrides
        }
        return accelVKModeDefaultOverrides.filter { item in
            registryOverrides[item.dll.lowercased()] == nil
        }
    }

    public static func mergeDLLOverrides(
        defaults: [(dll: String, mode: String)],
        userMap: [String: String],
        existingEnvValue: String?,
        autoProxyOverrides: [String: String] = [:]
    ) -> String {
        var entries: [(dll: String, mode: String)] = []
        var seen = Set<String>()

        // 1. Preserve explicit user overrides from existing WINEDLLOVERRIDES env first.
        if let existingEnvValue, !existingEnvValue.isEmpty {
            for raw in existingEnvValue.split(separator: ";") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let parts = trimmed.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let names = parts[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                let mode = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "n"
                for name in names where !name.isEmpty {
                    let key = normalizeDLLOverrideKey(name)
                    guard !key.isEmpty else { continue }
                    if seen.insert(key).inserted {
                        entries.append((name, mode))
                    }
                }
            }
        }

        // 2. Apply explicit per-item dllOverrides map.
        for name in userMap.keys.sorted() {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let mode = (userMap[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }
            let key = normalizeDLLOverrideKey(trimmedName)
            guard !key.isEmpty else { continue }
            if let idx = entries.firstIndex(where: { normalizeDLLOverrideKey($0.dll) == key }) {
                entries[idx] = (trimmedName, mode)
            } else {
                seen.insert(key)
                entries.append((trimmedName, mode))
            }
        }

        // 3. Append backend defaults for any DLL not explicitly configured by the user
        //    (keeps backend graphics redlines authoritative over auto-detected proxies).
        for item in defaults {
            let key = normalizeDLLOverrideKey(item.dll)
            guard !key.isEmpty else { continue }
            if seen.insert(key).inserted {
                entries.append(item)
            }
        }

        // 4. Append auto-detected app-local proxy DLL overrides not already set by user or backend.
        for name in autoProxyOverrides.keys.sorted() {
            let key = normalizeDLLOverrideKey(name)
            let mode = (autoProxyOverrides[name] ?? "n,b").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if seen.insert(key).inserted {
                entries.append((key, mode.isEmpty ? "n,b" : mode))
            }
        }

        return entries.map { "\($0.dll)=\($0.mode)" }.joined(separator: ";")
    }

    public static func buildDYLDLibraryPath(
        backend: GraphicsBackendKind,
        wineRoot: String,
        frameworksDir: String?,
        accelVKDir: String?,
        d3dMetalRuntimeDir: String?,
        existingFallback: String?,
        nvkProviderDir: String? = nil
    ) -> String {
        var parts: [String] = []
        let appendUnique: (String?) -> Void = { raw in
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !parts.contains(trimmed) else { return }
            parts.append(trimmed)
        }

        if backend == .accelvk {
            appendUnique(accelVKDir)
        } else if backend == .nvidiaNVK, let nvkDir = nvkProviderDir, !nvkDir.isEmpty {
            appendUnique(URL(fileURLWithPath: nvkDir, isDirectory: true).appendingPathComponent("lib").path)
        } else if backend == .d3dmetal, let rt = d3dMetalRuntimeDir, !rt.isEmpty {
            appendUnique(URL(fileURLWithPath: rt).appendingPathComponent("x86_64-unix").path)
            appendUnique(rt)
        }

        let rootURL = URL(fileURLWithPath: wineRoot)
        appendUnique(rootURL.appendingPathComponent("lib64/wine/x86_64-unix").path)
        appendUnique(rootURL.appendingPathComponent("lib64").path)
        appendUnique(rootURL.appendingPathComponent("lib/wine/x86_64-unix").path)
        appendUnique(rootURL.appendingPathComponent("lib").path)

        if let frameworksDir, !frameworksDir.isEmpty {
            appendUnique(frameworksDir)
            if backend != .accelvk && backend != .nvidiaNVK && backend != .wine {
                let mvkDir = URL(fileURLWithPath: frameworksDir).appendingPathComponent("moltenvkcx").path
                appendUnique(mvkDir)
            }
        }

        if let existingFallback, !existingFallback.isEmpty {
            for item in existingFallback.split(separator: ":").map(String.init) {
                if (backend == .accelvk || backend == .nvidiaNVK) && item.localizedCaseInsensitiveContains("moltenvk") {
                    continue
                }
                if backend == .wine && item.localizedCaseInsensitiveContains("moltenvk") {
                    continue
                }
                appendUnique(item)
            }
        }

        appendUnique("/usr/lib")
        return parts.joined(separator: ":")
    }

    /// Maps a BCP-47 language tag (e.g. `"zh-Hans-CN"`, `"zh-Hant-TW"`, `"ja-JP"`, `"en-US"`)
    /// to a UTF-8 POSIX locale identifier understood by Wine (`LANG` / `LC_ALL`).
    public static func posixUTF8Locale(forLanguageTag rawTag: String) -> String? {
        let normalized = rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !normalized.isEmpty else { return nil }

        if let dotIdx = normalized.firstIndex(of: ".") {
            let base = String(normalized[..<dotIdx])
            let parts = base.split(separator: "-").map(String.init)
            if parts.count == 2,
               parts[0].count == 2,
               parts[1].count == 2,
               parts[0].allSatisfy(\.isLetter),
               parts[1].allSatisfy(\.isLetter) {
                return "\(parts[0])_\(parts[1].uppercased()).UTF-8"
            }
        }

        let parts = normalized.split(separator: "-").map(String.init)
        guard let lang = parts.first else { return nil }

        switch lang {
        case "zh":
            if parts.contains("hk") {
                return "zh_HK.UTF-8"
            }
            if parts.contains("hant") || parts.contains("tw") || parts.contains("mo") {
                return "zh_TW.UTF-8"
            }
            return "zh_CN.UTF-8"
        case "ja":
            return "ja_JP.UTF-8"
        case "ko":
            return "ko_KR.UTF-8"
        case "en":
            if parts.contains("gb") || parts.contains("uk") { return "en_GB.UTF-8" }
            if parts.contains("au") { return "en_AU.UTF-8" }
            if parts.contains("ca") { return "en_CA.UTF-8" }
            return "en_US.UTF-8"
        case "de":
            return "de_DE.UTF-8"
        case "fr":
            if parts.contains("ca") { return "fr_CA.UTF-8" }
            return "fr_FR.UTF-8"
        case "es":
            if parts.contains("mx") || parts.contains("419") { return "es_MX.UTF-8" }
            return "es_ES.UTF-8"
        case "pt":
            if parts.contains("br") { return "pt_BR.UTF-8" }
            return "pt_PT.UTF-8"
        case "it":
            return "it_IT.UTF-8"
        case "ru":
            return "ru_RU.UTF-8"
        case "pl":
            return "pl_PL.UTF-8"
        case "nl":
            return "nl_NL.UTF-8"
        case "tr":
            return "tr_TR.UTF-8"
        case "uk":
            return "uk_UA.UTF-8"
        case "vi":
            return "vi_VN.UTF-8"
        case "th":
            return "th_TH.UTF-8"
        case "sv":
            return "sv_SE.UTF-8"
        case "cs":
            return "cs_CZ.UTF-8"
        case "hu":
            return "hu_HU.UTF-8"
        case "el":
            return "el_GR.UTF-8"
        case "he", "iw":
            return "he_IL.UTF-8"
        case "ar":
            return "ar_SA.UTF-8"
        case "id":
            return "id_ID.UTF-8"
        default:
            if lang.count == 2,
               lang.allSatisfy(\.isLetter),
               let region = parts.dropFirst().first(where: { $0.count == 2 && $0.allSatisfy(\.isLetter) }) {
                return "\(lang)_\(region.uppercased()).UTF-8"
            }
            return nil
        }
    }

    /// Resolves the effective UTF-8 POSIX locale for Wine prefix tools (`winecfg`, `regedit`, `uninstaller`, etc.)
    /// when neither `explicitLocale` nor `userEnv`/`baseEnv` (`LC_ALL`/`LANG`) already specifies a non-POSIX locale.
    public static func resolvePreferredToolLocale(
        explicitLocale: String? = nil,
        baseEnv: [String: String] = [:],
        userEnv: [String: String] = [:],
        appLanguage: String? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        if let explicit = explicitLocale?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            return explicit
        }

        let envCandidates = [
            userEnv["LC_ALL"],
            userEnv["LANG"],
            baseEnv["LC_ALL"],
            baseEnv["LANG"],
        ]
        for candidate in envCandidates {
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                continue
            }
            let upper = trimmed.uppercased()
            if upper == "C" || upper == "POSIX" || upper == "C.UTF-8" || upper == "C.UTF8" {
                continue
            }
            return trimmed
        }

        if let appLanguage,
           let mapped = posixUTF8Locale(forLanguageTag: appLanguage) {
            return mapped
        }

        for tag in preferredLanguages {
            if let mapped = posixUTF8Locale(forLanguageTag: tag) {
                return mapped
            }
        }

        return "en_US.UTF-8"
    }

    public static func build(_ input: WineDirectLaunchInput) -> [String: String] {
        buildWithAdaptation(input).env
    }

    public static func buildWithAdaptation(_ input: WineDirectLaunchInput) -> (env: [String: String], adaptation: EngineLaunchAdaptation) {
        var env = input.baseEnv
        // Never inherit arbitrary shell proxy variables from `baseEnv`.
        // Instead, synchronize strictly from macOS SystemConfiguration (`systemProxy`) when enabled,
        // while preserving per-app `userEnv` as highest priority below.
        SteamCompat.stripInheritedProxyEnvironment(from: &env)
        if let systemProxy = input.systemProxy, systemProxy.isEnabled {
            systemProxy.applyProxyEnvironment(to: &env)
        } else {
            env.removeValue(forKey: "NO_PROXY")
            env.removeValue(forKey: "no_proxy")
        }
        env["WINEPREFIX"] = input.prefixPath
        env["WINEARCH"] = env["WINEARCH"] ?? "win64"

        // Keep PWD aligned with the logical launch working directory so Wine's
        // init_current_directory() preserves C:\VulmetApps\... symlinks instead of dereferencing to Z:\.
        if let workingDir = input.workingDir?.trimmingCharacters(in: .whitespacesAndNewlines), !workingDir.isEmpty {
            env["PWD"] = workingDir
        }

        let locale = input.locale.trimmingCharacters(in: .whitespacesAndNewlines)
        if !locale.isEmpty {
            env["LANG"] = locale
            env["LC_ALL"] = locale
        }

        let resolvedAdaptation: EngineLaunchAdaptation
        if let explicitCaps = input.engineCapabilities {
            resolvedAdaptation = WineEngineCapabilities.adaptLaunchConfiguration(
                capabilities: explicitCaps,
                requestedBackend: input.backend,
                requestedSyncMode: input.syncMode,
                legacyMSync: input.msync,
                legacyESync: input.esync,
                isElectronOrChromium: input.isElectronOrChromium
            )
        } else {
            let probedCaps = WineEngineCapabilities.detect(
                name: "",
                version: "",
                wineRoot: input.wineRoot,
                frameworksDir: input.frameworksDir
            )
            if probedCaps.channel == .gcenxDevel || probedCaps.channel == .gcenxStaging || probedCaps.channel == .wine12RC {
                resolvedAdaptation = WineEngineCapabilities.adaptLaunchConfiguration(
                    capabilities: probedCaps,
                    requestedBackend: input.backend,
                    requestedSyncMode: input.syncMode,
                    legacyMSync: input.msync,
                    legacyESync: input.esync,
                    isElectronOrChromium: input.isElectronOrChromium
                )
            } else {
                resolvedAdaptation = EngineLaunchAdaptation(effectiveSyncMode: input.syncMode)
            }
        }

        // Apply Wine sync mode (`auto` enables MSync by default on AccelVK while suppressing
        // MSync for Electron/Chromium apps to prevent Mojo IPC deadlocks).
        WineSyncMode.apply(
            mode: resolvedAdaptation.effectiveSyncMode,
            legacyMSync: input.msync,
            legacyESync: input.esync,
            isElectronOrChromium: input.isElectronOrChromium,
            defaultAutoMSync: input.backend == .accelvk || input.backend == .nvidiaNVK,
            to: &env
        )
        if input.isElectronOrChromium {
            env["ELECTRON_NO_ATTACH_CONSOLE"] = "1"
        }

        GamepadConfig.applyEnvironment(
            mode: input.gamepadMode,
            sdlGameControllerConfig: input.sdlGameControllerConfig,
            to: &env
        )

        // Clean backend-specific variables from inherited env first.
        env.removeValue(forKey: "VK_ICD_FILENAMES")
        env.removeValue(forKey: "VK_DRIVER_FILES")
        // Keep independent explicit layers on AccelVK, but never inherit a stale
        // managed HUD from a parent launch when the current game disables it.
        if input.backend == .accelvk {
            let managed = [MangoHUDComponent.layerName, MesaOverlayHUDBuilder.layerName]
            let otherLayers = env["VK_INSTANCE_LAYERS", default: ""].split(separator: ":")
                .filter { !managed.contains(String($0)) }.joined(separator: ":")
            env["VK_INSTANCE_LAYERS"] = HUDLayerEnvironment.merge(otherLayers)
        } else {
            env.removeValue(forKey: "VK_ADD_LAYER_PATH")
            env.removeValue(forKey: "VK_INSTANCE_LAYERS")
        }
        env.removeValue(forKey: "MANGOHUD")
        env.removeValue(forKey: "MANGOHUD_CONFIG")
        env.removeValue(forKey: "MANGOHUD_CONFIGFILE")
        env.removeValue(forKey: "VK_LAYER_MESA_OVERLAY_CONFIG")
        env.removeValue(forKey: "ACCELVK_WSI_STATS")
        env.removeValue(forKey: "MTL_HUD_ENABLED")
        env.removeValue(forKey: "WINE_NVK_HUD")
        env.removeValue(forKey: "NVK_HUD")

        let effectiveHUDMode: HUDDisplayMode = input.hudMode != .off
            ? input.hudMode
            : (input.hudEnabled ? .compact : .off)

        var defaultOverrides: [(dll: String, mode: String)] = []
        switch input.backend {
        case .wine:
            defaultOverrides = wineModeDefaultOverrides
            // Keep WineD3D strictly on OpenGL/software path so it never pulls MoltenVK in `.wine` mode.
            if env["WINE_D3D_CONFIG"] == nil && input.userEnv["WINE_D3D_CONFIG"] == nil {
                env["WINE_D3D_CONFIG"] = "renderer=gl"
            }
        case .accelvk:
            defaultOverrides = effectiveAccelVKDefaultOverrides(
                prefixPath: input.prefixPath,
                deferToRegistry: input.deferAccelVKBaseOverridesToRegistry
            )
            if let accelDir = input.accelVKDir, !accelDir.isEmpty {
                let icd = URL(fileURLWithPath: accelDir).appendingPathComponent("accelvk_icd.json").path
                env["VK_ICD_FILENAMES"] = icd
                env["VK_DRIVER_FILES"] = icd
            }
            // Unified Mesa RADV + vkd3d-proton shader cache defaults (Mesa upstream multi-file default;
            // intentionally do NOT inject MESA_DISK_CACHE_DATABASE=1). Never wrap values in quotes and
            // never overwrite user-customized overrides.
            let resolvedMesaCacheDir: String = {
                if let raw = input.mesaShaderCacheDir?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !raw.isEmpty {
                    return raw
                }
                return ShaderCacheManager.defaultMesaCacheRoot().path
            }()
            let resolvedMesaMaxSize: String = {
                if let raw = input.mesaShaderCacheMaxSize?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !raw.isEmpty {
                    return raw
                }
                return Self.defaultMesaShaderCacheMaxSize
            }()
            let resolvedVKD3DCacheDir: String = {
                if let raw = input.vkd3dCacheDir?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !raw.isEmpty {
                    return raw
                }
                return ShaderCacheManager.defaultVKD3DCacheRoot().path
            }()
            injectDefaultEnvIfUnset(key: "MESA_SHADER_CACHE_DIR", value: resolvedMesaCacheDir, into: &env, userEnv: input.userEnv)
            injectDefaultEnvIfUnset(key: "MESA_SHADER_CACHE_MAX_SIZE", value: resolvedMesaMaxSize, into: &env, userEnv: input.userEnv)
            injectDefaultEnvIfUnset(key: "VKD3D_SHADER_CACHE_PATH", value: resolvedVKD3DCacheDir, into: &env, userEnv: input.userEnv)
            env["VKD3D_CONFIG"] = Self.resolveAccelVKVKD3DConfig(
                emulateTiledResources: input.emulateTiledResources,
                baseConfig: env["VKD3D_CONFIG"],
                userConfig: input.userEnv["VKD3D_CONFIG"]
            )
            if let drircDir = resolveAccelVKDrircConfigDir(accelVKDir: input.accelVKDir) {
                injectDefaultEnvIfUnset(key: "DRIRC_CONFIGDIR", value: drircDir, into: &env, userEnv: input.userEnv)
            }
            if !input.extraWineDLLPaths.isEmpty {
                let extra = input.extraWineDLLPaths
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !extra.isEmpty {
                    let existingDllPath = (env["WINEDLLPATH"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let joinedExtra = extra.joined(separator: ":")
                    env["WINEDLLPATH"] = existingDllPath.isEmpty
                        ? joinedExtra
                        : "\(joinedExtra):\(existingDllPath)"
                }
            }
            if let amdShimDir = input.amdShimDir?.trimmingCharacters(in: .whitespacesAndNewlines),
               !amdShimDir.isEmpty,
               !AMDCompatibilityShim.isDisabled(baseEnv: input.baseEnv, userEnv: input.userEnv) {
                let shimPaths = AMDCompatibilityShim.wineDLLPaths(layerRoot: amdShimDir)
                if !shimPaths.isEmpty {
                    let existingDllPath = (env["WINEDLLPATH"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    var mergedPaths = existingDllPath.isEmpty
                        ? []
                        : existingDllPath.split(separator: ":").map(String.init)
                    for p in shimPaths where !mergedPaths.contains(p) {
                        mergedPaths.append(p)
                    }
                    env["WINEDLLPATH"] = mergedPaths.joined(separator: ":")
                }
                for item in AMDCompatibilityShim.defaultDLLOverrides {
                    if !defaultOverrides.contains(where: { $0.dll.caseInsensitiveCompare(item.dll) == .orderedSame }) {
                        defaultOverrides.append(item)
                    }
                }
            }
            if input.dxvkFrameRate > 0 {
                env["DXVK_FRAME_RATE"] = "\(input.dxvkFrameRate)"
            }
        case .nvidiaNVK:
            // Upstream contract: HighDelay/nvidia-macos-driver-nvk (nvk/wine-macos/INSTALL.md, provider.py)
            // & HighDelay/yaagl-nvk (src/wine/nvk-contract.ts).
            // 1. Explicitly strip host-inherited Mesa / NVMTL / AccelVK / MangoHud variables so
            //    host NVMTLDriver caches or AMD layers never contaminate NVK child processes.
            for key in [
                "MESA_SHADER_CACHE_DIR",
                "MESA_SHADER_CACHE_DISABLE",
                "MESA_SHADER_CACHE_MAX_SIZE",
                "MESA_DISK_CACHE_SINGLE_FILE",
                "MESA_GLSL_CACHE_DIR",
                "MESA_GLSL_CACHE_DISABLE",
                "RADV_DEBUG",
                "VKD3D_CONFIG",
                "VKD3D_SHADER_CACHE_PATH",
                "DRIRC_CONFIGDIR",
                "NVK_HUD",
                "WINE_NVK_HUD",
                "NVK_EXPERIMENTAL",
                "WINE_NVK_EXPERIMENTAL",
                "DXVK_ENABLE_NVAPI",
                "DXVK_HUD",
            ] {
                env.removeValue(forKey: key)
            }

            // 2. WOW64-safe native,builtin overrides (`n,b`):
            //    Upstream `/Library/GPUBundles/nvmtl/wine` ships x64 PE32+ DLLs only.
            //    Using `n,b` ensures 64-bit games load NVK's patched system32 DLLs while 32-bit
            //    WOW64 helpers (such as Steam's 32-bit processes) safely fall back to Wine builtins.
            let activeDLSS = input.nvkDLSSEnabled && input.nvkSupportsDLSS
            defaultOverrides = [
                ("d3d11", "n,b"),
                ("dxgi", "n,b"),
            ]
            if input.nvkSupportsD3D12 {
                defaultOverrides.append((dll: "d3d12", mode: "n,b"))
                defaultOverrides.append((dll: "d3d12core", mode: "n,b"))
            }
            if activeDLSS {
                defaultOverrides.append((dll: "nvapi64", mode: "n,b"))
                defaultOverrides.append((dll: "nvngx", mode: "n,b"))
                defaultOverrides.append((dll: "_nvngx", mode: "n,b"))
            }

            // 3. Scoped DYLD_LIBRARY_PATH to `<nvkProviderDir>/lib` so `libMoltenVK.dylib`
            //    resolves to `libnvk_wine.dylib` before any `@rpath` MoltenVK binary.
            if let nvkDir = input.nvkProviderDir?.trimmingCharacters(in: .whitespacesAndNewlines),
               !nvkDir.isEmpty {
                let nvkLibDir = URL(fileURLWithPath: nvkDir, isDirectory: true).appendingPathComponent("lib").path
                var dyldParts: [String] = [nvkLibDir]
                if let existing = env["DYLD_LIBRARY_PATH"], !existing.isEmpty {
                    for entry in existing.split(separator: ":").map(String.init) where !entry.isEmpty {
                        if !entry.localizedCaseInsensitiveContains("moltenvk"), !dyldParts.contains(entry) {
                            dyldParts.append(entry)
                        }
                    }
                }
                env["DYLD_LIBRARY_PATH"] = dyldParts.joined(separator: ":")
            }

            // 4. Dedicated NVK Mesa / vkd3d shader caches (strictly separate from AccelVK RADV caches).
            if let rawMesa = input.mesaShaderCacheDir?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawMesa.isEmpty {
                env["MESA_SHADER_CACHE_DIR"] = rawMesa
                env["MESA_DISK_CACHE_SINGLE_FILE"] = "0"
            }
            if let rawMaxSize = input.mesaShaderCacheMaxSize?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawMaxSize.isEmpty {
                env["MESA_SHADER_CACHE_MAX_SIZE"] = rawMaxSize
            }
            if input.nvkSupportsD3D12 {
                if let rawVKD3D = input.vkd3dCacheDir?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawVKD3D.isEmpty {
                    env["VKD3D_SHADER_CACHE_PATH"] = rawVKD3D
                }
                // Upstream INSTALL.md:252 & nvk-contract.ts:84: disable DXR on NVK vkd3d-proton by default.
                env["VKD3D_CONFIG"] = "nodxr"
            }

            // 5. Upstream DXVK descriptor-set requirement (INSTALL.md:184, provider.py:244):
            //    descriptor-buffer path loses character geometry / HUD text on native NVK.
            let baseDXVKConfig = "dxvk.enableDescriptorBuffer = False"
            if let userDXVKConfig = input.userEnv["DXVK_CONFIG"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !userDXVKConfig.isEmpty {
                if !userDXVKConfig.localizedCaseInsensitiveContains("enableDescriptorBuffer") {
                    env["DXVK_CONFIG"] = "\(baseDXVKConfig);\(userDXVKConfig)"
                } else {
                    env["DXVK_CONFIG"] = userDXVKConfig
                }
            } else {
                env["DXVK_CONFIG"] = baseDXVKConfig
            }

            // 6. DLSS Super Resolution opt-in (upstream INSTALL.md:300,321 & bridge.mm:412):
            //    Wine PE child processes retain WINE_* vars; bridge.mm forwards WINE_NVK_EXPERIMENTAL to NVK_EXPERIMENTAL.
            env["DXVK_ENABLE_NVAPI"] = activeDLSS ? "1" : "0"
            if activeDLSS {
                env["WINE_NVK_EXPERIMENTAL"] = "dlss"
                env["NVK_EXPERIMENTAL"] = "dlss"
            }

            // 7. HUD routing: NEVER mount MangoHud-macOS or VK_LAYER_MESA_overlay on NVK.
            //    Use upstream NVK native presentation HUD (`WINE_NVK_HUD` / `NVK_HUD`, present_hud.h:33).
            if input.nvkNativeHUDEnabled {
                env["WINE_NVK_HUD"] = "fps,frametimes"
                env["NVK_HUD"] = "fps,frametimes"
            } else {
                env["WINE_NVK_HUD"] = "0"
                env["NVK_HUD"] = "0"
            }
            let customDXVKHud = input.dxvkHud.trimmingCharacters(in: .whitespacesAndNewlines)
            env["DXVK_HUD"] = customDXVKHud.isEmpty ? "0" : customDXVKHud
            if input.dxvkFrameRate > 0 {
                env["DXVK_FRAME_RATE"] = "\(input.dxvkFrameRate)"
            }
        case .d3dmetal:
            defaultOverrides = d3dMetalModeDefaultOverrides
            if let rt = input.d3dMetalRuntimeDir, !rt.isEmpty {
                let winDir = URL(fileURLWithPath: rt).appendingPathComponent("x86_64-windows").path
                let unixDir = URL(fileURLWithPath: rt).appendingPathComponent("x86_64-unix").path
                let existingDllPath = env["WINEDLLPATH"] ?? ""
                env["WINEDLLPATH"] = existingDllPath.isEmpty
                    ? "\(winDir):\(unixDir)"
                    : "\(winDir):\(unixDir):\(existingDllPath)"
            }
        case .dxvk:
            defaultOverrides = [
                ("dxgi", "n,b"),
                ("d3d11", "n,b"),
                ("d3d10core", "n,b"),
                ("d3d9", "n,b"),
            ]
            env["MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"] = input.dxvkDisableMetalArgBuffers ? "0" : "1"
            let hud = input.dxvkHud.trimmingCharacters(in: .whitespacesAndNewlines)
            if !hud.isEmpty { env["DXVK_HUD"] = hud }
            if input.dxvkFrameRate > 0 { env["DXVK_FRAME_RATE"] = "\(input.dxvkFrameRate)" }
        case .dxmt:
            defaultOverrides = [
                ("dxgi", "n,b"),
                ("d3d11", "n,b"),
                ("d3d10core", "n,b"),
            ]
            if input.dxmtHud {
                env["DXMT_HUD"] = "1"
            }
        }

        // Unified native macOS Metal HUD routing for Metal-presented fallback backends
        // (d3dmetal, dxmt, dxvk, wine). Native Mesa Vulkan backends (accelvk, nvidiaNVK)
        // never receive MTL_HUD_ENABLED.
        if input.backend.supportsMetalHUD && input.metalHUDEnabled {
            env["MTL_HUD_ENABLED"] = "1"
        }

        // Apply user custom environment variables (except WINEDLLOVERRIDES which is merged below).
        // Per-app `userEnv` has highest priority: setting a proxy key to empty string explicitly disables it.
        let proxyKeySet = Set(SteamCompat.proxyEnvironmentKeys)
        for (k, v) in input.userEnv where k != "WINEDLLOVERRIDES" && !k.isEmpty {
            if input.backend == .accelvk && HUDLayerEnvironment.listKeys.contains(k) {
                env[k] = HUDLayerEnvironment.merge(env[k], v)
            } else if input.backend == .nvidiaNVK && k == "DXVK_CONFIG" {
                // Already merged with `dxvk.enableDescriptorBuffer = False` above.
                continue
            } else if input.backend == .nvidiaNVK && k == "VKD3D_CONFIG" {
                let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    env.removeValue(forKey: "VKD3D_CONFIG")
                } else if let current = env["VKD3D_CONFIG"], !current.isEmpty,
                          !trimmed.localizedCaseInsensitiveContains("nodxr") {
                    env["VKD3D_CONFIG"] = "\(current),\(trimmed)"
                } else {
                    env["VKD3D_CONFIG"] = trimmed
                }
            } else if proxyKeySet.contains(k) && v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                env.removeValue(forKey: k)
            } else {
                env[k] = v
            }
        }

        // Last writer for HUD lists: per-app variables must not replace the layer
        // selected above them in the GUI. Legacy callers retain the Mesa backend.
        if input.backend == .accelvk {
            let settings = input.hudSettings ?? HUDLaunchSettings(
                backend: effectiveHUDMode == .off ? .off : .mesa,
                mode: effectiveHUDMode,
                corner: input.hudCorner,
                useManagedConfigFile: false
            )
            HUDLayerEnvironment.apply(settings, accelVKDir: input.accelVKDir, to: &env)
        }

        // Strict cross-backend HUD isolation after userEnv merge:
        // - AccelVK and NVIDIA NVK must never inherit or receive MTL_HUD_ENABLED (prevents
        //   macOS Metal HUD from stacking on NVK's Metal drawable copy path or RADV).
        // - Metal fallback backends must never leak MangoHud or NVK HUD variables.
        if !input.backend.supportsMetalHUD {
            env.removeValue(forKey: "MTL_HUD_ENABLED")
        } else {
            env.removeValue(forKey: "MANGOHUD")
            env.removeValue(forKey: "MANGOHUD_CONFIG")
            env.removeValue(forKey: "MANGOHUD_CONFIGFILE")
            env.removeValue(forKey: "VK_LAYER_MESA_OVERLAY_CONFIG")
            env.removeValue(forKey: "WINE_NVK_HUD")
            env.removeValue(forKey: "NVK_HUD")
        }

        if input.backend == .wine {
            // Prevent WineCX 26.3 win32u `vulkan_init_once` from overflowing its debugstr buffer
            // when formatting dlerror() search paths under MoltenVK-free frameworks.
            let existingDebug = (env["WINEDEBUG"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if existingDebug.isEmpty {
                env["WINEDEBUG"] = "-vulkan"
            } else if !existingDebug.lowercased().contains("vulkan") {
                env["WINEDEBUG"] = "\(existingDebug),-vulkan"
            }
        }

        let mergedOverrides = mergeDLLOverrides(
            defaults: defaultOverrides,
            userMap: input.userDLLOverrides,
            existingEnvValue: input.userEnv["WINEDLLOVERRIDES"],
            autoProxyOverrides: input.appLocalProxyOverrides
        )
        if mergedOverrides.isEmpty {
            env.removeValue(forKey: "WINEDLLOVERRIDES")
        } else {
            env["WINEDLLOVERRIDES"] = mergedOverrides
        }

        env["DYLD_FALLBACK_LIBRARY_PATH"] = buildDYLDLibraryPath(
            backend: input.backend,
            wineRoot: input.wineRoot,
            frameworksDir: input.frameworksDir,
            accelVKDir: input.accelVKDir,
            d3dMetalRuntimeDir: input.d3dMetalRuntimeDir,
            existingFallback: env["DYLD_FALLBACK_LIBRARY_PATH"],
            nvkProviderDir: input.nvkProviderDir
        )

        let allowMacDrvInputShim = input.backend != .nvidiaNVK || input.nvkMacDrvInputShimEnabled
        if allowMacDrvInputShim,
           let macDrvInputShimPath = input.macDrvInputShimPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !macDrvInputShimPath.isEmpty,
           !MacDrvInputShim.isDisabled(baseEnv: input.baseEnv, userEnv: input.userEnv) {
            let merged = MacDrvInputShim.mergeDYLDInsertLibraries(
                existing: env["DYLD_INSERT_LIBRARIES"],
                dylibPath: macDrvInputShimPath
            )
            if !merged.isEmpty {
                env["DYLD_INSERT_LIBRARIES"] = merged
            }
        }

        // Ensure loopback & system ExceptionsList always bypass HTTP proxies whenever any proxy is active,
        // and leave NO_PROXY clean if userEnv disabled all proxies and did not specify NO_PROXY explicitly.
        let hasActiveProxy = SteamCompat.proxyEnvironmentKeys.contains { key in
            guard let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !val.isEmpty
        }
        if hasActiveProxy {
            SteamCompat.ensureLoopbackNoProxy(
                in: &env,
                extraExceptions: input.systemProxy?.exceptionsList ?? []
            )
        } else if input.userEnv["NO_PROXY"] == nil && input.userEnv["no_proxy"] == nil {
            env.removeValue(forKey: "NO_PROXY")
            env.removeValue(forKey: "no_proxy")
        }

        return (env, resolvedAdaptation)
    }
}
