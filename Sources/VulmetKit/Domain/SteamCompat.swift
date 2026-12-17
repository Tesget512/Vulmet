import Foundation

public enum SteamUIScaleMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case auto = "auto"
    case scale1_0 = "1.0"
    case scale1_25 = "1.25"
    case scale1_5 = "1.5"
    case scale1_75 = "1.75"
    case scale2_0 = "2.0"

    public static let userDefaultsKey = VulmetDefaults.Keys.globalSteamUIScale
    // Legacy compatibility: read-only fallback key migrated on first load.
    // Safe to remove once pre-Vulmet preferences are no longer supported.
    public static let legacyUserDefaultsKey = VulmetDefaults.Keys.legacyGlobalSteamUIScale

    public var id: String { rawValue }

    public var localizedLabelZH: String {
        switch self {
        case .auto: return "自动（跟随 Retina/DPI）"
        case .scale1_0: return "1.0x"
        case .scale1_25: return "1.25x"
        case .scale1_5: return "1.5x"
        case .scale1_75: return "1.75x"
        case .scale2_0: return "2.0x"
        }
    }

    public var localizedLabelEN: String {
        switch self {
        case .auto: return "Auto (Follow Retina / DPI)"
        case .scale1_0: return "1.0x"
        case .scale1_25: return "1.25x"
        case .scale1_5: return "1.5x"
        case .scale1_75: return "1.75x"
        case .scale2_0: return "2.0x"
        }
    }

    public static func load(from defaults: UserDefaults = .standard) -> SteamUIScaleMode {
        guard let raw = VulmetDefaults.string(
                forKey: userDefaultsKey,
                legacyKey: legacyUserDefaultsKey,
                in: defaults
              ),
              let parsed = SteamUIScaleMode(rawValue: raw) else {
            return .auto
        }
        return parsed
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.userDefaultsKey)
    }
}

/// Persistent per-client configuration overrides for the managed Steam client entry.
public struct SteamClientConfig: Codable, Equatable, Sendable {
    public var graphicsBackend: String?
    public var uiScaleMode: SteamUIScaleMode?
    public var hiDPIMode: AppHiDPIMode
    public var arguments: String
    public var locale: String
    public var hudOverride: HUDOverride
    public var steamAntiFlicker: Bool
    public var networkProxyMode: NetworkProxyMode?
    public var wineRoot: String
    public var dllOverrides: [String: String]
    public var customEnv: [String: String]
    public var virtualDesktopEnabled: Bool
    public var virtualDesktopResolution: String
    public var preLaunchCommand: String
    public var noCache: Bool
    public var dxvkHud: String
    public var dxvkFrameRate: Int
    public var dxvkDisableMetalArgBuffers: Bool
    public var dxmtHud: Bool

    public enum CodingKeys: String, CodingKey {
        case graphicsBackend
        case uiScaleMode
        case hiDPIMode
        case arguments
        case locale
        case hudOverride
        case steamAntiFlicker
        case networkProxyMode
        case wineRoot
        case dllOverrides
        case customEnv
        case virtualDesktopEnabled
        case virtualDesktopResolution
        case preLaunchCommand
        case noCache
        case dxvkHud
        case dxvkFrameRate
        case dxvkDisableMetalArgBuffers
        case dxmtHud
    }

    public init(
        graphicsBackend: String? = nil,
        uiScaleMode: SteamUIScaleMode? = nil,
        hiDPIMode: AppHiDPIMode = .followContainer,
        arguments: String = "",
        locale: String = "zh_CN.UTF-8",
        hudOverride: HUDOverride = .inherit,
        steamAntiFlicker: Bool = true,
        networkProxyMode: NetworkProxyMode? = nil,
        wineRoot: String = "",
        dllOverrides: [String: String] = [:],
        customEnv: [String: String] = [:],
        virtualDesktopEnabled: Bool = false,
        virtualDesktopResolution: String = "1280x720",
        preLaunchCommand: String = "",
        noCache: Bool = false,
        dxvkHud: String = "",
        dxvkFrameRate: Int = 0,
        dxvkDisableMetalArgBuffers: Bool = true,
        dxmtHud: Bool = false
    ) {
        self.graphicsBackend = graphicsBackend
        self.uiScaleMode = uiScaleMode
        self.hiDPIMode = hiDPIMode
        self.arguments = arguments
        self.locale = locale
        self.hudOverride = hudOverride
        self.steamAntiFlicker = steamAntiFlicker
        self.networkProxyMode = networkProxyMode
        self.wineRoot = wineRoot
        self.dllOverrides = dllOverrides
        self.customEnv = customEnv
        self.virtualDesktopEnabled = virtualDesktopEnabled
        self.virtualDesktopResolution = virtualDesktopResolution
        self.preLaunchCommand = preLaunchCommand
        self.noCache = noCache
        self.dxvkHud = dxvkHud
        self.dxvkFrameRate = dxvkFrameRate
        self.dxvkDisableMetalArgBuffers = dxvkDisableMetalArgBuffers
        self.dxmtHud = dxmtHud
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        graphicsBackend = try c.decodeIfPresent(String.self, forKey: .graphicsBackend)
        uiScaleMode = try c.decodeIfPresent(SteamUIScaleMode.self, forKey: .uiScaleMode)
        hiDPIMode = try c.decodeIfPresent(AppHiDPIMode.self, forKey: .hiDPIMode) ?? .followContainer
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? "zh_CN.UTF-8"
        hudOverride = try c.decodeIfPresent(HUDOverride.self, forKey: .hudOverride) ?? .inherit
        steamAntiFlicker = try c.decodeIfPresent(Bool.self, forKey: .steamAntiFlicker) ?? true
        networkProxyMode = try c.decodeIfPresent(NetworkProxyMode.self, forKey: .networkProxyMode)
        wineRoot = try c.decodeIfPresent(String.self, forKey: .wineRoot) ?? ""
        dllOverrides = try c.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? [:]
        customEnv = try c.decodeIfPresent([String: String].self, forKey: .customEnv) ?? [:]
        virtualDesktopEnabled = try c.decodeIfPresent(Bool.self, forKey: .virtualDesktopEnabled) ?? false
        virtualDesktopResolution = try c.decodeIfPresent(String.self, forKey: .virtualDesktopResolution) ?? "1280x720"
        preLaunchCommand = try c.decodeIfPresent(String.self, forKey: .preLaunchCommand) ?? ""
        noCache = try c.decodeIfPresent(Bool.self, forKey: .noCache) ?? false
        dxvkHud = try c.decodeIfPresent(String.self, forKey: .dxvkHud) ?? ""
        dxvkFrameRate = try c.decodeIfPresent(Int.self, forKey: .dxvkFrameRate) ?? 0
        dxvkDisableMetalArgBuffers = try c.decodeIfPresent(Bool.self, forKey: .dxvkDisableMetalArgBuffers) ?? true
        dxmtHud = try c.decodeIfPresent(Bool.self, forKey: .dxmtHud) ?? false
    }
}

