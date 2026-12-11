import Foundation

public enum SoftwareUninstallKind: Equatable, Sendable {
    case greenSymlink(
        symlinkURL: URL,
        resolvedSourceURL: URL?,
        canTrashSource: Bool,
        sourceRefusalReason: String?
    )
    case containerInstalled(
        appDirectoryURL: URL?,
        canTrashDirectory: Bool,
        refusalReason: String?
    )
    case crossoverManaged(bottleName: String)
    case externalOrUnsupported(reason: String)
}

public struct SoftwareUninstallPlan: Equatable, Sendable {
    public let kind: SoftwareUninstallKind
    public let prefixPath: String
    public let executablePath: String

    public init(
        kind: SoftwareUninstallKind,
        prefixPath: String,
        executablePath: String
    ) {
        self.kind = kind
        self.prefixPath = prefixPath
        self.executablePath = executablePath
    }
}

public enum SoftwareUninstallGuard {
    private static let protectedProgramFilesSubdirs: Set<String> = [
        "common files",
        "internet explorer",
        "windows media player",
        "windows nt",
        "windows photo viewer",
        "windows defender",
        "windows mail",
        "windows portable devices",
        "windows sidebar",
        "reference assemblies",
        "msbuild",
        "microsoft.net",
    ]

    private static let protectedUserProfileRoots: Set<String> = [
        "desktop",
        "documents",
        "my documents",
        "downloads",
        "music",
        "my music",
        "pictures",
        "my pictures",
        "videos",
        "my videos",
        "favorites",
        "links",
        "contacts",
        "searches",
        "saved games",
        "start menu",
        "templates",
        "recent",
        "sendto",
        "application data",
        "local settings",
        "temp",
    ]

    private static let protectedAppDataBuckets: Set<String> = [
        "local",
        "roaming",
        "locallow",
        "temp",
    ]

    private static let protectedAppDataLocalSubdirs: Set<String> = [
        "temp",
        "microsoft",
        "programs",
    ]

    private static let protectedAppDataRoamingSubdirs: Set<String> = [
        "microsoft",
    ]

    private static let protectedDriveCRoots: Set<String> = [
        "windows",
        "program files",
        "program files (x86)",
        "programdata",
        "users",
        "vulmetapps",
        "vulmet",
        // Legacy compatibility: keep historical `Port86Apps` / `Port86` folders protected from recursive deletion.
        "port86apps",
        "port86",
        "system32",
        "syswow64",
        "dosdevices",
    ]

    private static let climbableExecutableSubfolders: Set<String> = [
        "bin",
        "bin32",
        "bin64",
        "x64",
        "x86",
        "x86_64",
        "win32",
        "win64",
        "binaries",
        "release",
        "debug",
    ]

    private static let nonClimbableCollectionRoots: Set<String> = [
        "games",
        "apps",
        "applications",
        "programs",
        "software",
        "tools",
    ]

    private static let protectedExternalSystemPaths: Set<String> = [
        "/",
        "/system",
        "/applications",
        "/library",
        "/users",
        "/volumes",
        "/private",
        "/private/var",
        "/private/tmp",
        "/var",
        "/tmp",
        "/usr",
        "/bin",
        "/sbin",
        "/opt",
        "/etc",
        "/dev",
        "/cores",
        "/network",
    ]

    private static let protectedHomeSubdirs: Set<String> = [
        "desktop",
        "downloads",
        "documents",
        "movies",
        "music",
        "pictures",
        "library",
        "public",
        "applications",
    ]

    public static func inspect(
        executablePath: String,
        prefixPath: String,
        isCrossOverBottle: Bool = false,
        crossoverBottleName: String = ""
    ) -> SoftwareUninstallPlan {
        let trimmedExe = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)

        if isCrossOverBottle {
            return SoftwareUninstallPlan(
                kind: .crossoverManaged(bottleName: crossoverBottleName),
                prefixPath: trimmedPrefix,
                executablePath: trimmedExe
            )
        }

        guard !trimmedPrefix.isEmpty else {
            return SoftwareUninstallPlan(
                kind: .externalOrUnsupported(reason: "No Wine container prefix is associated with this item."),
                prefixPath: trimmedPrefix,
                executablePath: trimmedExe
            )
        }

        guard !trimmedExe.isEmpty else {
            return SoftwareUninstallPlan(
                kind: .externalOrUnsupported(reason: "Executable path is empty."),
                prefixPath: trimmedPrefix,
                executablePath: trimmedExe
            )
        }

        if containsParentTraversal(trimmedExe) {
            return SoftwareUninstallPlan(
                kind: .externalOrUnsupported(reason: "Executable path contains parent directory traversal ('..')."),
                prefixPath: trimmedPrefix,
                executablePath: trimmedExe
            )
        }

