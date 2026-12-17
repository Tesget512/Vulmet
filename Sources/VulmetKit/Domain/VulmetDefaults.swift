import Foundation

/// Centralized `UserDefaults` key catalog and one-time legacy key migration helper.
///
/// All new writes go exclusively to `vulmet.*` keys. On first read, if a `vulmet.*` key is
/// absent while its historical `port86.*` (or `port86MenuBarEnabled`) counterpart exists,
/// the value is copied into the new key so existing users preserve their settings seamlessly.
public enum VulmetDefaults {
    public enum Keys {
        public static let globalSteamAntiFlicker = "vulmet.globalSteamAntiFlicker"
        // Legacy compatibility: preserves Steam anti-flicker toggle across Port86 -> Vulmet upgrade.
        // Safe to remove once pre-Vulmet preferences are no longer supported.
        public static let legacyGlobalSteamAntiFlicker = "port86.globalSteamAntiFlicker"

        public static let globalSteamUIScale = "vulmet.globalSteamUIScale"
        // Legacy compatibility: preserves Steam UI scale override across Port86 -> Vulmet upgrade.
        // Safe to remove once pre-Vulmet preferences are no longer supported.
        public static let legacyGlobalSteamUIScale = "port86.globalSteamUIScale"

        public static let managedSteamPrefixPath = "vulmet.managedSteamPrefixPath"
        // Legacy compatibility: preserves custom Steam container path across Port86 -> Vulmet upgrade.
        // Safe to remove once pre-Vulmet preferences are no longer supported.
        public static let legacyManagedSteamPrefixPath = "port86.managedSteamPrefixPath"

        public static let hudBackend = "vulmet.hud.backend"
        public static let mangoHUD = "vulmet.hud.mangohud"
        public static let hudGlobalMode = "vulmet.hud.globalMode"
        // Legacy compatibility: preserves Performance HUD mode across Port86 -> Vulmet upgrade.
        // Safe to remove once pre-Vulmet preferences are no longer supported.
        public static let legacyHUDGlobalMode = "port86.hud.globalMode"

        public static let hudCorner = "vulmet.hud.corner"
        // Legacy compatibility: preserves Performance HUD corner across Port86 -> Vulmet upgrade.
        // Safe to remove once pre-Vulmet preferences are no longer supported.
        public static let legacyHUDCorner = "port86.hud.corner"

        // Must remain dot-free: SwiftUI `@AppStorage` bound to `MenuBarExtra(isInserted:)` falls back
        // from direct UserDefaults KVO to `UserDefaults.didChangeNotification` when the key contains `.`,
        // causing a synchronous main-thread invalidation loop with `NSSceneStatusItem._setVisible:temporary:`.
        public static let menuBarEnabled = "vulmetMenuBarEnabled"
        // Legacy compatibility: preserves MenuBarExtra visibility toggle across Port86 -> Vulmet upgrade.
        // Safe to remove once pre-Vulmet preferences are no longer supported.
        public static let legacyDottedMenuBarEnabled = "vulmet.menuBarEnabled"
        public static let legacyMenuBarEnabled = "port86MenuBarEnabled"

        // Dot-free keys for SwiftUI `@AppStorage` automatic update check preferences & throttling.
        public static let autoCheckUpdates = "vulmetAutoCheckUpdates"
        public static let lastUpdateCheckAt = "vulmetLastUpdateCheckAt"

        // Dot-free keys for background component update checking (Wine / AccelVK / layers / NVK).
        public static let autoCheckComponentUpdates = "vulmetAutoCheckComponentUpdates"
        public static let lastComponentUpdateCheckAt = "vulmetLastComponentUpdateCheckAt"
        public static let skippedComponentVersions = "vulmetSkippedComponentVersions"

        // Global default FSR 4 / OptiScaler configuration (shared by GUI & vulmet-cli).
        public static let fsr4GlobalConfig = "vulmet.fsr4.globalConfig"
    }

    /// Copies a legacy key's value into `newKey` when `newKey` has not been set yet.
    /// Does not delete the legacy key so rolling back to an older build remains non-destructive.
    @discardableResult
    public static func migrateIfNeeded(
        newKey: String,
        legacyKey: String,
        in defaults: UserDefaults = .standard
    ) -> Bool {
        guard defaults.object(forKey: newKey) == nil,
              let legacyValue = defaults.object(forKey: legacyKey) else {
            return false
        }
        defaults.set(legacyValue, forKey: newKey)
        return true
    }

    /// Runs one-time migration for all known legacy keys before SwiftUI `@AppStorage` views bind.
    public static func migrateAllLegacyKeys(in defaults: UserDefaults = .standard) {
        let pairs: [(String, String)] = [
            (Keys.globalSteamAntiFlicker, Keys.legacyGlobalSteamAntiFlicker),
            (Keys.globalSteamUIScale, Keys.legacyGlobalSteamUIScale),
            (Keys.managedSteamPrefixPath, Keys.legacyManagedSteamPrefixPath),
            (Keys.hudGlobalMode, Keys.legacyHUDGlobalMode),
            (Keys.hudCorner, Keys.legacyHUDCorner),
            (Keys.menuBarEnabled, Keys.legacyDottedMenuBarEnabled),
            (Keys.menuBarEnabled, Keys.legacyMenuBarEnabled),
        ]
        for (newKey, legacyKey) in pairs {
            _ = migrateIfNeeded(newKey: newKey, legacyKey: legacyKey, in: defaults)
        }
    }

    public static func bool(
        forKey newKey: String,
        legacyKey: String,
        defaultValue: Bool,
        in defaults: UserDefaults = .standard
    ) -> Bool {
        _ = migrateIfNeeded(newKey: newKey, legacyKey: legacyKey, in: defaults)
        return defaults.object(forKey: newKey) as? Bool ?? defaultValue
    }

    public static func string(
        forKey newKey: String,
        legacyKey: String,
        in defaults: UserDefaults = .standard
    ) -> String? {
        _ = migrateIfNeeded(newKey: newKey, legacyKey: legacyKey, in: defaults)
        return defaults.string(forKey: newKey)
    }
}