public enum SteamClientConfigStore {
    public static let fileName = "steam-client-config.json"

    public static func defaultURL(supportDir: URL) -> URL {
        supportDir.appendingPathComponent(fileName)
    }

    public static func load(from url: URL) -> SteamClientConfig? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(SteamClientConfig.self, from: data)
    }

    public static func save(_ config: SteamClientConfig, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: url, options: .atomic)
    }

    public static func reset(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

public struct SteamPrefixDisplaySettings: Equatable, Sendable {
    public let retinaMode: Bool
    public let dpi: Int

    public init(retinaMode: Bool, dpi: Int) {
        self.retinaMode = retinaMode
        self.dpi = dpi
    }
}

public struct SteamHostsStatus: Equatable, Sendable {
    public let detected: Bool
    public let matchedCount: Int
    public let sampleDomains: [String]
    public let markerHint: String?

    public init(
        detected: Bool,
        matchedCount: Int,
        sampleDomains: [String],
        markerHint: String?
    ) {
        self.detected = detected
        self.matchedCount = matchedCount
        self.sampleDomains = sampleDomains
        self.markerHint = markerHint
    }
}

/// Egalitarian Steam installation defaults: prefer existing containers (such as `DefaultApps`)
/// rather than silently forcing a dedicated `Steam` container, and run the normal interactive
/// `SteamSetup.exe` wizard without `/S`.
public enum SteamInstallPolicy {
    public enum DestinationMode: String, CaseIterable, Identifiable, Equatable, Sendable {
        case existingContainer
        case newContainer

        public var id: String { rawValue }
    }

    public static func defaultDestinationMode(existingPrefixPaths: [String]) -> DestinationMode {
        existingPrefixPaths.isEmpty ? .newContainer : .existingContainer
    }

    public static func preferredExistingPrefixPath(
        selectedPrefixPath: String,
        existingPrefixPaths: [String]
    ) -> String {
        let trimmedSelected = selectedPrefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSelected.isEmpty,
           let exact = existingPrefixPaths.first(where: {
               ContainerProcessMonitor.normalizePrefixPath($0) == ContainerProcessMonitor.normalizePrefixPath(trimmedSelected)
           }) {
            return exact
        }
        if let defaultApps = existingPrefixPaths.first(where: {
            URL(fileURLWithPath: $0).lastPathComponent.caseInsensitiveCompare("DefaultApps") == .orderedSame
        }) {
            return defaultApps
        }
        return existingPrefixPaths.first ?? ""
    }

    /// Builds the Wine launch arguments for `SteamSetup.exe` without silent `/S` flags.
    public static func installerArguments(setupPath: String) -> [String] {
        [setupPath]
    }
}

/// Effective CEF / WebView rendering mode resolved by the single-source-of-truth `SteamWebViewPolicy`.
///
/// Empirically verified on macOS 26 x86_64 + Wine-11.23 (`winemac.drv`) + AccelVK / DXVK:
/// - `GPUAccelWebViews=0` forces CEF 126 `--disable-gpu --disable-gpu-compositing`, rendering a
///   100% solid black window under `winemac.drv` on hardware D3D11 backends.
/// - Keeping `GPUAccelWebViews=1` + `GPUAccelWebViewsV3=1` while disabling hardware video decode
///   (`H264HWAccel=0` + `-cef-disable-hevc`, which passes `--disable-accelerated-video-decode --disable-ffmpeg-hevc`
///   to `steamwebhelper.exe`) yields zero black screens, zero flicker, and zero GPU process crashes.
public enum SteamWebViewRenderMode: String, Codable, Equatable, Sendable {
    case hardwareAcceleratedSafeVideo = "hw_compositing_sw_video"
    case hardwareAcceleratedFull = "hw_compositing_full"
    case softwareFallback = "software_fallback"
}

/// Single Source of Truth for Steam / CEF (`steamwebhelper.exe`) GPU compositing, hardware video
/// decoding, registry values, CLI flags, and stale AppDefaults cleanup across all backends.
public struct SteamWebViewPolicy: Equatable, Sendable {
    public struct RegistryDwordPair: Equatable, Sendable {
        public let name: String
        public let value: UInt32

        public init(name: String, value: UInt32) {
            self.name = name
            self.value = value
        }
    }

    public let mode: SteamWebViewRenderMode
    public let disableGPUAccelWebViews: Bool
    public let disableHardwareVideoDecode: Bool
    public let clearStaleBuiltinWebHelperOverrides: Bool
    public let registryDwordPairs: [RegistryDwordPair]
    public let cefExtraArgs: [String]

    public init(
        mode: SteamWebViewRenderMode,
        disableGPUAccelWebViews: Bool,
        disableHardwareVideoDecode: Bool,
        clearStaleBuiltinWebHelperOverrides: Bool,
        cefExtraArgs: [String]
    ) {
        self.mode = mode
        self.disableGPUAccelWebViews = disableGPUAccelWebViews
        self.disableHardwareVideoDecode = disableHardwareVideoDecode
        self.clearStaleBuiltinWebHelperOverrides = clearStaleBuiltinWebHelperOverrides
        let gpuFlag: UInt32 = disableGPUAccelWebViews ? 0 : 1
        let h264Flag: UInt32 = disableHardwareVideoDecode ? 0 : 1
        self.registryDwordPairs = [
            RegistryDwordPair(name: "GPUAccelWebViews", value: gpuFlag),
            RegistryDwordPair(name: "GPUAccelWebViewsV3", value: gpuFlag),
            RegistryDwordPair(name: "H264HWAccel", value: h264Flag),
        ]
        self.cefExtraArgs = cefExtraArgs
    }

    /// Resolves the canonical Steam WebView policy for `(backend, antiFlickerEnabled)`.
    public static func resolve(
        backend: GraphicsBackendKind,
        antiFlickerEnabled: Bool
    ) -> SteamWebViewPolicy {
        switch backend {
        case .accelvk, .nvidiaNVK, .dxvk, .d3dmetal, .dxmt:
            if antiFlickerEnabled {
                return SteamWebViewPolicy(
                    mode: .hardwareAcceleratedSafeVideo,
                    disableGPUAccelWebViews: false,
                    disableHardwareVideoDecode: true,
                    clearStaleBuiltinWebHelperOverrides: true,
                    cefExtraArgs: ["-cef-disable-hevc"]
                )
            }
            return SteamWebViewPolicy(
                mode: .hardwareAcceleratedFull,
                disableGPUAccelWebViews: false,
                disableHardwareVideoDecode: false,
                clearStaleBuiltinWebHelperOverrides: true,
                cefExtraArgs: []
            )
        case .wine:
            if antiFlickerEnabled {
                return SteamWebViewPolicy(
                    mode: .softwareFallback,
                    disableGPUAccelWebViews: true,
                    disableHardwareVideoDecode: true,
                    clearStaleBuiltinWebHelperOverrides: false,
                    cefExtraArgs: ["-cef-disable-hevc"]
                )
            }
            return SteamWebViewPolicy(
                mode: .hardwareAcceleratedFull,
                disableGPUAccelWebViews: false,
                disableHardwareVideoDecode: false,
                clearStaleBuiltinWebHelperOverrides: true,
                cefExtraArgs: []
            )
        }
    }

    public func summaryLabel(isChinese: Bool) -> String {
        switch mode {
        case .hardwareAcceleratedSafeVideo:
            return isChinese
                ? "GPU 合成开启 + 禁用视频硬解（H264HWAccel=0 + -cef-disable-hevc）"
                : "GPU Compositing + Software Video Decode (H264HWAccel=0, -cef-disable-hevc)"
        case .hardwareAcceleratedFull:
            return isChinese
                ? "完整 GPU 硬件加速（GPUAccelWebViews=1, H264HWAccel=1）"
                : "Full GPU Acceleration (GPUAccelWebViews=1, H264HWAccel=1)"
        case .softwareFallback:
            return isChinese
                ? "WineD3D 软件回退（GPUAccelWebViews=0, H264HWAccel=0）"
                : "WineD3D Software Fallback (GPUAccelWebViews=0, H264HWAccel=0)"
        }
    }
}

public struct SteamWebViewPolicyApplyResult: Equatable, Sendable {
    public let policy: SteamWebViewPolicy
    public let usedWineRegistryCommand: Bool
    public let clearedStaleBuiltinOverrides: [String]
    public let didModifyRegistry: Bool

    public init(
        policy: SteamWebViewPolicy,
        usedWineRegistryCommand: Bool,
        clearedStaleBuiltinOverrides: [String],
        didModifyRegistry: Bool
    ) {
        self.policy = policy
        self.usedWineRegistryCommand = usedWineRegistryCommand
        self.clearedStaleBuiltinOverrides = clearedStaleBuiltinOverrides
        self.didModifyRegistry = didModifyRegistry
    }
}

/// Unified transactional applier for `SteamWebViewPolicy`.
/// Enforces live-`wineserver` safety: when the prefix has a live `wineserver`, updates MUST go
/// through `wine reg add/delete` (refusing unsafe direct `user.reg` text overwrites that would
/// race with `wineserver`'s in-memory registry hive).
public enum SteamWebViewPolicyApplier {
    @discardableResult
    public static func apply(
        _ policy: SteamWebViewPolicy,
        prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil,
        isPrefixOnline: ((String) -> Bool)? = nil
    ) throws -> SteamWebViewPolicyApplyResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let online = (isPrefixOnline ?? WineRegistryCommandRunner.isPrefixOnline)(root.path)
            let userRegURL = root.appendingPathComponent("user.reg")
            let existingText = WineRegistryEditor.readRegistryFileIfExists(at: userRegURL)
            let staleOverrides = policy.clearStaleBuiltinWebHelperOverrides
                ? SteamIsolationManager.staleBuiltinSteamWebHelperOverrideKeys(in: existingText)
                : []

            let alreadyMatches = !existingText.isEmpty
                && staleOverrides.isEmpty
                && registryMatches(policy: policy, in: existingText)
            if alreadyMatches {
                return SteamWebViewPolicyApplyResult(
                    policy: policy,
                    usedWineRegistryCommand: false,
                    clearedStaleBuiltinOverrides: [],
                    didModifyRegistry: false
                )
            }

            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.steamWebViewPolicyPlan(
                    policy: policy,
                    clearStaleBuiltinStems: staleOverrides,
                    flushWithWineserver: !online
                )
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if result.succeeded {
                    return SteamWebViewPolicyApplyResult(
                        policy: policy,
                        usedWineRegistryCommand: true,
                        clearedStaleBuiltinOverrides: staleOverrides,
                        didModifyRegistry: true
                    )
                }
                if online || WineRegistryCommandRunner.isPrefixOnline(root.path) {
                    throw WineRegistryError.registryCommandFailedWhileOnline(
                        prefixPath: root.path,
                        exitCode: result.lastExitCode,
                        stderr: result.stderr
                    )
                }
            } else if online {
                throw WineRegistryError.activeWineserverRequiresEngine(prefixPath: root.path)
            }

            try WineRegistryEditor.updateRegistryFile(at: userRegURL, createIfMissing: true) { existing in
                var text = WineRegistryEditor.applySectionMutations(
                    in: existing,
                    section: SteamIsolationManager.valveSteamSection,
                    updates: policy.registryDwordPairs.map { pair in
                        ("\"\(pair.name)\"", String(format: "dword:%08x", pair.value))
                    }
                )
                if !staleOverrides.isEmpty {
                    text = WineRegistryEditor.applySectionMutations(
                        in: text,
                        section: SteamIsolationManager.appDefaultsSection,
                        updates: [],
                        removals: Set(staleOverrides.map { "\"\($0)\"" })
                    )
                }
                return text
            }
            return SteamWebViewPolicyApplyResult(
                policy: policy,
                usedWineRegistryCommand: false,
                clearedStaleBuiltinOverrides: staleOverrides,
                didModifyRegistry: true
            )
        }
    }

    public static func registryMatches(policy: SteamWebViewPolicy, in userReg: String) -> Bool {
        for pair in policy.registryDwordPairs {
            guard let raw = WineRegistryEditor.readRegValue(
                in: userReg,
                section: SteamIsolationManager.valveSteamSection,
                key: "\"\(pair.name)\""
            ) else {
                return false
            }
            let expected = String(format: "dword:%08x", pair.value)
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != expected {
                return false
            }
        }
        return true
    }
}