        let rawPrefixURL = URL(fileURLWithPath: trimmedPrefix).standardizedFileURL
        let realPrefixURL = rawPrefixURL.resolvingSymlinksInPath()
        let rawDriveC = rawPrefixURL.appendingPathComponent("drive_c", isDirectory: true)
        let realDriveC = realPrefixURL.appendingPathComponent("drive_c", isDirectory: true).resolvingSymlinksInPath()

        guard let relFromDriveC = relativeComponents(of: trimmedExe, underAnyOf: [rawDriveC, realDriveC]),
              !relFromDriveC.isEmpty else {
            return SoftwareUninstallPlan(
                kind: .externalOrUnsupported(reason: "Executable is located outside the container's drive_c directory."),
                prefixPath: trimmedPrefix,
                executablePath: trimmedExe
            )
        }

        // 1. Check green symlink under <prefix>/drive_c/VulmetApps/<entryName> (or legacy Port86Apps)
        let appsFolderLower = relFromDriveC.first?.lowercased()
        if relFromDriveC.count >= 2 && (appsFolderLower == "vulmetapps" || appsFolderLower == "port86apps") {
            let entryName = relFromDriveC[1]
            let symlinkURL = realDriveC
                .appendingPathComponent(relFromDriveC[0], isDirectory: true)
                .appendingPathComponent(entryName)

            if isSymbolicLink(symlinkURL) {
                let resolvedSource = resolveSymlinkTarget(symlinkURL)
                if let resolvedSource {
                    let exists = FileManager.default.fileExists(atPath: resolvedSource.path)
                    if !exists {
                        return SoftwareUninstallPlan(
                            kind: .greenSymlink(
                                symlinkURL: symlinkURL,
                                resolvedSourceURL: resolvedSource,
                                canTrashSource: false,
                                sourceRefusalReason: "Linked source folder no longer exists on disk."
                            ),
                            prefixPath: trimmedPrefix,
                            executablePath: trimmedExe
                        )
                    }
                    let check = validateExternalSourceTrashDirectory(resolvedSource, prefixPath: trimmedPrefix)
                    return SoftwareUninstallPlan(
                        kind: .greenSymlink(
                            symlinkURL: symlinkURL,
                            resolvedSourceURL: resolvedSource,
                            canTrashSource: check.allowed,
                            sourceRefusalReason: check.reason
                        ),
                        prefixPath: trimmedPrefix,
                        executablePath: trimmedExe
                    )
                } else {
                    return SoftwareUninstallPlan(
                        kind: .greenSymlink(
                            symlinkURL: symlinkURL,
                            resolvedSourceURL: nil,
                            canTrashSource: false,
                            sourceRefusalReason: "Could not resolve the symbolic link destination."
                        ),
                        prefixPath: trimmedPrefix,
                        executablePath: trimmedExe
                    )
                }
            }
        }

