import Foundation

/// Pure lifecycle policy governing whether closing the last main window terminates Vulmet
/// or keeps the process alive for menu bar controls and in-flight background work.
public enum AppTerminationPolicy {
    public static let defaultMenuBarEnabled = true

    /// Reads the menu bar keep-alive preference using the same default (`true`) as SwiftUI `@AppStorage`.
    public static func isMenuBarEnabled(in defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: VulmetDefaults.Keys.menuBarEnabled) != nil {
            return defaults.bool(forKey: VulmetDefaults.Keys.menuBarEnabled)
        }
        if defaults.object(forKey: VulmetDefaults.Keys.legacyDottedMenuBarEnabled) != nil {
            return defaults.bool(forKey: VulmetDefaults.Keys.legacyDottedMenuBarEnabled)
        }
        if defaults.object(forKey: VulmetDefaults.Keys.legacyMenuBarEnabled) != nil {
            return defaults.bool(forKey: VulmetDefaults.Keys.legacyMenuBarEnabled)
        }
        return defaultMenuBarEnabled
    }

    /// Returns `true` ONLY when menu bar keep-alive is disabled AND the app has no active
    /// operations, downloads, or running sessions.
    public static func shouldTerminateAfterLastWindowClosed(
        menuBarEnabled: Bool,
        hasActiveOperations: Bool,
        hasActiveDownloads: Bool,
        hasRunningSessions: Bool
    ) -> Bool {
        if menuBarEnabled {
            return false
        }
        if hasActiveOperations || hasActiveDownloads || hasRunningSessions {
            return false
        }
        return true
    }
}
