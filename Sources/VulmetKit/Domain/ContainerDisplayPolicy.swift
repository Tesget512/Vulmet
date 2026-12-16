import Foundation

/// Per-application HiDPI / Retina display override inside a shared Wine container.
///
/// Backwards-compatible via Codable: entries without `hiDPIMode` default to `.followContainer`.
public enum AppHiDPIMode: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case followContainer = "follow_container"
    case forceRetina = "force_retina"
    case logicalScale = "logical_scale"

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .followContainer: return "跟随容器"
        case .forceRetina: return "原生高分（Retina）"
        case .logicalScale: return "逻辑分辨率放大（性能优先）"
        }
    }

    public var labelEN: String {
        switch self {
        case .followContainer: return "Follow Container"
        case .forceRetina: return "Native HiDPI (Retina)"
        case .logicalScale: return "Logical Scale (Performance)"
        }
    }

    public var shortLabelZH: String {
        switch self {
        case .followContainer: return "跟随容器"
        case .forceRetina: return "原生高分"
        case .logicalScale: return "逻辑放大"
        }
    }

    public var shortLabelEN: String {
        switch self {
        case .followContainer: return "Follow Container"
        case .forceRetina: return "Native Retina"
        case .logicalScale: return "Logical Scale"
        }
    }

    public var descriptionZH: String {
        switch self {
        case .followContainer:
            return "沿用所属容器当前的 RetinaMode 设置。"
        case .forceRetina:
            return "强制该应用以物理像素渲染（适合 2D 软件、文字密集应用或配合游戏内 FSR）。"
        case .logicalScale:
            return "仅对该程序关闭 RetinaMode，按 macOS 逻辑分辨率渲染并由系统自动 2× 放大铺满，同时保持同容器内 Steam 清晰锐利且鼠标无错位。"
        }
    }

    public var descriptionEN: String {
        switch self {
        case .followContainer:
            return "Inherit the container's current RetinaMode setting."
        case .forceRetina:
            return "Render at full physical pixels (ideal for 2D/text-heavy apps or titles using in-game FSR)."
        case .logicalScale:
            return "Disable RetinaMode only for this process so it renders at macOS logical resolution and WindowServer scales 2x cleanly while keeping Steam crisp."
        }
    }

    /// Effective `RetinaMode` boolean for this application given its container's `RetinaMode`.
    public func effectiveRetinaMode(containerRetinaMode: Bool) -> Bool {
        switch self {
        case .followContainer: return containerRetinaMode
        case .forceRetina: return true
        case .logicalScale: return false
        }
    }

    /// Explicit Wine registry `"RetinaMode"` string value for `AppDefaults\<exe>\Mac Driver`,
    /// or `nil` when `.followContainer` (meaning any per-app override should be removed).
    public var registryRetinaValue: String? {
        switch self {
        case .followContainer: return nil
        case .forceRetina: return "Y"
        case .logicalScale: return "N"
        }
    }
}

/// Container-level linked `RetinaMode` + `LogPixels` DPI presets.
public enum ContainerDisplayPreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    case hidpiSharp = "hidpi_sharp"
    case gamePerformance = "game_performance"
    case custom = "custom"

    public var id: String { rawValue }

    public var labelZH: String {
        switch self {
        case .hidpiSharp: return "高分清晰"
        case .gamePerformance: return "性能优先"
        case .custom: return "自定义"
        }
    }

    public var labelEN: String {
        switch self {
        case .hidpiSharp: return "HiDPI Sharp"
        case .gamePerformance: return "Game Performance"
        case .custom: return "Custom"
        }
    }

    public var detailZH: String {
        switch self {
        case .hidpiSharp: return "Retina=Y · 144 DPI"
        case .gamePerformance: return "Retina=N · 96 DPI"
        case .custom: return "自定义微调"
        }
    }

    public var detailEN: String {
        switch self {
        case .hidpiSharp: return "Retina=Y · 144 DPI"
        case .gamePerformance: return "Retina=N · 96 DPI"
        case .custom: return "Custom Tuning"
        }
    }

    /// Target atomic `(retinaMode, dpi)` pair for built-in presets, or `nil` for `.custom`.
    public var targetSettings: (retinaMode: Bool, dpi: Int)? {
        switch self {
        case .hidpiSharp: return (true, 144)
        case .gamePerformance: return (false, 96)
        case .custom: return nil
        }
    }

    /// Infers the active preset from current container `(retinaMode, dpi)` values.
    public static func resolve(retinaMode: Bool, dpi: Int) -> ContainerDisplayPreset {
        if retinaMode && dpi == 144 {
            return .hidpiSharp
        }
        if !retinaMode && dpi == 96 {
            return .gamePerformance
        }
        return .custom
    }
}