        // 2. Container-installed application under drive_c
        let exeURL = URL(fileURLWithPath: trimmedExe).standardizedFileURL
        let candidateDir = deriveContainerAppDirectory(
            executableURL: exeURL,
            relativeExeComponents: relFromDriveC,
            realDriveC: realDriveC,
            prefixPath: trimmedPrefix
        )
        let validation = validateContainerTrashDirectory(candidateDir, inPrefix: trimmedPrefix)
        return SoftwareUninstallPlan(
            kind: .containerInstalled(
                appDirectoryURL: candidateDir,
                canTrashDirectory: validation.allowed,
                refusalReason: validation.reason
            ),
            prefixPath: trimmedPrefix,
            executablePath: trimmedExe
        )
    }

    public static func validateContainerTrashDirectory(
        _ directoryURL: URL,
        inPrefix prefixPath: String
    ) -> (allowed: Bool, reason: String?) {
        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty else {
            return (false, "Wine prefix path is empty.")
        }

        let rawPath = directoryURL.path
        guard !rawPath.isEmpty else {
            return (false, "Target directory path is empty.")
        }

        if containsParentTraversal(rawPath) {
            return (false, "Path contains parent directory traversal ('..').")
        }

        let rawPrefixURL = URL(fileURLWithPath: trimmedPrefix).standardizedFileURL
        let realPrefixURL = rawPrefixURL.resolvingSymlinksInPath()
        let realDriveC = realPrefixURL.appendingPathComponent("drive_c", isDirectory: true).resolvingSymlinksInPath()
        let driveCPath = stripTrailingSlash(realDriveC.path)

        let stdCandidate = directoryURL.standardizedFileURL
        if isSymbolicLink(stdCandidate) {
            return (false, "Target directory is a symbolic link and cannot be trashed directly as a container folder.")
        }

        let realCandidate = stdCandidate.resolvingSymlinksInPath()
        let candidatePath = stripTrailingSlash(realCandidate.path)

        if candidatePath == stripTrailingSlash(realPrefixURL.path) {
            return (false, "Cannot trash the Wine prefix root directory.")
        }
        if candidatePath == driveCPath {
            return (false, "Cannot trash the container drive_c root directory.")
        }
        guard candidatePath.hasPrefix(driveCPath + "/") else {
            return (false, "Target directory resolves outside the container's drive_c directory.")
        }

        let relPath = String(candidatePath.dropFirst(driveCPath.count + 1))
        let relComponents = relPath.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard !relComponents.isEmpty else {
            return (false, "Cannot trash the container drive_c root directory.")
        }

        let lower = relComponents.map { $0.lowercased() }

        if lower[0] == "windows" {
            return (false, "Cannot trash Windows system directories inside drive_c/windows.")
        }

        if lower[0] == "program files" || lower[0] == "program files (x86)" {
            if lower.count == 1 {
                return (false, "Cannot trash \(relComponents[0]).")
            }
            if protectedProgramFilesSubdirs.contains(lower[1]) {
                return (false, "Cannot trash protected system directory '\(relComponents[0])/\(relComponents[1])'.")
            }
            return (true, nil)
        }

        if lower[0] == "programdata" {
            if lower.count == 1 {
                return (false, "Cannot trash drive_c/ProgramData.")
            }
            if lower[1] == "microsoft" {
                return (false, "Cannot trash protected ProgramData/Microsoft directory.")
            }
            return (true, nil)
        }

        if lower[0] == "users" {
            if lower.count == 1 {
                return (false, "Cannot trash drive_c/users.")
            }
            if lower.count == 2 {
                return (false, "Cannot trash user profile root '\(relComponents[1])'.")
            }
            let sub = lower[2]
            if lower.count == 3 && protectedUserProfileRoots.contains(sub) {
                return (false, "Cannot trash standard user profile folder '\(relComponents[2])'.")
            }
            if sub == "appdata" {
                if lower.count == 3 {
                    return (false, "Cannot trash user AppData root.")
                }
                if lower.count == 4 && protectedAppDataBuckets.contains(lower[3]) {
                    return (false, "Cannot trash user AppData/\(relComponents[3]) root.")
                }
                if lower.count == 5 && lower[3] == "local" && protectedAppDataLocalSubdirs.contains(lower[4]) {
                    return (false, "Cannot trash protected AppData/Local/\(relComponents[4]) folder.")
                }
                if lower.count == 5 && lower[3] == "roaming" && protectedAppDataRoamingSubdirs.contains(lower[4]) {
                    return (false, "Cannot trash protected AppData/Roaming/\(relComponents[4]) folder.")
                }
            }
            return (true, nil)
        }

        if lower[0] == "vulmetapps" || lower[0] == "vulmet" || lower[0] == "port86apps" || lower[0] == "port86" {
            if lower.count == 1 {
                return (false, "Cannot trash protected container folder '\(relComponents[0])'.")
            }
            return (true, nil)
        }

        if lower.count == 1 && protectedDriveCRoots.contains(lower[0]) {
            return (false, "Cannot trash protected root folder '\(relComponents[0])'.")
        }

        return (true, nil)
    }

    public static func validateExternalSourceTrashDirectory(
        _ directoryURL: URL,
        prefixPath: String
    ) -> (allowed: Bool, reason: String?) {
        let rawPath = directoryURL.path
        guard !rawPath.isEmpty else {
            return (false, "Source directory path is empty.")
        }
        if containsParentTraversal(rawPath) {
            return (false, "Source path contains parent directory traversal ('..').")
        }

        let realCandidate = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let candidatePath = stripTrailingSlash(realCandidate.path)
        let lowerCandidate = candidatePath.lowercased()

        if protectedExternalSystemPaths.contains(lowerCandidate) {
            return (false, "Cannot trash protected system directory '\(candidatePath)'.")
        }
        if lowerCandidate.hasPrefix("/system/") {
            return (false, "Cannot trash files inside /System.")
        }

        // Refuse /Volumes/<vol>
        if lowerCandidate.hasPrefix("/volumes/") {
            let remainder = candidatePath.dropFirst("/Volumes/".count)
            let parts = remainder.split(separator: "/").filter { !$0.isEmpty }
            if parts.count <= 1 {
                return (false, "Cannot trash a mounted volume root '\(candidatePath)'.")
            }
        }

        // Refuse /Users/<user> and standard macOS user folders under /Users/<user>/<folder>
        if lowerCandidate.hasPrefix("/users/") {
            let remainder = candidatePath.dropFirst("/Users/".count)
            let parts = remainder.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            if parts.count == 1 {
                return (false, "Cannot trash a user home directory.")
            }
            if parts.count == 2 && protectedHomeSubdirs.contains(parts[1].lowercased()) {
                return (false, "Cannot trash standard user folder '\(parts[1])'.")
            }
        }

        // Also check current user's resolved home directory directly
        let homeReal = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let homePath = stripTrailingSlash(homeReal.path)
        if candidatePath == homePath {
            return (false, "Cannot trash the current user's home directory.")
        }
        if candidatePath.hasPrefix(homePath + "/") {
            let remainder = String(candidatePath.dropFirst(homePath.count + 1))
            let parts = remainder.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            if parts.count == 1 && protectedHomeSubdirs.contains(parts[0].lowercased()) {
                return (false, "Cannot trash standard user folder '\(parts[0])'.")
            }
        }

        // Refuse the Wine prefix itself, any ancestor of the Wine prefix, or directories inside the prefix
        let trimmedPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrefix.isEmpty {
            let realPrefix = URL(fileURLWithPath: trimmedPrefix)
                .standardizedFileURL
                .resolvingSymlinksInPath()
            let realPrefixPath = stripTrailingSlash(realPrefix.path)
            if candidatePath == realPrefixPath {
                return (false, "Cannot trash the Wine prefix itself as an external source.")
            }
            if realPrefixPath.hasPrefix(candidatePath + "/") {
                return (false, "Cannot trash an ancestor directory of the Wine prefix.")
            }
            if candidatePath.hasPrefix(realPrefixPath + "/") {
                return (false, "External source points inside the Wine prefix.")
            }
        }

        return (true, nil)
    }

    // MARK: - Private Helpers

    private static func deriveContainerAppDirectory(
        executableURL: URL,
        relativeExeComponents: [String],
        realDriveC: URL,
        prefixPath: String
    ) -> URL {
        // Executable sits directly in drive_c -> parent is drive_c (will be refused by validator).
        guard relativeExeComponents.count >= 2 else {
            return realDriveC
        }

        // Reconstruct parent directory under realDriveC without resolving intermediate symlinks yet
        // so validateContainerTrashDirectory can detect symlink escapes cleanly.
        var dirComponents = Array(relativeExeComponents.dropLast())
        var candidate = buildURL(base: realDriveC, components: dirComponents)

        // If the executable itself is inside a symlinked path inside drive_c, keep immediate parent
        // so validator catches it directly.
        let directCheck = validateContainerTrashDirectory(candidate, inPrefix: prefixPath)
        guard directCheck.allowed else {
            return candidate
        }

        // Climb cleanly out of standard executable subfolders (e.g. bin, x64, Win64, Binaries/Win64)
        // while ensuring the parent remains a valid, non-collection app directory.
        while dirComponents.count >= 2,
              let last = dirComponents.last?.lowercased(),
              climbableExecutableSubfolders.contains(last) {
            let parentComponents = Array(dirComponents.dropLast())
            if parentComponents.count == 1 && nonClimbableCollectionRoots.contains(parentComponents[0].lowercased()) {
                break
            }
            let parentURL = buildURL(base: realDriveC, components: parentComponents)
            let parentCheck = validateContainerTrashDirectory(parentURL, inPrefix: prefixPath)
            guard parentCheck.allowed else {
                break
            }
            dirComponents = parentComponents
            candidate = parentURL
        }

        return candidate
    }

    private static func buildURL(base: URL, components: [String]) -> URL {
        components.reduce(base) { partial, component in
            partial.appendingPathComponent(component, isDirectory: true)
        }
    }

    private static func relativeComponents(of path: String, underAnyOf roots: [URL]) -> [String]? {
        let stdPath = stripTrailingSlash(URL(fileURLWithPath: path).standardizedFileURL.path)
        for root in roots {
            let rootPath = stripTrailingSlash(root.standardizedFileURL.path)
            if stdPath.hasPrefix(rootPath + "/") {
                let rel = String(stdPath.dropFirst(rootPath.count + 1))
                return rel.split(separator: "/").map(String.init).filter { !$0.isEmpty }
            }
        }
        return nil
    }

    private static func containsParentTraversal(_ path: String) -> Bool {
        path.split(separator: "/").contains("..")
    }

    private static func stripTrailingSlash(_ path: String) -> String {
        if path == "/" { return "/" }
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        if let rv = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]), rv.isSymbolicLink == true {
            return true
        }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            return true
        }
        return false
    }

    private static func resolveSymlinkTarget(_ symlinkURL: URL) -> URL? {
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: symlinkURL.path),
              !dest.isEmpty else {
            return nil
        }
        let targetURL: URL
        if dest.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: dest)
        } else {
            targetURL = symlinkURL.deletingLastPathComponent().appendingPathComponent(dest)
        }
        return targetURL.standardizedFileURL.resolvingSymlinksInPath()
    }
}
