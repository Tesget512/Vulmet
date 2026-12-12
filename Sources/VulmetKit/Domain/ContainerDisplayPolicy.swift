import Foundation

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
