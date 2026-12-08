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
    public let deferAccelVKBaseOverridesToRegistry: Bool?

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
        isElectronOrChromium: Bool = false,
        deferAccelVKBaseOverridesToRegistry: Bool? = nil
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
        self.deferAccelVKBaseOverridesToRegistry = deferAccelVKBaseOverridesToRegistry
    }
}

public enum WineLaunchEnvironment {
    /// Standard Windows non-KnownDLL proxy DLL stems commonly shipped next to an app executable
    /// (localization patches, plugin loaders, doorstop shims, input/audio wrappers).
    public static let appLocalProxyDLLStems: [String] = [
        "winmm", "version", "dinput8", "winhttp", "dsound", "msimg32", "dbghelp",
    ]

    private static let skippedProxyScanExecutables: Set<String> = [
        "steam.exe",
        "steamwebhelper.exe",
        "explorer.exe",
        "msiexec.exe",
        "winecfg.exe",
        "regedit.exe",
    ]

    private static let wineBuiltinDLLSignature = Data("Wine builtin DLL".utf8)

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
    ]

    /// Resolves a Windows drive path (e.g. `C:\Port86Apps\App\app.exe`) or POSIX path to a host path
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

    /// Detects real native PE proxy DLLs sitting beside the target Windows executable so Wine loads
    /// them with `n,b` (matching Windows non-KnownDLL search order) unless explicitly overridden.
    public static func detectAppLocalProxyOverrides(
        exePath: String,
        prefixPath: String,
        workingDir: String?
    ) -> [String: String] {
        let normalizedExe = exePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        let exeBaseName = URL(fileURLWithPath: normalizedExe).lastPathComponent.lowercased()
        if skippedProxyScanExecutables.contains(exeBaseName) {
            return [:]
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

        let exeDirCandidate = resolveWindowsPath(exePath, prefixPath: prefixPath)
            .map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        let workDirCandidate = workingDir.flatMap { resolveWindowsPath($0, prefixPath: prefixPath) }

        guard let targetDirURL = resolveDir(exeDirCandidate) ?? resolveDir(workDirCandidate) else {
            return [:]
        }

        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrefix.isEmpty {
            let winDirURL = URL(fileURLWithPath: trimmedPrefix, isDirectory: true)
                .appendingPathComponent("drive_c/windows", isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            let targetLower = targetDirURL.path.lowercased()
            let winLower = winDirURL.path.lowercased()
            if targetLower == winLower || targetLower.hasPrefix(winLower + "/") {
                return [:]
            }
        }

        guard let entries = try? fm.contentsOfDirectory(
            at: targetDirURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return [:]
        }

        var filesByLowerName: [String: URL] = [:]
        for entry in entries {
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir {
                filesByLowerName[entry.lastPathComponent.lowercased()] = entry
            }
        }

        var detected: [String: String] = [:]
        let sigLen = wineBuiltinDLLSignature.count
        let headerBytesNeeded = 0x40 + sigLen
        for stem in appLocalProxyDLLStems {
            guard let dllURL = filesByLowerName["\(stem).dll"],
                  let handle = try? FileHandle(forReadingFrom: dllURL) else {
                continue
            }
            defer { try? handle.close() }
            guard let header = try? handle.read(upToCount: headerBytesNeeded),
                  header.count >= 2,
                  header[0] == 0x4D,
                  header[1] == 0x5A else {
                continue
            }
            if header.count >= headerBytesNeeded,
               header[0x40..<(0x40 + sigLen)] == wineBuiltinDLLSignature {
                continue
            }
            detected[stem] = "n,b"
        }
        return detected
    }

    /// Reads lowercased DLL override entries from `<prefixPath>/user.reg` `[Software\\Wine\\DllOverrides]`.
    public static func readPrefixRegistryDLLOverrides(prefixPath: String) -> [String: String] {
        let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        let userRegURL = URL(fileURLWithPath: trimmed, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent("user.reg")
        guard let userReg = try? String(contentsOf: userRegURL, encoding: .utf8) else {
            return [:]
        }
        let raw = WineRegistryEditor.readSectionValues(in: userReg, section: "[Software\\\\Wine\\\\DllOverrides]")
        var normalized: [String: String] = [:]
        for (key, value) in raw {
            var stem = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if stem.hasSuffix(".dll") {
                stem = String(stem.dropLast(4))
            }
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

        // Electron/Chromium multi-process Mojo IPC stalls under WineCX 26.3 msync (`WINEMSYNC=1`).
        // Suppress automatic msync for Electron/Chromium unless explicitly overridden in `userEnv`.
        if input.msync && !input.isElectronOrChromium {
            env["WINEMSYNC"] = "1"
        } else if input.isElectronOrChromium {
            env.removeValue(forKey: "WINEMSYNC")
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
            defaultOverrides = effectiveAccelVKDefaultOverrides(
                prefixPath: input.prefixPath,
                deferToRegistry: input.deferAccelVKBaseOverridesToRegistry
            )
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

        let mergedOverrides = mergeDLLOverrides(
            defaults: defaultOverrides,
            userMap: input.userDLLOverrides,
            existingEnvValue: input.userEnv["WINEDLLOVERRIDES"]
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
            existingFallback: env["DYLD_FALLBACK_LIBRARY_PATH"]
        )

        // Ensure Steam302 / loopback reverse-proxy domains bypass HTTP proxies.
        SteamCompat.ensureLoopbackNoProxy(in: &env)

        return env
    }
}
