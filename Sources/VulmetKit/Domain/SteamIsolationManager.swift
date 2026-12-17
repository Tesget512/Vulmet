import CryptoKit
import Foundation

public struct SteamDXVKSources: Equatable, Sendable {
    public let d3d11: URL
    public let d3d10core: URL
    public let dxgi: URL

    public init(d3d11: URL, d3d10core: URL, dxgi: URL) {
        self.d3d11 = d3d11
        self.d3d10core = d3d10core
        self.dxgi = dxgi
    }
}

public struct SteamIsolationResult: Equatable, Sendable {
    public let dxvkIsolated: Bool
    public let cefDirs: [String]
    public let updatesPaused: Bool
    public let registryUpdated: Bool
    public let gpuAccelWebViewsDisabled: Bool

    public init(
        dxvkIsolated: Bool,
        cefDirs: [String],
        updatesPaused: Bool,
        registryUpdated: Bool,
        gpuAccelWebViewsDisabled: Bool = false
    ) {
        self.dxvkIsolated = dxvkIsolated
        self.cefDirs = cefDirs
        self.updatesPaused = updatesPaused
        self.registryUpdated = registryUpdated
        self.gpuAccelWebViewsDisabled = gpuAccelWebViewsDisabled
    }
}

/// Decision when launching a Steam game into a prefix where Wine Steam is already running.
public enum SteamHostIPCAction: Equatable, Sendable {
    case directIPC
    case autoRestartSteam
    case blockedByRunningGames([String])
}

/// Tracks only graphics and overlay variables that must be inherited by Wine Steam itself
/// before it forwards a game's `-applaunch` request through its IPC endpoint.
public enum SteamHostEnvironmentFingerprint {
    public static let trackedKeys: [String] = [
        "VK_ICD_FILENAMES", "VK_DRIVER_FILES", "VK_ADD_LAYER_PATH", "VK_INSTANCE_LAYERS",
        "VK_LAYER_MESA_OVERLAY_CONFIG",
        "MANGOHUD", "MANGOHUD_CONFIG", "MANGOHUD_CONFIGFILE",
        "FSR4_UPGRADE", "FSR4_MODEL", "MLFG_UPGRADE", "PROTON_FSR4_INDICATOR",
        "VULMET_FSR4_PREFER_FFX_240", "VULMET_AMDXCFFX64_PATH",
        "VKD3D_CONFIG", "VKD3D_DEBUG", "RADV_DEBUG", "WINEDEBUG",
        "WINEDLLPATH", "WINEDLLOVERRIDES", "DYLD_INSERT_LIBRARIES",
        "WINEMSYNC", "WINEESYNC",
        "DYLD_LIBRARY_PATH", "DXVK_CONFIG", "DXVK_ENABLE_NVAPI", "DXVK_HUD",
        "WINE_NVK_HUD", "NVK_HUD", "WINE_NVK_EXPERIMENTAL", "NVK_EXPERIMENTAL",
    ]

    private static let markerName = "steam-host-environment.json"