public enum SteamCompat {
    public static let antiFlickerArguments: [String] = [
        "-cef-disable-gpu",
        "-cef-disable-gpu-compositing",
    ]

    private static let loopbackNoProxyEntries: [String] = [
        "localhost",
        "127.0.0.1",
        "[::1]",
        "*.local",
        "<local>",
    ]

    public static let proxyEnvironmentKeys: [String] = [
        "http_proxy",
        "https_proxy",
        "all_proxy",
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
    ]

    /// Actively strips inherited host proxy variables from Wine child process environments so
    /// local loopback services (e.g. `http://localhost:<port>`) are never hijacked by a host proxy.
    public static func stripInheritedProxyEnvironment(from env: inout [String: String]) {
        for key in proxyEnvironmentKeys {
            env.removeValue(forKey: key)
        }
    }

    private static let steamHostSuffixes: [String] = [
        "steampowered.com",
        "steamcommunity.com",
        "steamstatic.com",
        "steamcontent.com",
        "steamusercontent.com",
    ]

    public static func isSteamExecutable(_ exePath: String) -> Bool {
        let normalized = exePath.replacingOccurrences(of: "\\", with: "/")
        let base = URL(fileURLWithPath: normalized).lastPathComponent.lowercased()
        return base == "steam.exe"
    }

