import Foundation

/// Canonical macOS directory paths for Vulmet application support, caches, and logs.
public enum VulmetPaths {
    public static func supportDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL? = nil
    ) -> URL {
        if let raw = environment["VULMET_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        }
        // Legacy compatibility: honor read-only `PORT86_DATA_DIR` for existing user scripts/launchers.
        // Safe to remove once external scripts have migrated to `VULMET_DATA_DIR`.
        if let raw = environment["PORT86_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        }

        let base = applicationSupport
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Vulmet", isDirectory: true)
    }

    public static func cachesDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Caches/Vulmet", isDirectory: true)
            .standardizedFileURL
    }

    public static func logsDirectory(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Logs/Vulmet", isDirectory: true)
            .standardizedFileURL
    }
}
