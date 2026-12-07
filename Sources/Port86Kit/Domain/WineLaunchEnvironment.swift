import Foundation

public struct WineDirectLaunchInput: Equatable, Sendable {
    public let backend: GraphicsBackendKind
    public let wineRoot: String
    public let frameworksDir: String?
    public let prefixPath: String
    public let accelVKDir: String?
    public let vkd3dCacheDir: String?
    public let d3dMetalRuntimeDir: String?
    public let locale: String
    public let userDLLOverrides: [String: String]
    public let userEnv: [String: String]
    public let baseEnv: [String: String]
    public let hudEnabled: Bool
    public let msync: Bool
    public let esync: Bool
    public let dxvkDisableMetalArgBuffers: Bool
    public let dxvkHud: String
    public let dxvkFrameRate: Int
    public let dxmtHud: Bool
    public let isElectronOrChromium: Bool

    public init(
        backend: GraphicsBackendKind,
        wineRoot: String,
        frameworksDir: String? = nil,
        prefixPath: String,
        accelVKDir: String? = nil,
        vkd3dCacheDir: String? = nil,
        d3dMetalRuntimeDir: String? = nil,
        locale: String = "zh_CN.UTF-8",
        userDLLOverrides: [String: String] = [:],
        userEnv: [String: String] = [:],
        baseEnv: [String: String] = [:],
        hudEnabled: Bool = false,
        msync: Bool = false,
        esync: Bool = false,
        dxvkDisableMetalArgBuffers: Bool = true,
        dxvkHud: String = "",
        dxvkFrameRate: Int = 0,
        dxmtHud: Bool = false,
        isElectronOrChromium: Bool = false
    ) {
        self.backend = backend
        self.wineRoot = wineRoot
        self.frameworksDir = frameworksDir
        self.prefixPath = prefixPath
        self.accelVKDir = accelVKDir
        self.vkd3dCacheDir = vkd3dCacheDir
        self.d3dMetalRuntimeDir = d3dMetalRuntimeDir
        self.locale = locale
        self.userDLLOverrides = userDLLOverrides
        self.userEnv = userEnv
        self.baseEnv = baseEnv
        self.hudEnabled = hudEnabled
        self.msync = msync
        self.esync = esync
        self.dxvkDisableMetalArgBuffers = dxvkDisableMetalArgBuffers
        self.dxvkHud = dxvkHud
        self.dxvkFrameRate = dxvkFrameRate
        self.dxmtHud = dxmtHud
        self.isElectronOrChromium = isElectronOrChromium
    }
}

public enum WineLaunchEnvironment {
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
        ("winevulkan", ""),
        ("vulkan-1", ""),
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

    public static let d3dMetalModeDefaultOverrides: [(dll: String, mode: String)] = [
        ("d3d12", "n"),
        ("d3d12core", "n"),
        ("dxgi", "n"),
        ("d3d11", "n"),
        ("d3d10", "n"),
        ("d3d10_1", "n"),
        ("d3d10core", "n"),
    ]