    /// Returns whether Steam CEF `-cef-disable-gpu` / `-cef-disable-gpu-compositing` CLI flags should be applied.
    /// CrossOver 26.3's pure registry policy (`HKCU\Software\Valve\Steam\GPUAccelWebViews=0`) supersedes
    /// `-cef-disable-gpu*` CLI flags across all backends and avoids CEF 126 solid black windows, so this
    /// always returns `false`.
    public static func shouldApplyAntiFlicker(
        forBackend backend: GraphicsBackendKind,
        antiFlickerEnabled: Bool,
        dxvkIsolated: Bool
    ) -> Bool {
        return false
    }

    /// Resolves whether `HKCU\Software\Valve\Steam\GPUAccelWebViews` / `GPUAccelWebViewsV3`
    /// should be disabled (`0`) or enabled (`1`).
    /// On D3D11 FL11+ hardware backends (AccelVK/DXVK/D3DMetal/DXMT), disabling GPU acceleration
    /// forces CEF 126 into `--disable-gpu-compositing` software compositing, which renders a solid
    /// black window under `wine-11.23` `winemac.drv`, so GPU acceleration must remain enabled (`false`).
    public static func shouldDisableGPUAccelWebViews(
        forBackend backend: GraphicsBackendKind,
        antiFlickerEnabled: Bool
    ) -> Bool {
        SteamWebViewPolicy.resolve(
            backend: backend,
            antiFlickerEnabled: antiFlickerEnabled
        ).disableGPUAccelWebViews
    }