    public static func make(environment: [String: String]) -> String {
        let canonical = trackedKeys.sorted().map { key -> String in
            let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "\(key)=\(raw.isEmpty ? "<unset>" : raw)"
        }.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func markerURL(prefixPath: String) -> URL {
        URL(fileURLWithPath: prefixPath, isDirectory: true)
            .appendingPathComponent("drive_c/Vulmet", isDirectory: true)
            .appendingPathComponent(markerName)
    }

    public static func read(prefixPath: String) -> String? {
        guard let data = try? Data(contentsOf: markerURL(prefixPath: prefixPath)),
              let value = try? JSONDecoder().decode(Marker.self, from: data),
              value.schemaVersion == 1 else {
            return nil
        }
        return value.fingerprint
    }

    @discardableResult
    public static func record(environment: [String: String], prefixPath: String) -> Bool {
        let marker = markerURL(prefixPath: prefixPath)
        do {
            try FileManager.default.createDirectory(
                at: marker.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(Marker(schemaVersion: 1, fingerprint: make(environment: environment)))
            try data.write(to: marker, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// `nil` means no trustworthy record exists (for example, Steam was started outside Vulmet).
    public static func needsRefresh(recordedFingerprint: String?, environment: [String: String]) -> Bool {
        guard let recordedFingerprint else { return true }
        return recordedFingerprint != make(environment: environment)
    }

    /// Evaluates whether an already-running Steam host can immediately receive `-applaunch`,
    /// should be gracefully restarted with the target game's environment, or is blocked because
    /// another non-Steam game/application is currently active in the same container.
    public static func evaluateIPCHandoff(
        recordedFingerprint: String?,
        targetEnvironment: [String: String],
        runningPrefixProcesses: [WineRunningProcess]
    ) -> SteamHostIPCAction {
        guard needsRefresh(recordedFingerprint: recordedFingerprint, environment: targetEnvironment) else {
            return .directIPC
        }
        let activeNonSteam = runningPrefixProcesses
            .filter { !$0.isSteamProcess && !$0.isWineService }
            .map { $0.windowsExecutableName.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !activeNonSteam.isEmpty {
            let uniqueNames = Array(Set(activeNonSteam)).sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            return .blockedByRunningGames(uniqueNames)
        }
        return .autoRestartSteam
    }

    private struct Marker: Codable {
        let schemaVersion: Int
        let fingerprint: String
    }
}

public enum SteamIsolationError: LocalizedError, Equatable {
    case steamNotInstalled(String)
    case missingCEFDirectory(String)
    case protectedPath(String)

    public var errorDescription: String? {
        switch self {
        case .steamNotInstalled(let prefix):
            return "Steam is not installed in container: \(prefix)"
        case .missingCEFDirectory(let cefRoot):
            return "No 64-bit Steam CEF directories found under: \(cefRoot)"
        case .protectedPath(let path):
            return "Protected path cannot be modified: \(path)"
        }
    }
}

/// Pure-Swift Steam CEF isolation (`steamwebhelper.exe` DXVK + `AppDefaults\DllOverrides`),
/// `Steam.cfg` update toggle, and Steam launch argument composition.
public enum SteamIsolationManager {
    public static let steamSetupURL = DownloadSourceResolver.steamSetupCDNURLs[0]
    public static let steamSetupFallbackURLs: [URL] = Array(
        DownloadSourceResolver.steamSetupCDNURLs.dropFirst()
    )
    public static let steamSetupMinValidBytes: Int64 = 1_000_000
    public static let manifestRelativePath = "drive_c/Vulmet/steam-dxvk.json"
    // Legacy compatibility: read-only fallback for prefixes isolated before the Vulmet rename.
    // Safe to remove once existing Steam prefixes have been re-isolated under `drive_c/Vulmet/`.
    public static let legacyManifestRelativePath = "drive_c/Port86/steam-dxvk.json"
    public static let wineBuiltinSignature = Data("Wine builtin DLL".utf8)
    public static let dxvkDLLNames = ["d3d10core.dll", "d3d11.dll", "dxgi.dll"]
    public static let overrideStems = ["d3d10core", "d3d11", "dxgi"]
    public static let appDefaultsSection = "[Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides]"
    public static let valveSteamSection = "[Software\\\\Valve\\\\Steam]"
    public static let gpuAccelWebViewsKey = "\"GPUAccelWebViews\""
    public static let gpuAccelWebViewsV3Key = "\"GPUAccelWebViewsV3\""
    public static let h264HWAccelKey = "\"H264HWAccel\""

    /// Zeroes Wine's 16-byte DOS-stub `"Wine builtin DLL"` marker at PE offset `0x40`
    /// so Wine loads the app-local DLL copy in `Steam/bin/cef/cef.win*` as native instead
    /// of redirecting to `WINEDLLDIR0`.
    public static func stripWineBuiltinTag(_ data: Data) -> Data {
        let sigLen = wineBuiltinSignature.count
        guard data.count >= 0x40 + sigLen,
              data[0] == 0x4D, data[1] == 0x5A,
              data[0x40..<(0x40 + sigLen)] == wineBuiltinSignature else {
            return data
        }
        var copy = data
        copy.replaceSubrange(0x40..<(0x40 + sigLen), with: Data(repeating: 0, count: sigLen))
        return copy
    }

    public static func findSteamRoot(in prefixPath: String) -> URL? {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        let candidates = [
            root.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true),
            root.appendingPathComponent("drive_c/Program Files/Steam", isDirectory: true),
            root.appendingPathComponent("drive_c/Steam", isDirectory: true),
        ]
        for cand in candidates {
            for exeName in ["steam.exe", "Steam.exe"] {
                if fm.fileExists(atPath: cand.appendingPathComponent(exeName).path) {
                    return cand
                }
            }
        }
        return nil
    }

    public static func findCEF64Directories(steamRoot: URL) -> [URL] {
        let fm = FileManager.default
        let cefRoot = steamRoot.appendingPathComponent("bin/cef", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: cefRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .filter { entry in
                let name = entry.lastPathComponent.lowercased()
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                return isDir
                    && name.hasPrefix("cef.win")
                    && name.contains("64")
                    && fm.fileExists(atPath: entry.appendingPathComponent("steamwebhelper.exe").path)
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Checks whether `steamui.dll` exists case-insensitively inside `steamRoot`.
    public static func hasSteamUI(steamRoot: URL) -> Bool {
        let fm = FileManager.default
        for candidate in ["steamui.dll", "SteamUI.dll", "STEAMUI.DLL"] {
            var isDir: ObjCBool = false
            let path = steamRoot.appendingPathComponent(candidate).path
            if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue {
                return true
            }
        }
        guard let entries = try? fm.contentsOfDirectory(
            at: steamRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        return entries.contains { entry in
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            return !isDir && entry.lastPathComponent.lowercased() == "steamui.dll"
        }
    }

    /// Returns `true` only once initial Steam self-update bootstrap has downloaded both `steamui.dll`
    /// and at least one 64-bit CEF directory (`bin/cef/cef.win*64*/steamwebhelper.exe`).
    public static func isBootstrapComplete(steamRoot: URL) -> Bool {
        hasSteamUI(steamRoot: steamRoot) && !findCEF64Directories(steamRoot: steamRoot).isEmpty
    }

    private static func findSteamCfgFiles(in steamRoot: URL) -> [URL] {
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(
            at: steamRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let matched = entries.filter { entry in
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                return !isDir && entry.lastPathComponent.lowercased() == "steam.cfg"
            }
            if !matched.isEmpty {
                return matched.sorted { $0.lastPathComponent < $1.lastPathComponent }
            }
        }
        var fallback: [URL] = []
        var seen = Set<String>()
        for name in ["Steam.cfg", "steam.cfg"] {
            let url = steamRoot.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) {
                let key = url.standardizedFileURL.path.lowercased()
                if seen.insert(key).inserted {
                    fallback.append(url)
                }
            }
        }
        return fallback
    }

    private static func normalizedCfgLine(_ raw: String) -> String {
        raw.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .lowercased()
    }

    /// Returns `true` if `Steam.cfg` / `steam.cfg` contains `BootStrapperInhibitAll=enable` (case-insensitive).
    public static func steamCfgHasUpdateInhibit(steamRoot: URL) -> Bool {
        for cfg in findSteamCfgFiles(in: steamRoot) {
            guard let text = try? String(contentsOf: cfg, encoding: .utf8) else { continue }
            for raw in text.components(separatedBy: .newlines) {
                if normalizedCfgLine(raw) == "bootstrapperinhibitall=enable" {
                    return true
                }
            }
        }
        return false
    }

    public static func locateDXVKSources(
        dxvkLayerDir: String? = nil,
        wineRoot: String? = nil,
        layersDir: URL? = nil
    ) -> SteamDXVKSources? {
        let fm = FileManager.default
        var candidates: [URL] = []
        let appendLayerBaseCandidates: (URL) -> Void = { dir in
            candidates.append(contentsOf: [
                dir.appendingPathComponent("x86_64-windows", isDirectory: true),
                dir.appendingPathComponent("x64", isDirectory: true),
                dir,
            ])
        }
        let appendCurrentJSONCandidates: (URL) -> Void = { folderBase in
            let currentFile = folderBase.appendingPathComponent("current.json")
            guard let data = try? Data(contentsOf: currentFile),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }
            if let rawPath = (obj["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawPath.isEmpty {
                let target = rawPath.hasPrefix("/")
                    ? URL(fileURLWithPath: rawPath, isDirectory: true)
                    : folderBase.appendingPathComponent(rawPath, isDirectory: true)
                appendLayerBaseCandidates(target)
            }
            if let version = (obj["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !version.isEmpty {
                appendLayerBaseCandidates(folderBase.appendingPathComponent(version, isDirectory: true))
            }
        }

        if let dxvkLayerDir, !dxvkLayerDir.isEmpty {
            let base = URL(fileURLWithPath: dxvkLayerDir, isDirectory: true)
            appendCurrentJSONCandidates(base)
            appendLayerBaseCandidates(base)
        }
        if let layersDir {
            for folder in ["dxvk", "DXVK-macOS", "DXVK-Upstream"] {
                let base = layersDir.appendingPathComponent(folder, isDirectory: true)
                appendCurrentJSONCandidates(base)
                candidates.append(contentsOf: [
                    base.appendingPathComponent("x86_64-windows", isDirectory: true),
                    base.appendingPathComponent("x64", isDirectory: true),
                ])
                if let entries = try? fm.contentsOfDirectory(
                    at: base,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) {
                    let versionDirs = entries
                        .filter { entry in
                            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                            return isDir && entry.lastPathComponent.lowercased().hasPrefix("v")
                        }
                        .sorted {
                            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending
                        }
                    for verDir in versionDirs {
                        candidates.append(contentsOf: [
                            verDir.appendingPathComponent("x86_64-windows", isDirectory: true),
                            verDir.appendingPathComponent("x64", isDirectory: true),
                        ])
                    }
                }
            }
        }
        if let wineRoot, !wineRoot.isEmpty {
            let wroot = URL(fileURLWithPath: wineRoot, isDirectory: true).standardizedFileURL
            candidates.append(
                wroot.deletingLastPathComponent()
                    .appendingPathComponent("frameworks/renderer/dxvk/wine/x86_64-windows", isDirectory: true)
            )
        }

        var foundD3D11: URL? = nil
        var foundD3D10Core: URL? = nil
        for cand in candidates {
            let d11 = cand.appendingPathComponent("d3d11.dll")
            let d10 = cand.appendingPathComponent("d3d10core.dll")
            if fm.fileExists(atPath: d11.path) && fm.fileExists(atPath: d10.path) {
                foundD3D11 = d11.standardizedFileURL
                foundD3D10Core = d10.standardizedFileURL
                break
            }
        }
        guard let d3d11 = foundD3D11, let d3d10core = foundD3D10Core else {
            return nil
        }

        var foundDXGI: URL? = nil
        let siblingDXGI = d3d11.deletingLastPathComponent().appendingPathComponent("dxgi.dll")
        if fm.fileExists(atPath: siblingDXGI.path) {
            foundDXGI = siblingDXGI.standardizedFileURL
        } else if let wineRoot, !wineRoot.isEmpty {
            let stockDXGI = URL(fileURLWithPath: wineRoot, isDirectory: true)
                .appendingPathComponent("lib/wine/x86_64-windows/dxgi.dll")
            if fm.fileExists(atPath: stockDXGI.path) {
                foundDXGI = stockDXGI.standardizedFileURL
            }
        }
        guard let dxgi = foundDXGI else { return nil }
        return SteamDXVKSources(d3d11: d3d11, d3d10core: d3d10core, dxgi: dxgi)
    }

    public static func isDXVKIsolated(prefixPath: String) -> Bool {
        let fm = FileManager.default
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let primaryManifestURL = prefixURL.appendingPathComponent(manifestRelativePath)
        let legacyManifestURL = prefixURL.appendingPathComponent(legacyManifestRelativePath)
        let manifestURL = fm.fileExists(atPath: primaryManifestURL.path) ? primaryManifestURL : legacyManifestURL
        guard let data = try? Data(contentsOf: manifestURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dirs = obj["cef_dirs"] as? [String],
              !dirs.isEmpty else {
            return false
        }
        for rawDir in dirs {
            let dir = URL(fileURLWithPath: rawDir, isDirectory: true)
            for name in dxvkDLLNames {
                if !fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
                    return false
                }
            }
        }
        return true
    }

    public static func readSteamCfgPaused(steamRoot: URL) -> Bool {
        steamCfgHasUpdateInhibit(steamRoot: steamRoot)
    }

    private static func stripUpdateInhibitLines(in steamRoot: URL) throws -> Bool {
        let fm = FileManager.default
        var clearedAny = false
        for cfgURL in findSteamCfgFiles(in: steamRoot) {
            guard let existing = try? String(contentsOf: cfgURL, encoding: .utf8) else { continue }
            var removedFromFile = false
            var kept: [String] = []
            for raw in existing.components(separatedBy: .newlines) {
                let compact = normalizedCfgLine(raw)
                if compact == "bootstrapperinhibitall=enable"
                    || compact == "bootstrapperforceselfupdate=disable" {
                    removedFromFile = true
                    continue
                }
                if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    kept.append(raw)
                }
            }
            if removedFromFile {
                clearedAny = true
                if kept.isEmpty {
                    try fm.removeItem(at: cfgURL)
                } else {
                    let output = kept.joined(separator: "\n") + "\n"
                    try output.write(to: cfgURL, atomically: true, encoding: .utf8)
                }
            }
        }
        return clearedAny
    }

    /// If `steamui.dll` is missing and `Steam.cfg` inhibits bootstrap updates, removes the inhibit
    /// directives (deleting `Steam.cfg` if nothing substantive remains) and returns `true`.
    @discardableResult
    public static func clearUpdateInhibitIfSteamUIMissing(steamRoot: URL) throws -> Bool {
        guard !hasSteamUI(steamRoot: steamRoot) else {
            return false
        }
        return try stripUpdateInhibitLines(in: steamRoot)
    }

    public static func applySteamCfgUpdatePolicy(steamRoot: URL, paused: Bool) throws {
        // Never inhibit Steam self-updates before steamui.dll has been downloaded.
        if !hasSteamUI(steamRoot: steamRoot) {
            _ = try stripUpdateInhibitLines(in: steamRoot)
            return
        }
        let fm = FileManager.default
        let cfgURL = findSteamCfgFiles(in: steamRoot).first ?? steamRoot.appendingPathComponent("Steam.cfg")
        let existing = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
        var kept: [String] = []
        for raw in existing.components(separatedBy: .newlines) {
            let compact = normalizedCfgLine(raw)
            if compact == "bootstrapperinhibitall=enable"
                || (!paused && compact == "bootstrapperforceselfupdate=disable") {
                continue
            }
            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                kept.append(raw)
            }
        }
        if paused {
            kept.append("BootStrapperInhibitAll=Enable")
        }
        if kept.isEmpty {
            if fm.fileExists(atPath: cfgURL.path) {
                try fm.removeItem(at: cfgURL)
            }
        } else {
            let output = kept.joined(separator: "\n") + "\n"
            try fm.createDirectory(at: steamRoot, withIntermediateDirectories: true)
            try output.write(to: cfgURL, atomically: true, encoding: .utf8)
        }
    }

    /// Writes CrossOver 26.3's zero-invasion Steam anti-flicker policy to `user.reg`:
    /// `HKCU\Software\Valve\Steam\GPUAccelWebViews = dword:00000000` (when `disableGPUAccel == true`)
    /// or `dword:00000001` (when `disableGPUAccel == false`).
    /// Delegates directly to the single-source-of-truth `SteamWebViewPolicyApplier`.
    @discardableResult
    public static func applyGPUAccelWebViewsPolicy(
        prefixPath: String,
        disableGPUAccel: Bool,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil,
        disableHardwareVideoDecode: Bool = true
    ) throws -> Bool {
        let policy = SteamWebViewPolicy(
            mode: disableGPUAccel
                ? .softwareFallback
                : (disableHardwareVideoDecode ? .hardwareAcceleratedSafeVideo : .hardwareAcceleratedFull),
            disableGPUAccelWebViews: disableGPUAccel,
            disableHardwareVideoDecode: disableHardwareVideoDecode,
            clearStaleBuiltinWebHelperOverrides: !disableGPUAccel,
            cefExtraArgs: disableHardwareVideoDecode ? ["-cef-disable-hevc"] : []
        )
        _ = try SteamWebViewPolicyApplier.apply(
            policy,
            prefixPath: prefixPath,
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )
        return disableGPUAccel
    }

    /// Returns `true` iff `[Software\\Valve\\Steam]` sets `"H264HWAccel"=dword:00000000`.
    public static func parseH264HWAccelDisabled(userReg: String) -> Bool {
        guard let raw = WineRegistryEditor.readRegValue(
            in: userReg,
            section: valveSteamSection,
            key: h264HWAccelKey
        ) else {
            return false
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dword:00000000"
    }

    /// Returns `true` iff `[Software\\Valve\\Steam]` sets `"GPUAccelWebViewsV3"=dword:00000000`
    /// (falling back to `"GPUAccelWebViews"=dword:00000000` when `V3` is absent).
    public static func parseGPUAccelWebViewsDisabled(userReg: String) -> Bool {
        if let rawV3 = WineRegistryEditor.readRegValue(
            in: userReg,
            section: valveSteamSection,
            key: gpuAccelWebViewsV3Key
        ) {
            return rawV3.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dword:00000000"
        }
        guard let raw = WineRegistryEditor.readRegValue(
            in: userReg,
            section: valveSteamSection,
            key: gpuAccelWebViewsKey
        ) else {
            return false
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dword:00000000"
    }

    /// Reads `user.reg` in `prefixPath` and checks whether `GPUAccelWebViews` is disabled (`dword:00000000`).
    public static func isGPUAccelWebViewsDisabled(prefixPath: String) -> Bool {
        let userRegURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent("user.reg")
        let text = WineRegistryEditor.readRegistryFileIfExists(at: userRegURL)
        guard !text.isEmpty else {
            return false
        }
        return parseGPUAccelWebViewsDisabled(userReg: text)
    }

    /// Returns the `overrideStems` keys inside `[Software\\Wine\\AppDefaults\\steamwebhelper.exe\\DllOverrides]`
    /// that force Wine builtin `wined3d` (`"builtin"` or `"b"`), which breaks CEF 126 ANGLE D3D11
    /// whenever hardware GPU acceleration (`GPUAccelWebViews=1`) is enabled.
    public static func staleBuiltinSteamWebHelperOverrideKeys(in userReg: String) -> [String] {
        let existing = WineRegistryEditor.readSectionValues(in: userReg, section: appDefaultsSection)
        guard !existing.isEmpty else { return [] }
        let targetStems = Set(overrideStems.map { $0.lowercased() })
        var matched: [String] = []
        for (rawKey, rawValue) in existing {
            let normKey = WineLaunchEnvironment.normalizeDLLOverrideKey(rawKey)
            guard targetStems.contains(normKey) else { continue }
            let normVal = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normVal == "builtin" || normVal == "b" {
                matched.append(rawKey)
            }
        }
        return matched.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Removes stale `"builtin"` / `"b"` entries for `d3d10core`/`d3d11`/`dxgi` under
    /// `HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides` so `steamwebhelper.exe`
    /// inherits the prefix's FL11+ hardware D3D11 backend (AccelVK DXVK / D3DMetal) instead of
    /// falling back to WineD3D GL 4.1 (`0x8876086A` crash loop + solid black CEF 126 window).
    /// Preserves intentional `"native,builtin"` isolated DXVK entries and any unrelated keys.
    /// Returns the list of removed value names (empty when nothing needed cleanup).
    @discardableResult
    public static func clearStaleBuiltinSteamWebHelperOverrides(
        prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> [String] {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let userRegURL = root.appendingPathComponent("user.reg")

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let existingText = WineRegistryEditor.readRegistryFileIfExists(at: userRegURL)
            let staleKeys = staleBuiltinSteamWebHelperOverrideKeys(in: existingText)
            guard !staleKeys.isEmpty else {
                return []
            }

            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.clearSteamWebHelperAppDefaultOverridesPlan(stems: staleKeys)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if result.succeeded {
                    return staleKeys
                }
                if WineRegistryCommandRunner.isPrefixOnline(root.path) {
                    throw WineRegistryError.registryCommandFailedWhileOnline(
                        prefixPath: root.path,
                        exitCode: result.lastExitCode,
                        stderr: result.stderr
                    )
                }
            }

            let removals = Set(staleKeys.map { "\"\(WineRegistryEditor.escapeRegString($0))\"" })
            let changed = try WineRegistryEditor.updateRegistryFile(at: userRegURL, createIfMissing: false) { existing in
                WineRegistryEditor.applySectionMutations(
                    in: existing,
                    section: appDefaultsSection,
                    updates: [],
                    removals: removals
                )
            }
            return changed ? staleKeys : []
        }
    }

    /// Applies `AppDefaults\steamwebhelper.exe\DllOverrides` to `user.reg`, and when DXVK sources
    /// are available strips `"Wine builtin DLL"` and deploys isolated DLLs into `Steam/bin/cef/cef.win*64*`.
    @discardableResult
    public static func patchSteamWebHelper(
        prefixPath: String,
        mode: SteamCEFMode,
        resumeUpdates: Bool,
        dxvkSources: SteamDXVKSources?,
        disableGPUAccelWebViews: Bool = true,
        policy: SteamWebViewPolicy? = nil,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> SteamIsolationResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let fm = FileManager.default
        guard let steamRoot = findSteamRoot(in: root.path) else {
            throw SteamIsolationError.steamNotInstalled(root.path)
        }

        let hasUI = hasSteamUI(steamRoot: steamRoot)
        let cefDirs = findCEF64Directories(steamRoot: steamRoot)
        let bootstrapReady = hasUI && !cefDirs.isEmpty
        let shouldPauseUpdates = !resumeUpdates && bootstrapReady

        if !hasUI {
            _ = try clearUpdateInhibitIfSteamUIMissing(steamRoot: steamRoot)
        } else {
            try applySteamCfgUpdatePolicy(steamRoot: steamRoot, paused: shouldPauseUpdates)
        }

        var dxvkDeployed = false
        var deployedDirPaths: [String] = []

        if bootstrapReady, let sources = dxvkSources {
            let dllPairs: [(name: String, src: URL)] = [
                ("d3d10core.dll", sources.d3d10core),
                ("d3d11.dll", sources.d3d11),
                ("dxgi.dll", sources.dxgi),
            ]
            var prepared: [(name: String, data: Data, sha256: String)] = []
            for item in dllPairs {
                let raw = try Data(contentsOf: item.src)
                let stripped = stripWineBuiltinTag(raw)
                let digest = SHA256.hash(data: stripped).map { String(format: "%02x", $0) }.joined()
                prepared.append((item.name, stripped, digest))
            }

            for cefDir in cefDirs {
                deployedDirPaths.append(cefDir.path)
                for item in prepared {
                    let dst = cefDir.appendingPathComponent(item.name)
                    try item.data.write(to: dst, options: .atomic)
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
                }
            }

            let manifestURL = root.appendingPathComponent(manifestRelativePath)
            try fm.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var shaMap: [String: String] = [:]
            for item in prepared { shaMap[item.name] = item.sha256 }
            let manifestObj: [String: Any] = [
                "schema": 1,
                "cef_dirs": deployedDirPaths,
                "dll_sha256": shaMap,
                "mode": mode.rawValue,
                "registry": "HKCU\\Software\\Wine\\AppDefaults\\steamwebhelper.exe\\DllOverrides",
                "overrides": [
                    "d3d10core": "native,builtin",
                    "d3d11": "native,builtin",
                    "dxgi": "native,builtin",
                ],
            ]
            let manifestData = try JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted, .sortedKeys])
            try manifestData.write(to: manifestURL, options: .atomic)
            // Clean up any legacy Port86 manifest so only one authoritative isolation manifest remains.
            let legacyManifestURL = root.appendingPathComponent(legacyManifestRelativePath)
            if fm.fileExists(atPath: legacyManifestURL.path) {
                try? fm.removeItem(at: legacyManifestURL)
            }
            dxvkDeployed = true
        }

        // Update user.reg AppDefaults for steamwebhelper.exe directly (never affecting child 3D games).
        let effectivePolicy = policy ?? SteamWebViewPolicy(
            mode: disableGPUAccelWebViews ? .softwareFallback : .hardwareAcceleratedSafeVideo,
            disableGPUAccelWebViews: disableGPUAccelWebViews,
            disableHardwareVideoDecode: true,
            clearStaleBuiltinWebHelperOverrides: !disableGPUAccelWebViews,
            cefExtraArgs: ["-cef-disable-hevc"]
        )
        let userRegURL = root.appendingPathComponent("user.reg")
        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            try WineRegistryEditor.updateRegistryFile(at: userRegURL, createIfMissing: true) { existingUser in
                var userText = existingUser
                if dxvkDeployed {
                    userText = WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: appDefaultsSection,
                        updates: overrideStems.map { ("\"\($0)\"", "\"native,builtin\"") }
                    )
                } else if mode == .inProcessDisableGPU && effectivePolicy.disableGPUAccelWebViews {
                    // Only force builtin wined3d for steamwebhelper.exe when GPUAccelWebViews is disabled
                    // (WineD3D-only backend). Never force builtin when GPUAccelWebViews=1 on AccelVK/D3DMetal,
                    // because WineD3D GL 4.1 fails ANGLE D3D11 CreateQuery (0x8876086A) and causes CEF 126
                    // crash loops + solid black windows.
                    userText = WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: appDefaultsSection,
                        updates: overrideStems.map { ("\"\($0)\"", "\"builtin\"") }
                    )
                } else {
                    userText = WineRegistryEditor.applySectionMutations(
                        in: userText,
                        section: appDefaultsSection,
                        updates: [],
                        removals: Set(overrideStems.map { "\"\($0)\"" })
                    )
                }
                return userText
            }
        }
        _ = try SteamWebViewPolicyApplier.apply(
            effectivePolicy,
            prefixPath: root.path,
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )

        return SteamIsolationResult(
            dxvkIsolated: dxvkDeployed,
            cefDirs: deployedDirPaths,
            updatesPaused: shouldPauseUpdates,
            registryUpdated: true,
            gpuAccelWebViewsDisabled: effectivePolicy.disableGPUAccelWebViews
        )
    }

    /// Composes Steam command-line arguments merging Retina scaling, UI language,
    /// and optional `-silent -applaunch <appid>`. Anti-flicker is handled via
    /// `HKCU\Software\Valve\Steam\GPUAccelWebViews=0` rather than `-cef-disable-gpu*` flags.
    public static func buildSteamLaunchArguments(
        mode: SteamCEFMode,
        language: SteamLanguage?,
        appID: String?,
        antiFlickerEnabled: Bool,
        retinaEnabled: Bool,
        prefixDPI: Int,
        dxvkIsolated: Bool,
        backend: GraphicsBackendKind = .d3dmetal,
        hostDisplayIsHiDPI: Bool = true
    ) -> [String] {
        var args: [String] = []
        args = SteamCompat.mergeSteamLaunchArguments(
            exePath: "steam.exe",
            existingArgs: args,
            antiFlickerEnabled: false,
            retinaEnabled: retinaEnabled,
            prefixDPI: prefixDPI,
            hostDisplayIsHiDPI: hostDisplayIsHiDPI
        )
        let policy = SteamWebViewPolicy.resolve(
            backend: backend,
            antiFlickerEnabled: antiFlickerEnabled
        )
        args = SteamCompat.applyWebViewPolicyArgs(
            exePath: "steam.exe",
            args: args,
            policy: policy
        )
        if let language {
            args += ["-language", language.rawValue]
        }
        if let appID = appID?.trimmingCharacters(in: .whitespacesAndNewlines), !appID.isEmpty {
            args += ["-silent", "-applaunch", appID]
        }
        return args
    }
}