/// Snapshot of the host main display's logical & physical output geometry.
public struct HostDisplayMetrics: Equatable, Sendable {
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let backingScaleFactor: Double

    public init(logicalWidth: Int, logicalHeight: Int, backingScaleFactor: Double) {
        self.logicalWidth = max(1, logicalWidth)
        self.logicalHeight = max(1, logicalHeight)
        self.backingScaleFactor = max(1.0, backingScaleFactor)
    }

    public var physicalWidth: Int {
        Int((Double(logicalWidth) * backingScaleFactor).rounded())
    }

    public var physicalHeight: Int {
        Int((Double(logicalHeight) * backingScaleFactor).rounded())
    }

    public var isHiDPI: Bool {
        backingScaleFactor > 1.05
    }

    public var formattedScaleFactor: String {
        let roundedInt = backingScaleFactor.rounded()
        if abs(backingScaleFactor - roundedInt) < 0.01 {
            return "\(Int(roundedInt))×"
        }
        return String(format: "%.2g×", backingScaleFactor)
    }
}

/// Container-level display & Retina/HiDPI state synchronized with `.vulmet-prefix.json` and `user.reg`.
public struct ContainerDisplayLaunchSyncResult: Equatable, Sendable {
    public let retinaMode: Bool
    public let dpi: Int
    public let didSyncRegistry: Bool

    public init(retinaMode: Bool, dpi: Int, didSyncRegistry: Bool) {
        self.retinaMode = retinaMode
        self.dpi = dpi
        self.didSyncRegistry = didSyncRegistry
    }
}

/// CrossOver-aligned container-level Retina/HiDPI policy.
///
/// Keeps macOS system HiDPI untouched and defaults every new container to `retinaMode = false`
/// (`RetinaMode="N"`, standard 96 DPI) so 3D games are not silently inflated to 4K/5K on 2x displays.
public enum ContainerDisplayPolicy {
    public static let defaultRetinaMode: Bool = false
    public static let defaultDPI: Int = 96
    public static let metadataRetinaModeKey: String = "retina_mode"
    public static let macDriverSection: String = "[Software\\\\Wine\\\\Mac Driver]"
    public static let explorerExecutableName: String = "explorer.exe"

    /// Formats the host main display's effective Wine render/output resolution for UI presentation.
    public static func effectiveOutputSummary(
        metrics: HostDisplayMetrics,
        retinaEnabled: Bool,
        isChinese: Bool
    ) -> String {
        if !metrics.isHiDPI {
            return isChinese
                ? "当前主屏输出 \(metrics.logicalWidth)×\(metrics.logicalHeight)（1× 标准显示器）"
                : "Main display output \(metrics.logicalWidth)×\(metrics.logicalHeight) (1x standard display)"
        }
        if retinaEnabled {
            return isChinese
                ? "当前主屏物理输出 \(metrics.physicalWidth)×\(metrics.physicalHeight)（\(metrics.formattedScaleFactor) Retina）"
                : "Main display physical output \(metrics.physicalWidth)×\(metrics.physicalHeight) (\(metrics.formattedScaleFactor) Retina)"
        }
        return isChinese
            ? "逻辑输出 \(metrics.logicalWidth)×\(metrics.logicalHeight)（由 macOS 自动 \(metrics.formattedScaleFactor) 放大至 \(metrics.physicalWidth)×\(metrics.physicalHeight)）"
            : "Logical output \(metrics.logicalWidth)×\(metrics.logicalHeight) (macOS auto-scales \(metrics.formattedScaleFactor) to \(metrics.physicalWidth)×\(metrics.physicalHeight))"
    }

    /// Compact resolution summary suitable for inspector metadata rows.
    public static func compactOutputSummary(
        metrics: HostDisplayMetrics,
        retinaEnabled: Bool,
        isChinese: Bool
    ) -> String {
        if !metrics.isHiDPI {
            return "\(metrics.logicalWidth)×\(metrics.logicalHeight)"
        }
        if retinaEnabled {
            return isChinese
                ? "物理 \(metrics.physicalWidth)×\(metrics.physicalHeight)"
                : "Physical \(metrics.physicalWidth)×\(metrics.physicalHeight)"
        }
        return isChinese
            ? "逻辑 \(metrics.logicalWidth)×\(metrics.logicalHeight)（\(metrics.formattedScaleFactor) 放大）"
            : "Logical \(metrics.logicalWidth)×\(metrics.logicalHeight) (\(metrics.formattedScaleFactor) scaled)"
    }