    /// Returns `true` when `steamwebhelper.exe` must NOT be forced onto Wine builtin
    /// `wined3d` (`AppDefaults\steamwebhelper.exe\DllOverrides` = `"builtin"`).
    /// On hardware D3D11 FL11+ backends (`GPUAccelWebViews=1`), forcing `steamwebhelper.exe`
    /// to builtin `wined3d` GL 4.1 (`vs_4_1`/`ps_4_1`) causes ANGLE D3D11 `CreateQuery`
    /// (`HRESULT 0x8876086A`) crash loops and CEF 126 solid black windows under `winemac.drv`.
    public static func shouldClearBuiltinWebHelperOverrides(
        forBackend backend: GraphicsBackendKind,
        antiFlickerEnabled: Bool = true
    ) -> Bool {
        SteamWebViewPolicy.resolve(
            backend: backend,
            antiFlickerEnabled: antiFlickerEnabled
        ).clearStaleBuiltinWebHelperOverrides
    }

    /// Applies `SteamWebViewPolicy.cefExtraArgs` (e.g. `-cef-disable-hevc`) to `steam.exe`
    /// arguments without duplicating flags and always keeping `-applaunch` tail intact.
    public static func applyWebViewPolicyArgs(
        exePath: String,
        args: [String],
        policy: SteamWebViewPolicy
    ) -> [String] {
        guard isSteamExecutable(exePath) else { return args }
        var out = args
        for flag in policy.cefExtraArgs {
            if out.contains(where: { $0.caseInsensitiveCompare(flag) == .orderedSame }) {
                continue
            }
            if let appLaunchIdx = out.firstIndex(where: { $0.lowercased() == "-applaunch" }) {
                out.insert(flag, at: appLaunchIdx)
            } else {
                out.append(flag)
            }
        }
        return out
    }