    public static func mergeDLLOverrides(
        defaults: [(dll: String, mode: String)],
        userMap: [String: String],
        existingEnvValue: String?
    ) -> String {
        var entries: [(dll: String, mode: String)] = []
        var seen = Set<String>()

        // 1. Preserve explicit user overrides from existing WINEDLLOVERRIDES env first.
        if let existingEnvValue, !existingEnvValue.isEmpty {
            for raw in existingEnvValue.split(separator: ";") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let parts = trimmed.split(separator: "=", maxSplits: 1)
                let names = parts[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                let mode = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "n"
                for name in names where !name.isEmpty {
                    let key = name.lowercased()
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
            let key = trimmedName.lowercased()
            if let idx = entries.firstIndex(where: { $0.dll.lowercased() == key }) {
                entries[idx] = (trimmedName, mode)
            } else {
                seen.insert(key)
                entries.append((trimmedName, mode))
            }
        }

        // 3. Append backend defaults for any DLL not explicitly configured by the user.
        for item in defaults {
            let key = item.dll.lowercased()
            if seen.insert(key).inserted {
                entries.append(item)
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
        existingFallback: String?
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
            if backend != .accelvk && backend != .wine {
                let mvkDir = URL(fileURLWithPath: frameworksDir).appendingPathComponent("moltenvkcx").path
                appendUnique(mvkDir)
            }
        }

        if let existingFallback, !existingFallback.isEmpty {
            for item in existingFallback.split(separator: ":").map(String.init) {
                if backend == .accelvk && item.localizedCaseInsensitiveContains("moltenvk") {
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

    public static func build(_ input: WineDirectLaunchInput) -> [String: String] {
        var env = input.baseEnv
        env["WINEPREFIX"] = input.prefixPath
        env["WINEARCH"] = env["WINEARCH"] ?? "win64"

        let locale = input.locale.trimmingCharacters(in: .whitespacesAndNewlines)
        if !locale.isEmpty {
            env["LANG"] = locale
            env["LC_ALL"] = locale
        }

        if input.msync {
            env["WINEMSYNC"] = "1"
        }
        if input.esync {
            env["WINEESYNC"] = "1"
        }
        if input.isElectronOrChromium {
            env["ELECTRON_NO_ATTACH_CONSOLE"] = "1"
        }

        // Clean backend-specific variables from inherited env first.
        env.removeValue(forKey: "VK_ICD_FILENAMES")
        env.removeValue(forKey: "VK_DRIVER_FILES")
        env.removeValue(forKey: "ACCELVK_WSI_STATS")

        var defaultOverrides: [(dll: String, mode: String)] = []
        switch input.backend {
        case .wine:
            defaultOverrides = wineModeDefaultOverrides
            // Keep WineD3D strictly on OpenGL/software path so it never pulls MoltenVK in `.wine` mode.
            if env["WINE_D3D_CONFIG"] == nil && input.userEnv["WINE_D3D_CONFIG"] == nil {
                env["WINE_D3D_CONFIG"] = "renderer=gl"
            }
        case .accelvk:
            defaultOverrides = accelVKModeDefaultOverrides
            if let accelDir = input.accelVKDir, !accelDir.isEmpty {
                let icd = URL(fileURLWithPath: accelDir).appendingPathComponent("accelvk_icd.json").path
                env["VK_ICD_FILENAMES"] = icd
                env["VK_DRIVER_FILES"] = icd
            }
            if let cacheDir = input.vkd3dCacheDir, !cacheDir.isEmpty {
                env["VKD3D_SHADER_CACHE_PATH"] = cacheDir
            }
            if input.hudEnabled {
                env["ACCELVK_WSI_STATS"] = "1"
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
            if input.hudEnabled {
                env["MTL_HUD_ENABLED"] = "1"
            }
        case .dxvk:
            defaultOverrides = [
                ("dxgi", "n"),
                ("d3d11", "n"),
                ("d3d10core", "n"),
                ("d3d9", "n"),
            ]
            env["MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS"] = input.dxvkDisableMetalArgBuffers ? "0" : "1"
            let hud = input.dxvkHud.trimmingCharacters(in: .whitespacesAndNewlines)
            if !hud.isEmpty { env["DXVK_HUD"] = hud }
            if input.dxvkFrameRate > 0 { env["DXVK_FRAME_RATE"] = "\(input.dxvkFrameRate)" }
        case .dxmt:
            defaultOverrides = [
                ("dxgi", "n"),
                ("d3d11", "n"),
                ("d3d10core", "n"),
            ]
            if input.dxmtHud {
                env["DXMT_HUD"] = "1"
                env["MTL_HUD_ENABLED"] = "1"
            }
        }

        // Apply user custom environment variables (except WINEDLLOVERRIDES which is merged below).
        for (k, v) in input.userEnv where k != "WINEDLLOVERRIDES" && !k.isEmpty {
            env[k] = v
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

        env["WINEDLLOVERRIDES"] = mergeDLLOverrides(
            defaults: defaultOverrides,
            userMap: input.userDLLOverrides,
            existingEnvValue: input.userEnv["WINEDLLOVERRIDES"]
        )

        env["DYLD_FALLBACK_LIBRARY_PATH"] = buildDYLDLibraryPath(
            backend: input.backend,
            wineRoot: input.wineRoot,
            frameworksDir: input.frameworksDir,
            accelVKDir: input.accelVKDir,
            d3dMetalRuntimeDir: input.d3dMetalRuntimeDir,
            existingFallback: env["DYLD_FALLBACK_LIBRARY_PATH"]
        )

        // Ensure Steam302 / loopback reverse-proxy domains bypass HTTP proxies.
        SteamCompat.ensureLoopbackNoProxy(in: &env)

        return env
    }
}
