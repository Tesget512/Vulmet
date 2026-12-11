import Foundation

/// Pure-Swift Steam library discovery and `appmanifest_*.acf` scanner that works with
/// any Wine prefix (whether Steam was installed via Vulmet or manually by the user)
/// and resolves `libraryfolders.vdf` plus extra mounted drives (`dosdevices/`).
public enum SteamLibraryScanner {
    /// Unescapes Valve KeyValues/VDF string escapes (`\\` -> `\`, `\"` -> `"`).
    public static func unescapeVDFString(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        var idx = raw.startIndex
        while idx < raw.endIndex {
            let ch = raw[idx]
            let next = raw.index(after: idx)
            if ch == "\\", next < raw.endIndex {
                let escaped = raw[next]
                switch escaped {
                case "\\":
                    result.append("\\")
                    idx = raw.index(after: next)
                    continue
                case "\"":
                    result.append("\"")
                    idx = raw.index(after: next)
                    continue
                case "t":
                    result.append("\t")
                    idx = raw.index(after: next)
                    continue
                case "n":
                    result.append("\n")
                    idx = raw.index(after: next)
                    continue
                default:
                    break
                }
            }
            result.append(ch)
            idx = next
        }
        return result
    }

    /// Parses a Valve KeyValues/VDF line into quoted string tokens (handling escaped quotes/backslashes).
    private static func quotedTokens(in line: String) -> [String] {
        var tokens: [String] = []
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "/" {
                let next = line.index(after: idx)
                if next < line.endIndex && line[next] == "/" {
                    break
                }
            }
            if ch == "\"" {
                idx = line.index(after: idx)
                var raw = ""
                while idx < line.endIndex {
                    let inner = line[idx]
                    if inner == "\\" {
                        let next = line.index(after: idx)
                        if next < line.endIndex {
                            raw.append(inner)
                            raw.append(line[next])
                            idx = line.index(after: next)
                            continue
                        }
                    }
                    if inner == "\"" {
                        idx = line.index(after: idx)
                        break
                    }
                    raw.append(inner)
                    idx = line.index(after: idx)
                }
                tokens.append(unescapeVDFString(raw))
                continue
            }
            idx = line.index(after: idx)
        }
        return tokens
    }

    /// Extracts library folder paths from `libraryfolders.vdf` (supporting both modern nested
    /// `"0" { "path" "C:\\..." }` and legacy flat `"1" "D:\\SteamLibrary"` formats).
    public static func parseLibraryFolderPaths(vdfText: String) -> [String] {
        var results: [String] = []
        var seen = Set<String>()
        var braceDepth = 0
        var pendingSection: String? = nil
        var sectionStack: [String] = []

        for rawLine in vdfText.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("//") {
                continue
            }
            if trimmed == "{" {
                braceDepth += 1
                sectionStack.append((pendingSection ?? "").lowercased())
                pendingSection = nil
                continue
            }
            if trimmed == "}" {
                braceDepth = max(0, braceDepth - 1)
                if !sectionStack.isEmpty {
                    sectionStack.removeLast()
                }
                pendingSection = nil
                continue
            }

            let tokens = quotedTokens(in: trimmed)
            if tokens.count == 1 {
                pendingSection = tokens[0]
                if trimmed.hasSuffix("{") {
                    braceDepth += 1
                    sectionStack.append(tokens[0].lowercased())
                    pendingSection = nil
                }
                continue
            }

            guard tokens.count >= 2 else { continue }
            let key = tokens[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = tokens[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }

            let lowerKey = key.lowercased()
            let insideAppsBlock = sectionStack.last == "apps"
            guard !insideAppsBlock else { continue }

            let isModernPath = lowerKey == "path"
            let isLegacyNumericPath = braceDepth == 1
                && !key.isEmpty
                && key.allSatisfy(\.isNumber)
                && (value.contains("\\") || value.contains("/") || value.contains(":"))

            if isModernPath || isLegacyNumericPath {
                let dedupeKey = value.lowercased()
                if seen.insert(dedupeKey).inserted {
                    results.append(value)
                }
            }
        }
        return results
    }

    /// Resolves a Windows (`C:\...`, `D:\...`, `Z:\...`) or POSIX path inside a Wine prefix
    /// via `<prefix>/dosdevices/<letter>:` symlinks, walking path components case-insensitively.
    public static func resolveWindowsPath(
        _ rawPath: String,
        inPrefix prefixPath: String,
        fileManager: FileManager = .default
    ) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL
        }

        let chars = Array(trimmed)
        guard chars.count >= 2, chars[1] == ":" else {
            return nil
        }
        let driveChar = String(chars[0]).lowercased()
        guard driveChar.unicodeScalars.first.map({ $0.value >= 97 && $0.value <= 122 }) == true else {
            return nil
        }

        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        let dosDevicesURL = prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
        let driveLinkURL = dosDevicesURL.appendingPathComponent("\(driveChar):")

        let driveBaseURL: URL
        if let rawDest = try? fileManager.destinationOfSymbolicLink(atPath: driveLinkURL.path) {
            if rawDest.hasPrefix("/") {
                driveBaseURL = URL(fileURLWithPath: rawDest, isDirectory: true).standardizedFileURL
            } else {
                driveBaseURL = URL(fileURLWithPath: rawDest, relativeTo: dosDevicesURL).standardizedFileURL
            }
        } else if fileManager.fileExists(atPath: driveLinkURL.path) {
            driveBaseURL = driveLinkURL.resolvingSymlinksInPath().standardizedFileURL
        } else if driveChar == "c" {
            driveBaseURL = prefixURL.appendingPathComponent("drive_c", isDirectory: true).standardizedFileURL
        } else if driveChar == "z" {
            driveBaseURL = URL(fileURLWithPath: "/", isDirectory: true)
        } else {
            return nil
        }

        let remainder = String(trimmed.dropFirst(2))
            .replacingOccurrences(of: "\\", with: "/")
        let components = remainder
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != "." }

        var current = driveBaseURL
        for comp in components {
            if comp == ".." {
                current = current.deletingLastPathComponent()
                continue
            }
            let direct = current.appendingPathComponent(comp)
            if fileManager.fileExists(atPath: direct.path) {
                current = direct
                continue
            }
            if let entries = try? fileManager.contentsOfDirectory(atPath: current.path),
               let matched = entries.first(where: { $0.caseInsensitiveCompare(comp) == .orderedSame }) {
                current = current.appendingPathComponent(matched)
            } else {
                current = direct
            }
        }
        return current.standardizedFileURL
    }

    /// Resolves the macOS host URL of a Steam installation inside `prefixPath`, checking optional
    /// item paths first (to support arbitrary self-installed locations) and falling back to
    /// standard `Program Files (x86)/Steam`, `Program Files/Steam`, and `drive_c/Steam`.
    public static func resolveSteamRoot(
        prefixPath: String,
        itemExePath: String? = nil,
        itemWorkingDir: String? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let cleanPrefix = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidateDirs: [URL] = []

        if let rawWork = itemWorkingDir?.trimmingCharacters(in: .whitespacesAndNewlines), !rawWork.isEmpty {
            if let resolved = resolveWindowsPath(rawWork, inPrefix: cleanPrefix, fileManager: fileManager) {
                candidateDirs.append(resolved)
            }
        }
        if let rawExe = itemExePath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawExe.isEmpty {
            if let resolved = resolveWindowsPath(rawExe, inPrefix: cleanPrefix, fileManager: fileManager) {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                    candidateDirs.append(resolved)
                } else {
                    candidateDirs.append(resolved.deletingLastPathComponent())
                }
            }
        }

        for dir in candidateDirs {
            if isLikelySteamRoot(dir, fileManager: fileManager) {
                return dir.standardizedFileURL
            }
        }

        if !cleanPrefix.isEmpty {
            if let standard = SteamIsolationManager.findSteamRoot(in: cleanPrefix) {
                return standard.standardizedFileURL
            }
            let driveCSteam = URL(fileURLWithPath: cleanPrefix, isDirectory: true)
                .appendingPathComponent("drive_c/Steam", isDirectory: true)
                .standardizedFileURL
            if isLikelySteamRoot(driveCSteam, fileManager: fileManager) {
                return driveCSteam
            }
        }
        return nil
    }

    public static func isLikelySteamRoot(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        for exe in ["Steam.exe", "steam.exe"] {
            if fileManager.fileExists(atPath: url.appendingPathComponent(exe).path) {
                return true
            }
        }
        if steamAppsDirectory(in: url, fileManager: fileManager) != nil {
            return true
        }
        return false
    }

    /// Returns the `Steam.exe` (or `steam.exe`) URL inside `steamRoot`.
    public static func steamExecutableURL(in steamRoot: URL, fileManager: FileManager = .default) -> URL {
        for name in ["Steam.exe", "steam.exe"] {
            let candidate = steamRoot.appendingPathComponent(name)
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return steamRoot.appendingPathComponent("steam.exe")
    }

    /// Resolves `<libraryRoot>/steamapps` case-insensitively, or accepts `<libraryRoot>` directly
    /// if the caller passed a `steamapps` directory itself.
    public static func steamAppsDirectory(in libraryRoot: URL, fileManager: FileManager = .default) -> URL? {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: libraryRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        if libraryRoot.lastPathComponent.caseInsensitiveCompare("steamapps") == .orderedSame {
            return libraryRoot.standardizedFileURL
        }
        for candidateName in ["steamapps", "SteamApps"] {
            let sub = libraryRoot.appendingPathComponent(candidateName, isDirectory: true)
            var subIsDir: ObjCBool = false
            if fileManager.fileExists(atPath: sub.path, isDirectory: &subIsDir), subIsDir.boolValue {
                return sub.standardizedFileURL
            }
        }
        if let entries = try? fileManager.contentsOfDirectory(atPath: libraryRoot.path),
           let match = entries.first(where: { $0.caseInsensitiveCompare("steamapps") == .orderedSame }) {
            let sub = libraryRoot.appendingPathComponent(match, isDirectory: true)
            var subIsDir: ObjCBool = false
            if fileManager.fileExists(atPath: sub.path, isDirectory: &subIsDir), subIsDir.boolValue {
                return sub.standardizedFileURL
            }
        }
        return nil
    }

    /// Normalizes a candidate library directory so that passing either `<lib>` or `<lib>/steamapps`
    /// produces the library root `<lib>`.
    private static func normalizeLibraryRoot(_ url: URL) -> URL {
        let std = url.standardizedFileURL
        if std.lastPathComponent.caseInsensitiveCompare("steamapps") == .orderedSame {
            return std.deletingLastPathComponent().standardizedFileURL
        }
        return std
    }

    private static func canonicalLibraryKey(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
    }

    /// Discovers all Steam library roots for a container by combining:
    /// 1) Primary `steamRoot`
    /// 2) Every path listed in `<steamRoot>/steamapps/libraryfolders.vdf` & `config/libraryfolders.vdf`
    /// 3) Extra mounted non-C:/Z: Wine drives (`dosdevices/<letter>:`) containing `steamapps` or `SteamLibrary/steamapps`
    /// 4) Caller-provided `extraLibraryURLs`
    public static func discoverLibraryRoots(
        prefixPath: String?,
        steamRoot: URL,
        extraLibraryURLs: [URL] = [],
        fileManager: FileManager = .default
    ) -> [URL] {
        var roots: [URL] = []
        var seen = Set<String>()

        func appendIfValid(_ rawURL: URL) {
            let normalized = normalizeLibraryRoot(rawURL)
            guard steamAppsDirectory(in: normalized, fileManager: fileManager) != nil else { return }
            let key = canonicalLibraryKey(normalized)
            if seen.insert(key).inserted {
                roots.append(normalized)
            }
        }

        let primaryNorm = normalizeLibraryRoot(steamRoot)
        appendIfValid(primaryNorm)

        // Parse libraryfolders.vdf from both steamapps/ and config/.
        let cleanPrefix = prefixPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var vdfCandidates: [URL] = []
        if let primarySteamApps = steamAppsDirectory(in: primaryNorm, fileManager: fileManager) {
            vdfCandidates.append(primarySteamApps.appendingPathComponent("libraryfolders.vdf"))
        }
        vdfCandidates.append(primaryNorm.appendingPathComponent("config/libraryfolders.vdf"))

        for vdfURL in vdfCandidates {
            guard let vdfText = try? String(contentsOf: vdfURL, encoding: .utf8) else { continue }
            for rawFolder in parseLibraryFolderPaths(vdfText: vdfText) {
                if !cleanPrefix.isEmpty,
                   let resolved = resolveWindowsPath(rawFolder, inPrefix: cleanPrefix, fileManager: fileManager) {
                    appendIfValid(resolved)
                } else if rawFolder.hasPrefix("/") {
                    appendIfValid(URL(fileURLWithPath: rawFolder, isDirectory: true))
                }
            }
        }

        // Check mounted extra Wine drives (D:..Y:, excluding C: and Z:) for direct Steam libraries.
        if !cleanPrefix.isEmpty {
            let drives = PrefixCloneAndDrives.listDrives(prefixPath: cleanPrefix)
            for drive in drives where drive.exists && drive.letter != "C" && drive.letter != "Z" {
                let driveRoot = URL(fileURLWithPath: drive.resolved, isDirectory: true)
                appendIfValid(driveRoot)
                appendIfValid(driveRoot.appendingPathComponent("SteamLibrary", isDirectory: true))
                appendIfValid(driveRoot.appendingPathComponent("Steam", isDirectory: true))
            }
        }

        for extra in extraLibraryURLs {
            appendIfValid(extra)
        }

        // Even if primary steamapps directory hasn't been created yet, keep primary root when nothing else matched.
        if roots.isEmpty {
            roots.append(primaryNorm)
        }
        return roots
    }

    /// Scans all Steam libraries belonging to `steamRoot` (and optional `prefixPath` / `extraLibraryURLs`),
    /// excluding Steam redistributables/runtimes/tools and deduplicating games by `appid`.
    public static func scanGames(
        inPrefix prefixPath: String? = nil,
        steamRoot: URL,
        extraLibraryURLs: [URL] = [],
        fileManager: FileManager = .default
    ) -> SteamScanResponse {
        let libraryRoots = discoverLibraryRoots(
            prefixPath: prefixPath,
            steamRoot: steamRoot,
            extraLibraryURLs: extraLibraryURLs,
            fileManager: fileManager
        )

        var appsByID: [String: SteamGame] = [:]
        var libraryRecords: [SteamLibraryRecord] = []
        var skipped: [SteamSkippedGame] = []
        var seenSkipped = Set<String>()

        for libRoot in libraryRoots {
            guard let steamApps = steamAppsDirectory(in: libRoot, fileManager: fileManager),
                  let files = try? fileManager.contentsOfDirectory(
                      at: steamApps,
                      includingPropertiesForKeys: nil,
                      options: [.skipsHiddenFiles]
                  ) else {
                libraryRecords.append(SteamLibraryRecord(path: libRoot.path, apps: []))
                continue
            }

            var libAppIDs: [String] = []
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where file.lastPathComponent.lowercased().hasPrefix("appmanifest_")
                && file.pathExtension.lowercased() == "acf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let appid = extractVDFValue(key: "appid", from: text)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let name = extractVDFValue(key: "name", from: text)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let installdir = extractVDFValue(key: "installdir", from: text)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let stateStr = extractVDFValue(key: "StateFlags", from: text) ?? "4"
                let sizeOnDisk = extractVDFValue(key: "SizeOnDisk", from: text).flatMap(Int64.init)
                guard !appid.isEmpty, !name.isEmpty else { continue }

                if SteamLibraryMerger.isNonGameTool(appID: appid, name: name, installDir: installdir) {
                    let skipKey = "\(appid)|non-game-tool"
                    if seenSkipped.insert(skipKey).inserted {
                        skipped.append(SteamSkippedGame(
                            appid: appid,
                            reason: "non-game-tool",
                            manifestPath: file.path
                        ))
                    }
                    continue
                }

                let installPath = steamApps
                    .appendingPathComponent("common", isDirectory: true)
                    .appendingPathComponent(installdir, isDirectory: true)
                    .path
                let flags = Int(stateStr) ?? 4
                let installed = (flags & 4) != 0
                let game = SteamGame(
                    appid: appid,
                    name: name,
                    installdir: installdir,
                    libraryPath: libRoot.path,
                    installPath: installPath,
                    stateFlags: flags,
                    installed: installed,
                    manifestPath: file.path,
                    sizeOnDisk: sizeOnDisk
                )

                if let existing = appsByID[appid] {
                    // Prefer an installed entry over an uninstalled/stale manifest.
                    if !existing.installed && game.installed {
                        appsByID[appid] = game
                    }
                } else {
                    appsByID[appid] = game
                    libAppIDs.append(appid)
                }
            }
            libraryRecords.append(SteamLibraryRecord(path: libRoot.path, apps: libAppIDs))
        }

        let sortedApps = appsByID.values.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.appid < rhs.appid
        }

        return SteamScanResponse(
            ok: true,
            apps: sortedApps,
            libraries: libraryRecords,
            skipped: skipped
        )
    }

    /// Resolves a game's installation folder across the primary Steam root and all extra libraries
    /// declared in `libraryfolders.vdf` or mounted in the Wine prefix.
    public static func resolveGameInstallDirectory(
        appID: String,
        steamRoot: URL,
        prefixPath: String? = nil,
        fileManager: FileManager = .default
    ) -> URL? {
        let cleanID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SteamArtworkResolver.isValidAppID(cleanID) else { return nil }
        let libraries = discoverLibraryRoots(
            prefixPath: prefixPath,
            steamRoot: steamRoot,
            fileManager: fileManager
        )
        for lib in libraries {
            guard let steamApps = steamAppsDirectory(in: lib, fileManager: fileManager) else { continue }
            let manifest = steamApps.appendingPathComponent("appmanifest_\(cleanID).acf")
            guard let text = try? String(contentsOf: manifest, encoding: .utf8),
                  let installDir = extractVDFValue(key: "installdir", from: text),
                  !installDir.isEmpty else {
                continue
            }
            let dir = steamApps
                .appendingPathComponent("common", isDirectory: true)
                .appendingPathComponent(installDir, isDirectory: true)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
                return dir.standardizedFileURL
            }
        }
        return nil
    }

    /// Extracts a simple `"key" "value"` entry from an `.acf` / `.vdf` manifest text.
    public static func extractVDFValue(key: String, from text: String) -> String? {
        for rawLine in text.components(separatedBy: .newlines) {
            let tokens = quotedTokens(in: rawLine)
            guard tokens.count >= 2 else { continue }
            if tokens[0].caseInsensitiveCompare(key) == .orderedSame {
                return tokens[1]
            }
        }
        return nil
    }
}