    /// Pure parser detecting whether macOS native `steam_osx` is present in `ps` output.
    public static func isNativeMacOSSteamRunning(inProcessListing psOutput: String) -> Bool {
        for rawLine in psOutput.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let low = trimmed.lowercased()
            if low.contains("/steam_osx") || low == "steam_osx" || low.hasSuffix(" steam_osx") {
                return true
            }
        }
        return false
    }

    /// Checks whether the host macOS native Steam (`steam_osx`) process is currently running.
    public static func detectNativeMacOSSteamRunning() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-x", "steam_osx"]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Resolves the effective graphics backend for `steam.exe`.
    /// WineD3D OpenGL (`backend == .wine`) fails ANGLE D3D11 `CreateQuery` (`HRESULT 0x8876086A`)
    /// and CEF 126 software compositing renders solid black under `winemac.drv`, so when `steam.exe`
    /// requests `.wine` and a working D3D11 FL11+ layer is installed, promote the launch backend
    /// automatically to prevent black windows and GPU crash loops.
    public static func resolveEffectiveSteamBackend(
        requested: GraphicsBackendKind,
        hasAMDRDNA: Bool,
        accelVKInstalled: Bool,
        dxvkUpstreamInstalled: Bool,
        d3dMetalAvailable: Bool,
        dxvkInstalled: Bool,
        dxmtInstalled: Bool,
        hasNVIDIAGPU: Bool = false,
        nvidiaNVKReady: Bool = false,
        preferredDiscreteVendor: String? = nil
    ) -> (effective: GraphicsBackendKind, promotionReason: String?) {
        _ = dxvkInstalled
        _ = dxmtInstalled
        let preferNVKFirst = preferredDiscreteVendor?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "0x10de"
        if requested == .dxvk || requested == .dxmt {
            let fallbackReason = "Legacy \(requested.rawValue.uppercased()) backend has no isolated WINEDLLPATH loader on x86_64 macOS Wine"
            if preferNVKFirst && hasNVIDIAGPU && nvidiaNVKReady {
                return (.nvidiaNVK, fallbackReason)
            }
            if hasAMDRDNA && accelVKInstalled && dxvkUpstreamInstalled {
                return (.accelvk, fallbackReason)
            }
            if hasNVIDIAGPU && nvidiaNVKReady {
                return (.nvidiaNVK, fallbackReason)
            }
            if d3dMetalAvailable {
                return (.d3dmetal, fallbackReason)
            }
            return (.wine, fallbackReason)
        }
        guard requested == .wine else {
            return (requested, nil)
        }
        let reason = "WineD3D GL triggers ANGLE D3D11 CreateQuery (0x8876086A) crash and CEF 126 software compositing renders solid black under winemac.drv"
        if preferNVKFirst && hasNVIDIAGPU && nvidiaNVKReady {
            return (.nvidiaNVK, reason)
        }
        if hasAMDRDNA && accelVKInstalled && dxvkUpstreamInstalled {
            return (.accelvk, reason)
        }
        if hasNVIDIAGPU && nvidiaNVKReady {
            return (.nvidiaNVK, reason)
        }
        if d3dMetalAvailable {
            return (.d3dmetal, reason)
        }
        return (.wine, nil)
    }

    public static func desktopScalingFactor(forDPI dpi: Int) -> String {
        let effectiveDPI = max(96, dpi)
        let raw = max(1.0, min(4.0, Double(effectiveDPI) / 96.0))
        let rounded = (raw * 100.0).rounded() / 100.0
        var str = String(format: "%.2f", rounded)
        while str.contains(".") && str.hasSuffix("0") {
            str.removeLast()
        }
        if str.hasSuffix(".") {
            str.append("0")
        }
        if !str.contains(".") {
            str.append(".0")
        }
        return str
    }

    /// Resolves the `-forcedesktopscaling` factor for `steam.exe`, or `nil` when scaling should be omitted.
    ///
    /// In `.auto` mode, high-DPI scaling derived from container `prefixDPI` / `retinaEnabled` is gated
    /// on `hostDisplayIsHiDPI` so a `RetinaMode="Y"` / `LogPixels=144` container running on a live 1x
    /// non-HiDPI display falls back to native 1.0x without injecting `-forcedesktopscaling 1.5`.
    /// Explicit manual scale modes (non-`.auto`) are always honored verbatim regardless of host HiDPI state.
    public static func resolveDesktopScalingFactor(
        scaleMode: SteamUIScaleMode,
        retinaEnabled: Bool,
        prefixDPI: Int,
        hostDisplayIsHiDPI: Bool = true
    ) -> String? {
        switch scaleMode {
        case .scale1_0:
            return nil
        case .scale1_25:
            return "1.25"
        case .scale1_5:
            return "1.5"
        case .scale1_75:
            return "1.75"
        case .scale2_0:
            return "2.0"
        case .auto:
            guard hostDisplayIsHiDPI else {
                return nil
            }
            if prefixDPI > 96 {
                return desktopScalingFactor(forDPI: prefixDPI)
            }
            if retinaEnabled {
                return "2.0"
            }
            return nil
        }
    }

    /// Resolves the explicit Steam desktop UI scaling factor (passed to both
    /// `STEAM_FORCE_DESKTOPUI_SCALING` and `-forcedesktopscaling`).
    /// Unlike `resolveDesktopScalingFactor`, `.scale1_0` returns `"1.0"` so Steam
    /// is forced to 1.0x even inside a Retina / 144-DPI Wine container.
    ///
    /// In `.auto` mode, returns `nil` on a 1x non-HiDPI host display (`hostDisplayIsHiDPI == false`)
    /// so Steam uses native 1.0x scaling alongside `MacDrvInputShim`'s 1x `LogPixels=96` fallback,
    /// while true HiDPI displays keep the existing `prefixDPI` / `retinaEnabled` derivation and
    /// explicit manual scale modes remain untouched.
    public static func resolveExplicitScalingValue(
        scaleMode: SteamUIScaleMode,
        retinaEnabled: Bool,
        prefixDPI: Int,
        hostDisplayIsHiDPI: Bool = true
    ) -> String? {
        switch scaleMode {
        case .scale1_0:
            return "1.0"
        case .scale1_25:
            return "1.25"
        case .scale1_5:
            return "1.5"
        case .scale1_75:
            return "1.75"
        case .scale2_0:
            return "2.0"
        case .auto:
            guard hostDisplayIsHiDPI else {
                return nil
            }
            if prefixDPI > 96 {
                return desktopScalingFactor(forDPI: prefixDPI)
            }
            if retinaEnabled {
                return "2.0"
            }
            return nil
        }
    }

    /// Resolves and injects BOTH `STEAM_FORCE_DESKTOPUI_SCALING` in environment AND
    /// `-forcedesktopscaling <factor>` in arguments for `steam.exe` without duplicating flags.
    /// Honors explicit user `-forcedesktopscaling` args or `STEAM_FORCE_DESKTOPUI_SCALING` env.
    /// In `.auto` mode, `hostDisplayIsHiDPI` gates high-DPI derivation so 1x displays do not
    /// receive forced 1.5x/2.0x scaling from a container's Retina registry settings.
    public static func resolveSteamScalingEnvironment(
        exePath: String,
        existingArgs: [String],
        existingEnv: [String: String],
        scaleMode: SteamUIScaleMode,
        retinaEnabled: Bool,
        prefixDPI: Int,
        hostDisplayIsHiDPI: Bool = true
    ) -> (env: [String: String], args: [String], resolvedFactor: String?) {
        guard isSteamExecutable(exePath) else {
            return (env: existingEnv, args: existingArgs, resolvedFactor: nil)
        }

        var outEnv = existingEnv
        var outArgs = existingArgs

        let existingArgScale = extractForcedDesktopScalingArg(from: existingArgs)
        let rawEnvScale = existingEnv["STEAM_FORCE_DESKTOPUI_SCALING"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let existingEnvScale = (rawEnvScale?.isEmpty == false) ? rawEnvScale : nil

        if existingArgScale.present {
            let resolved = existingArgScale.value
                ?? existingEnvScale
                ?? resolveExplicitScalingValue(
                    scaleMode: scaleMode,
                    retinaEnabled: retinaEnabled,
                    prefixDPI: prefixDPI,
                    hostDisplayIsHiDPI: hostDisplayIsHiDPI
                )
            if existingEnvScale == nil, let resolved {
                outEnv["STEAM_FORCE_DESKTOPUI_SCALING"] = resolved
            }
            return (env: outEnv, args: outArgs, resolvedFactor: resolved)
        }

        let resolved = existingEnvScale
            ?? resolveExplicitScalingValue(
                scaleMode: scaleMode,
                retinaEnabled: retinaEnabled,
                prefixDPI: prefixDPI,
                hostDisplayIsHiDPI: hostDisplayIsHiDPI
            )

        guard let factor = resolved else {
            return (env: outEnv, args: outArgs, resolvedFactor: nil)
        }

        outEnv["STEAM_FORCE_DESKTOPUI_SCALING"] = factor
        insertForcedDesktopScaling(factor, into: &outArgs)
        return (env: outEnv, args: outArgs, resolvedFactor: factor)
    }

    private static func extractForcedDesktopScalingArg(from args: [String]) -> (present: Bool, value: String?) {
        for idx in args.indices {
            let low = args[idx].lowercased()
            if low == "-forcedesktopscaling" {
                let nextIdx = args.index(after: idx)
                if nextIdx < args.endIndex {
                    let val = args[nextIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !val.isEmpty && !val.hasPrefix("-") {
                        return (true, val)
                    }
                }
                return (true, nil)
            }
            if low.hasPrefix("-forcedesktopscaling=") {
                let val = String(args[idx].dropFirst("-forcedesktopscaling=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (true, val.isEmpty ? nil : val)
            }
        }
        return (false, nil)
    }

    private static func insertForcedDesktopScaling(_ factor: String, into args: inout [String]) {
        if let appLaunchIdx = args.firstIndex(where: { $0.lowercased() == "-applaunch" }) {
            args.insert(contentsOf: ["-forcedesktopscaling", factor], at: appLaunchIdx)
        } else {
            args.append("-forcedesktopscaling")
            args.append(factor)
        }
    }

    /// Maps an explicit Steam UI scaling mode (> 1.0x) to the Windows `LogPixels` DPI value
    /// read by Windows `steamwebhelper.exe` (CEF `--device-scale-factor`).
    /// Returns `nil` for `.scale1_0` (handled via `-disablehighdpi`) and `.auto` (keeps existing prefix DPI).
    public static func targetDPI(for scaleMode: SteamUIScaleMode) -> Int? {
        switch scaleMode {
        case .scale1_25: return 120
        case .scale1_5: return 144
        case .scale1_75: return 168
        case .scale2_0: return 192
        case .scale1_0, .auto: return nil
        }
    }

    /// Returns `true` when Windows `steam.exe` should receive `-disablehighdpi` so
    /// `steamclient64.dll` launches `steamwebhelper.exe` with `--force-device-scale-factor=1`
    /// even inside a Retina / high-DPI Wine container.
    public static func shouldDisableHighDPI(
        scaleMode: SteamUIScaleMode,
        resolvedFactor: String?
    ) -> Bool {
        if scaleMode == .scale1_0 {
            return true
        }
        guard let raw = resolvedFactor?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = Double(raw) else {
            return false
        }
        return parsed <= 1.0 + 0.001
    }

    /// Injects `-disablehighdpi` for Windows `steam.exe` when 1.0x scaling is requested,
    /// keeping `-applaunch` tail arguments intact and avoiding duplicates.
    public static func applyWindowsHighDPIScalingArgs(
        exePath: String,
        args: [String],
        scaleMode: SteamUIScaleMode,
        resolvedFactor: String?
    ) -> [String] {
        guard isSteamExecutable(exePath),
              shouldDisableHighDPI(scaleMode: scaleMode, resolvedFactor: resolvedFactor) else {
            return args
        }
        if args.contains(where: { $0.lowercased() == "-disablehighdpi" }) {
            return args
        }
        var out = args
        if let appLaunchIdx = out.firstIndex(where: { $0.lowercased() == "-applaunch" }) {
            out.insert("-disablehighdpi", at: appLaunchIdx)
        } else {
            out.append("-disablehighdpi")
        }
        return out
    }

    /// Parses `RetinaMode` and `LogPixels` directly from a Wine prefix `user.reg` text.
    public static func parsePrefixDisplaySettings(userReg: String) -> SteamPrefixDisplaySettings {
        let rawRetina = WineRegistryEditor.readRegValue(
            in: userReg,
            section: "[Software\\\\Wine\\\\Mac Driver]",
            key: "\"RetinaMode\""
        )?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            .lowercased()
        let retinaEnabled = rawRetina == "y" || rawRetina == "yes" || rawRetina == "1" || rawRetina == "true"

        let parseLogPixels: (String) -> Int? = { section in
            guard let raw = WineRegistryEditor.readRegValue(in: userReg, section: section, key: "\"LogPixels\"") else {
                return nil
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("dword:") else { return nil }
            let hex = String(trimmed.dropFirst("dword:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Int(hex, radix: 16), value >= 48 && value <= 480 else { return nil }
            return value
        }
        let dpi = parseLogPixels("[Control Panel\\\\Desktop]")
            ?? parseLogPixels("[Software\\\\Wine\\\\Fonts]")
            ?? 96
        return SteamPrefixDisplaySettings(retinaMode: retinaEnabled, dpi: dpi)
    }

    /// Reads `RetinaMode` and `LogPixels` directly from `<prefixPath>/user.reg` on disk.
    public static func readPrefixDisplaySettings(prefixPath: String) -> SteamPrefixDisplaySettings? {
        let userRegURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent("user.reg")
        let text = WineRegistryEditor.readRegistryFileIfExists(at: userRegURL)
        guard !text.isEmpty else {
            return nil
        }
        return parsePrefixDisplaySettings(userReg: text)
    }

    public static func mergeSteamLaunchArguments(
        exePath: String,
        existingArgs: [String],
        antiFlickerEnabled: Bool,
        retinaEnabled: Bool,
        prefixDPI: Int,
        uiScaleMode: SteamUIScaleMode = .auto,
        hostDisplayIsHiDPI: Bool = true
    ) -> [String] {
        guard isSteamExecutable(exePath) else { return existingArgs }
        var out = existingArgs
        let lowerSet = Set(existingArgs.map { $0.lowercased() })

        if antiFlickerEnabled {
            for flag in antiFlickerArguments where !lowerSet.contains(flag.lowercased()) {
                out.append(flag)
            }
        }

        if let scaleFactor = resolveDesktopScalingFactor(
            scaleMode: uiScaleMode,
            retinaEnabled: retinaEnabled,
            prefixDPI: prefixDPI,
            hostDisplayIsHiDPI: hostDisplayIsHiDPI
        ) {
            let hasScaling = existingArgs.contains(where: {
                let low = $0.lowercased()
                return low == "-forcedesktopscaling" || low.hasPrefix("-forcedesktopscaling=")
            })
            if !hasScaling {
                // Insert before `-applaunch` if present so Steam treats it as a client flag instead of forwarding it to the game.
                if let appLaunchIdx = out.firstIndex(where: { $0.lowercased() == "-applaunch" }) {
                    out.insert(contentsOf: ["-forcedesktopscaling", scaleFactor], at: appLaunchIdx)
                } else {
                    out.append("-forcedesktopscaling")
                    out.append(scaleFactor)
                }
            }
        }
        return out
    }

    public static func ensureLoopbackNoProxy(
        in env: inout [String: String],
        extraExceptions: [String] = []
    ) {
        let hasProxy = proxyEnvironmentKeys.contains { key in
            guard let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !val.isEmpty
        }
        guard hasProxy else { return }

        let merged = mergeNoProxyList(
            existing: env["NO_PROXY"] ?? env["no_proxy"] ?? "",
            extraExceptions: extraExceptions
        )
        env["NO_PROXY"] = merged
        env["no_proxy"] = merged
    }

    public static func mergeNoProxyList(existing: String, extraExceptions: [String] = []) -> String {
        var entries = existing
            .split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set(entries.map { $0.lowercased() })
        for host in loopbackNoProxyEntries + extraExceptions {
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed.lowercased()) else { continue }
            entries.append(trimmed)
            seen.insert(trimmed.lowercased())
        }
        return entries.joined(separator: ",")
    }

    public static func inspectHostsFile(atPath path: String = "/etc/hosts") -> SteamHostsStatus {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            return SteamHostsStatus(detected: false, matchedCount: 0, sampleDomains: [], markerHint: nil)
        }
        return inspectHostsText(text)
    }

    public static func inspectHostsText(_ text: String) -> SteamHostsStatus {
        var matchedDomains: [String] = []
        var seen = Set<String>()
        var markerHint: String? = nil

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#") {
                if markerHint == nil {
                    if trimmed.localizedCaseInsensitiveContains("S302") {
                        markerHint = "Steam302 (#S302)"
                    } else if trimmed.localizedCaseInsensitiveContains("WattToolkit") || trimmed.localizedCaseInsensitiveContains("Steam++") {
                        markerHint = "Watt Toolkit / Steam++"
                    }
                }
                continue
            }

            let commentSplit = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let body = String(commentSplit[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            if markerHint == nil, commentSplit.count > 1 {
                let comment = String(commentSplit[1])
                if comment.localizedCaseInsensitiveContains("S302") {
                    markerHint = "Steam302 (#S302)"
                } else if comment.localizedCaseInsensitiveContains("Watt") || comment.localizedCaseInsensitiveContains("Steam++") {
                    markerHint = "Watt Toolkit / Steam++"
                }
            }

            let tokens = body.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard tokens.count >= 2 else { continue }
            let ip = tokens[0]
            guard ip == "127.0.0.1" || ip == "::1" else { continue }
            for host in tokens.dropFirst() {
                let low = host.lowercased()
                if steamHostSuffixes.contains(where: { low == $0 || low.hasSuffix(".\($0)") }) {
                    if seen.insert(low).inserted {
                        matchedDomains.append(low)
                    }
                }
            }
        }

        return SteamHostsStatus(
            detected: !matchedDomains.isEmpty,
            matchedCount: matchedDomains.count,
            sampleDomains: Array(matchedDomains.prefix(4)),
            markerHint: markerHint
        )
    }
}