    /// Sanitizes an executable filename for use under `HKCU\Software\Wine\AppDefaults\<exe>\Mac Driver`.
    public static func sanitizeAppDefaultExecutableName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lastComponent = trimmed
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last
            .map(String.init) ?? trimmed
        let cleaned = lastComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              cleaned.lowercased().hasSuffix(".exe"),
              !cleaned.contains(".."),
              !cleaned.contains("\""),
              !cleaned.contains("\n"),
              !cleaned.contains("\r") else {
            return nil
        }
        return cleaned
    }

    /// Returns the `user.reg` section header for `AppDefaults\<exe>\Mac Driver`.
    public static func appDefaultsMacDriverSection(executableName: String) -> String {
        "[Software\\\\Wine\\\\AppDefaults\\\\\(executableName)\\\\Mac Driver]"
    }

    /// Reads the unquoted raw string value of `[Software\\Wine\\AppDefaults\\<exe>\\Mac Driver] "RetinaMode"` if present.
    public static func readAppRetinaModeValue(fromUserReg userReg: String, executableName: String) -> String? {
        guard let sanitized = sanitizeAppDefaultExecutableName(executableName) else { return nil }
        guard let raw = WineRegistryEditor.readRegValue(
            in: userReg,
            section: appDefaultsMacDriverSection(executableName: sanitized),
            key: "\"RetinaMode\""
        ) else {
            return nil
        }
        let cleaned = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Resolves the target Windows `.exe` basenames for per-process `AppDefaults\<exe>\Mac Driver\RetinaMode`.
    ///
    /// - For Steam games (`steamAppID` non-empty): inspects `appmanifest_<appID>.acf` + install directory
    ///   and returns the game's executable basename(s), NEVER returning `steam.exe` / `steamwebhelper.exe`.
    /// - For the Steam client itself: returns `["steam.exe", "steamwebhelper.exe"]`.
    /// - For regular Windows apps/games: returns the basename of `exePath`.
    public static func resolveTargetExecutableNames(
        exePath: String,
        steamAppID: String?,
        prefixPath: String,
        fileManager: FileManager = .default
    ) -> [String] {
        let cleanAppID = (steamAppID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if SteamArtworkResolver.isValidAppID(cleanAppID) {
            guard let steamRoot = SteamIsolationManager.findSteamRoot(in: prefixPath),
                  let installDir = SteamLibraryScanner.resolveGameInstallDirectory(
                      appID: cleanAppID,
                      steamRoot: steamRoot,
                      prefixPath: prefixPath,
                      fileManager: fileManager
                  ),
                  let scanned = try? WindowsAppDiscovery.scanFolderExecutables(
                      folderURL: installDir,
                      prefixPath: prefixPath,
                      maxDepth: 4
                  ) else {
                return []
            }

            var ordered: [String] = []
            var seenLower = Set<String>()
            let helperTokens = [
                "installermessage", "unins", "setup", "prereq", "vcredist",
                "dxsetup", "dotNet", "easyanticheat", "battleye", "crashreport", "crashhandler",
            ]
            func appendIfEligible(_ rawPath: String) {
                guard let name = sanitizeAppDefaultExecutableName(rawPath) else { return }
                let low = name.lowercased()
                if low == "steam.exe" || low == "steamwebhelper.exe" { return }
                if helperTokens.contains(where: { low.contains($0.lowercased()) }) { return }
                if seenLower.insert(low).inserted {
                    ordered.append(name)
                }
            }

            if let rec = scanned.recommended {
                appendIfEligible(rec.name)
            }
            for candidate in scanned.candidates {
                appendIfEligible(candidate.name)
                if ordered.count >= 6 { break }
            }
            if ordered.isEmpty, let first = scanned.candidates.first {
                appendIfEligible(first.name)
            }
            return ordered
        }

        if SteamCompat.isSteamExecutable(exePath) {
            return ["steam.exe", "steamwebhelper.exe"]
        }

        if let exeName = sanitizeAppDefaultExecutableName(exePath) {
            return [exeName]
        }
        return []
    }

    /// Determines whether `explorer.exe` needs an explicit `RetinaMode="Y"` AppDefaults rule so the
    /// shared `wineserver` desktop bounding box covers 2× physical coordinates when a `RetinaMode=N`
    /// container hosts at least one `.forceRetina` application.
    public static func shouldForceExplorerRetina(
        containerRetinaMode: Bool,
        appModesInContainer: [AppHiDPIMode]
    ) -> Bool {
        guard !containerRetinaMode else { return false }
        return appModesInContainer.contains(.forceRetina)
    }

    /// Resolves a container's configured High Resolution Mode (Retina) setting.
    /// Precedence: explicit `.vulmet-prefix.json["retina_mode"]` -> explicit `user.reg` `RetinaMode` -> `false`.
    public static func resolveConfiguredRetinaMode(
        metadata: [String: Any],
        userReg: String,
        fallback: Bool = defaultRetinaMode
    ) -> Bool {
        if let explicit = metadata[metadataRetinaModeKey] as? Bool {
            return explicit
        }
        if let number = metadata[metadataRetinaModeKey] as? NSNumber {
            return number.boolValue
        }
        if let rawReg = readRawRetinaModeValue(fromUserReg: userReg) {
            let low = rawReg.lowercased()
            if low == "y" || low == "yes" || low == "1" || low == "true" {
                return true
            }
            if low == "n" || low == "no" || low == "0" || low == "false" {
                return false
            }
        }
        return fallback
    }

    /// Reads the unquoted raw string value of `[Software\\Wine\\Mac Driver] "RetinaMode"` if present.
    public static func readRawRetinaModeValue(fromUserReg userReg: String) -> String? {
        guard let raw = WineRegistryEditor.readRegValue(
            in: userReg,
            section: macDriverSection,
            key: "\"RetinaMode\""
        ) else {
            return nil
        }
        let cleaned = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Returns `true` when `user.reg` is missing `"RetinaMode"` or does not match the desired `"Y"`/`"N"` value.
    public static func needsRetinaRegistrySync(userReg: String, desiredRetinaMode: Bool) -> Bool {
        let expected = desiredRetinaMode ? "Y" : "N"
        guard let current = readRawRetinaModeValue(fromUserReg: userReg) else {
            return true
        }
        return current.uppercased() != expected
    }

    /// Computes the target container `LogPixels` DPI when the user actively toggles High Resolution Mode (Retina).
    public static func desiredDPIOnRetinaToggle(enabled: Bool, currentDPI: Int) -> Int {
        if enabled {
            return currentDPI <= defaultDPI ? 144 : currentDPI
        }
        return currentDPI >= 144 ? defaultDPI : currentDPI
    }

    /// Decides whether launching `steam.exe` may sync container-wide `LogPixels` in the registry.
    ///
    /// When High Resolution Mode (Retina) is OFF (`RetinaMode="N"`), returns `nil` so launching Steam
    /// NEVER forces `LogPixels=144` (or higher) into the container registry, avoiding Wine 10/11 DPI
    /// awareness conflicts and preventing 3D games inside the container from inheriting 2x/1.5x scaling.
    /// Steam client UI scaling remains cleanly controlled via `STEAM_FORCE_DESKTOPUI_SCALING` and
    /// `-forcedesktopscaling`.
    public static func resolvedSteamLaunchRegistryDPI(
        retinaEnabled: Bool,
        scaleMode: SteamUIScaleMode,
        currentPrefixDPI: Int
    ) -> Int? {
        guard retinaEnabled else {
            return nil
        }
        guard let targetDPI = SteamCompat.targetDPI(for: scaleMode),
              targetDPI != currentPrefixDPI else {
            return nil
        }
        return targetDPI
    }

    /// Synchronizes `[Software\\Wine\\Mac Driver] "RetinaMode"` (`"Y"` or `"N"`) in `<prefixPath>/user.reg`
    /// right before launching a container process when the registry value is absent or out of sync with the
    /// container's configured setting. Never modifies `LogPixels` or macOS system HiDPI.
    @discardableResult
    public static func syncRetinaModeOnLaunch(
        prefixPath: String,
        fallbackRetinaMode: Bool = defaultRetinaMode,
        fallbackDPI: Int = defaultDPI,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> ContainerDisplayLaunchSyncResult {
        let root = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let userRegURL = root.appendingPathComponent("user.reg")
        let userRegText = try WineRegistryEditor.readExistingRegistryFileIfExists(at: userRegURL)?.text ?? ""
        let metadata = WineFontManager.readPrefixMetadata(root: root)

        let configuredRetina = resolveConfiguredRetinaMode(
            metadata: metadata,
            userReg: userRegText,
            fallback: fallbackRetinaMode
        )
        let parsedDisplay = userRegText.isEmpty
            ? SteamPrefixDisplaySettings(retinaMode: configuredRetina, dpi: fallbackDPI)
            : SteamCompat.parsePrefixDisplaySettings(userReg: userRegText)

        let needsSync = needsRetinaRegistrySync(userReg: userRegText, desiredRetinaMode: configuredRetina)
        if needsSync {
            try WineRegistryEditor.syncRetinaModeOnly(
                prefixPath: root.path,
                enabled: configuredRetina,
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            )
        }

        return ContainerDisplayLaunchSyncResult(
            retinaMode: configuredRetina,
            dpi: parsedDisplay.dpi,
            didSyncRegistry: needsSync
        )
    }
}
