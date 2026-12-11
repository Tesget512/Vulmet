import Darwin
import Foundation

public struct NativeScannedExecutable: Equatable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let relativePath: String
    public let depth: Int
    public let size: UInt64
    public let score: Int
    public let reasons: [String]
    public let windowsPath: String?
    public let windowsWorkdir: String?

    public init(
        name: String,
        path: String,
        relativePath: String,
        depth: Int,
        size: UInt64,
        score: Int,
        reasons: [String],
        windowsPath: String?,
        windowsWorkdir: String?
    ) {
        self.name = name
        self.path = path
        self.relativePath = relativePath
        self.depth = depth
        self.size = size
        self.score = score
        self.reasons = reasons
        self.windowsPath = windowsPath
        self.windowsWorkdir = windowsWorkdir
    }
}

public struct NativeScanExeResult: Equatable, Sendable {
    public let ok: Bool
    public let folder: String
    public let candidates: [NativeScannedExecutable]
    public let recommended: NativeScannedExecutable?
    public let autoSelect: Bool
}

public struct NativeLinkFolderResult: Equatable, Sendable {
    public let ok: Bool
    public let sourcePath: String
    public let linkPath: String
    public let windowsDir: String?
    public let candidates: [NativeScannedExecutable]
    public let recommended: NativeScannedExecutable?
    public let autoSelect: Bool
}

public struct NativeDiscoveredShortcut: Equatable, Hashable, Sendable {
    public let lnkPath: String
    public let title: String
    public let name: String
    public let targetWinPath: String
    public let targetHostPath: String?
    public let workingDir: String
    public let arguments: String
    public let iconLocation: String

    public init(
        lnkPath: String,
        title: String,
        name: String,
        targetWinPath: String,
        targetHostPath: String?,
        workingDir: String,
        arguments: String,
        iconLocation: String
    ) {
        self.lnkPath = lnkPath
        self.title = title
        self.name = name
        self.targetWinPath = targetWinPath
        self.targetHostPath = targetHostPath
        self.workingDir = workingDir
        self.arguments = arguments
        self.iconLocation = iconLocation
    }
}

public struct NativeInstallDiscoveryResult: Equatable, Sendable {
    public let discoveredApps: [NativeDiscoveredShortcut]
    public let newLnkCount: Int
    public let isFallback: Bool
}

public enum WindowsDiscoveryError: LocalizedError, Equatable {
    case sourceFolderMissing(String)
    case invalidPrefixPath(String)
    case invalidLnkFile(String)

    public var errorDescription: String? {
        switch self {
        case .sourceFolderMissing(let path):
            return "Folder does not exist or is not a directory: \(path)"
        case .invalidPrefixPath(let path):
            return "Invalid prefix directory: \(path)"
        case .invalidLnkFile(let reason):
            return "Invalid Windows .lnk shortcut: \(reason)"
        }
    }
}

/// Pure-Swift implementation of green-folder symlinking, heuristic `.exe` scanning,
/// MS-SHLLINK `.lnk` binary parsing, and post-install shortcut discovery.
public enum WindowsAppDiscovery {
    public static let pruneScanDirs: Set<String> = [
        "_commonredist",
        "redist",
        "directx",
        "vcredist",
        "installer",
        "__installer",
        "support",
        "bonus",
        "soundtrack",
        ".git",
        "node_modules",
        "crashhandler",
        "crashreporter",
        "easyanticheat",
        "battleye",
        "__macosx",
    ]

    public static let noiseExePrefixes: [String] = [
        "unins",
        "uninstall",
        "vc_redist",
        "vcredist",
        "dxsetup",
        "dxwebsetup",
        "dotnet",
        "ndp",
        "crashreport",
        "crashhandler",
        "unitycrashhandler",
        "ue4prereq",
        "ueprereq",
        "easyanticheat",
        "battleye",
        "createdump",
        "cefprocess",
        "qtwebengineprocess",
        "zfgamebrowser",
        "physx",
        "openal",
    ]

    public static let noiseExeExact: Set<String> = [
        "7za.exe",
        "7z.exe",
        "updater.exe",
        "autoupdate.exe",
    ]

    private static let skipShortcutTitleKeywords: [String] = [
        "uninstall", "remove ", "readme", "manual", "help",
        "documentation", "website", "url", "卸载", "帮助", "说明",
    ]

    // MARK: - Path Mapping

    public static func hostToWindowsPath(_ hostPath: URL, driveC: URL) -> String? {
        let resolvedHost = hostPath.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedDriveC = driveC.standardizedFileURL.resolvingSymlinksInPath().path
        if let mapped = relativeToWindowsC(path: resolvedHost, base: resolvedDriveC) {
            return mapped
        }
        // Lexical match for symlinked folders under drive_c/VulmetApps/<app>/... (or legacy Port86Apps)
        let lexHost = hostPath.standardizedFileURL.path
        let lexDriveC = driveC.standardizedFileURL.path
        return relativeToWindowsC(path: lexHost, base: lexDriveC)
    }

    private static func relativeToWindowsC(path: String, base: String) -> String? {
        let normBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        if path == normBase {
            return "C:\\"
        }
        let prefix = normBase + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let rel = String(path.dropFirst(prefix.count))
        return "C:\\" + rel.replacingOccurrences(of: "/", with: "\\")
    }

    public static func windowsToHostPath(_ winPath: String, driveC: URL) -> URL? {
        let raw = winPath.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        guard raw.count >= 2 else { return nil }
        let chars = Array(raw)
        guard chars[1] == ":" && (chars[0] == "C" || chars[0] == "c") else { return nil }
        let rest = String(chars.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
        let parts = rest.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        let fm = FileManager.default
        var cur = driveC.standardizedFileURL
        for part in parts {
            let exact = cur.appendingPathComponent(part)
            if fm.fileExists(atPath: exact.path) || (try? fm.destinationOfSymbolicLink(atPath: exact.path)) != nil {
                cur = exact
                continue
            }
            if let children = try? fm.contentsOfDirectory(at: cur, includingPropertiesForKeys: nil, options: []) {
                let low = part.lowercased()
                if let matched = children.first(where: { $0.lastPathComponent.lowercased() == low }) {
                    cur = matched
                    continue
                }
            }
            cur = exact
        }
        return cur
    }

    public static func isPEExecutable(at url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let magic = try? fh.read(upToCount: 2), magic.count == 2 else { return false }
        return magic[0] == 0x4D && magic[1] == 0x5A // "MZ"
    }

    // MARK: - Green Folder Symlink

    public static func linkGreenFolder(
        prefixPath: String,
        sourceURL: URL,
        customName: String? = nil
    ) throws -> NativeLinkFolderResult {
        let fm = FileManager.default
        let prefixURL = try WineRegistryEditor.validatePrefixRoot(prefixPath)
        let stdSource = sourceURL.standardizedFileURL
        var isSrcDir: ObjCBool = false
        guard fm.fileExists(atPath: stdSource.path, isDirectory: &isSrcDir), isSrcDir.boolValue else {
            throw WindowsDiscoveryError.sourceFolderMissing(stdSource.path)
        }

        let driveC = prefixURL.appendingPathComponent("drive_c", isDirectory: true)
        let appsRoot = driveC.appendingPathComponent("VulmetApps", isDirectory: true)
        try fm.createDirectory(at: appsRoot, withIntermediateDirectories: true)

        let rawBaseName = (customName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? customName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : stdSource.lastPathComponent
        let safeBase = sanitizeFolderName(rawBaseName)

        var candidateName = safeBase
        var linkURL = appsRoot.appendingPathComponent(candidateName)
        var suffix = 2
        var needCreate = true

        while fm.fileExists(atPath: linkURL.path) || (try? fm.destinationOfSymbolicLink(atPath: linkURL.path)) != nil {
            if let dest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path),
               URL(fileURLWithPath: dest).standardizedFileURL.path == stdSource.path {
                needCreate = false
                break
            }
            candidateName = "\(safeBase)-\(suffix)"
            linkURL = appsRoot.appendingPathComponent(candidateName)
            suffix += 1
        }

        if needCreate {
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: stdSource.path)
        }

        let scan = try scanFolderExecutables(folderURL: linkURL, prefixPath: prefixURL.path)
        let winDir = hostToWindowsPath(linkURL, driveC: driveC)
        return NativeLinkFolderResult(
            ok: true,
            sourcePath: stdSource.path,
            linkPath: linkURL.path,
            windowsDir: winDir,
            candidates: scan.candidates,
            recommended: scan.recommended,
            autoSelect: scan.autoSelect
        )
    }

    private static func sanitizeFolderName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\\0\r\n")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "App" : cleaned
    }

    // MARK: - Heuristic Executable Scanner

    public static func scanFolderExecutables(
        folderURL: URL,
        prefixPath: String? = nil,
        maxDepth: Int = 6
    ) throws -> NativeScanExeResult {
        let fm = FileManager.default
        let lexFolder = folderURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: lexFolder.path, isDirectory: &isDir), isDir.boolValue else {
            throw WindowsDiscoveryError.sourceFolderMissing(lexFolder.path)
        }

        let driveC: URL? = prefixPath.flatMap { raw -> URL? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            return URL(fileURLWithPath: t, isDirectory: true).standardizedFileURL.appendingPathComponent("drive_c", isDirectory: true)
        }
        let folderStem = alphanumericLower(lexFolder.lastPathComponent)

        var nonSetup: [NativeScannedExecutable] = []
        var setupFallback: [NativeScannedExecutable] = []
        var visitedInodes = Set<InodeKey>()

        func walk(dir: URL, relPrefix: String, depth: Int) {
            var st = stat()
            guard stat(dir.path, &st) == 0 else { return }
            let key = InodeKey(dev: st.st_dev, ino: st.st_ino)
            guard visitedInodes.insert(key).inserted else { return }

            guard let childNames = try? fm.contentsOfDirectory(atPath: dir.path) else {
                return
            }
            let sorted = childNames.sorted().map { dir.appendingPathComponent($0) }
            var subdirs: [(URL, String)] = []

            for child in sorted {
                let name = child.lastPathComponent
                var cst = stat()
                guard stat(child.path, &cst) == 0 else { continue }
                let isChildDir = (cst.st_mode & S_IFMT) == S_IFDIR
                let isChildReg = (cst.st_mode & S_IFMT) == S_IFREG
                let relPath = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"

                if isChildDir {
                    if depth < maxDepth {
                        let dl = name.lowercased()
                        if !dl.hasPrefix("."),
                           !pruneScanDirs.contains(dl),
                           !dl.contains("redist"),
                           !dl.contains("crash"),
                           !dl.contains("anticheat") {
                            subdirs.append((child, relPath))
                        }
                    }
                    continue
                }

                guard isChildReg else { continue }
                let low = name.lowercased()
                guard low.hasSuffix(".exe") else { continue }
                if noiseExeExact.contains(low) || noiseExePrefixes.contains(where: { low.hasPrefix($0) }) {
                    continue
                }
                if low.contains("crashreport") || low.contains("crashhandler") || low.contains("redist") {
                    continue
                }
                guard isPEExecutable(at: child) else { continue }

                let fsize = UInt64(max(0, Int64(cst.st_size)))
                let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
                let stemClean = alphanumericLower(stem)

                var score = 100 - depth * 15
                var reasons = ["depth=\(depth)"]
                if !folderStem.isEmpty && !stemClean.isEmpty {
                    if stemClean == folderStem {
                        score += 45
                        reasons.append("matches_folder_name")
                    } else if stemClean.contains(folderStem) || folderStem.contains(stemClean) {
                        score += 25
                        reasons.append("partial_folder_match")
                    }
                }
                let relLow = "/" + relPath.lowercased()
                if low.contains("-win64-shipping.exe") {
                    score += 20
                    reasons.append("ue_shipping_binary")
                } else if relLow.contains("/binaries/win64/") || relLow.contains("/bin/") || relLow.contains("/x64/") {
                    score += 12
                    reasons.append("bin_subdir")
                }
                if low.contains("launcher") {
                    score -= 5
                }
                score += Int(min(Double(fsize) / (1024.0 * 1024.0), 20.0))

                let winPath = driveC.flatMap { hostToWindowsPath(child, driveC: $0) }
                let winWorkdir = driveC.flatMap { hostToWindowsPath(dir, driveC: $0) }
                let entry = NativeScannedExecutable(
                    name: name,
                    path: child.path,
                    relativePath: relPath,
                    depth: depth,
                    size: fsize,
                    score: score,
                    reasons: reasons,
                    windowsPath: winPath,
                    windowsWorkdir: winWorkdir
                )
                if low.hasPrefix("setup") {
                    setupFallback.append(entry)
                } else {
                    nonSetup.append(entry)
                }
            }

            for (sub, subRel) in subdirs {
                walk(dir: sub, relPrefix: subRel, depth: depth + 1)
            }
        }

        walk(dir: lexFolder, relPrefix: "", depth: 0)

        var candidates = nonSetup.isEmpty ? setupFallback : nonSetup
        candidates.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.relativePath.lowercased() < rhs.relativePath.lowercased()
        }

        let autoSelect: Bool
        if candidates.count == 1 {
            autoSelect = true
        } else if candidates.count > 1 && (candidates[0].score - candidates[1].score) >= 25 {
            autoSelect = true
        } else {
            autoSelect = false
        }

        return NativeScanExeResult(
            ok: true,
            folder: lexFolder.path,
            candidates: candidates,
            recommended: candidates.first,
            autoSelect: autoSelect
        )
    }

    // MARK: - MS-SHLLINK (.lnk) Binary Parser & Scanner

    public static func parseLnkFile(lnkURL: URL, driveC: URL? = nil) throws -> NativeDiscoveredShortcut {
        let data = try Data(contentsOf: lnkURL)
        guard data.count >= 76 else {
            throw WindowsDiscoveryError.invalidLnkFile("file too short for MS-SHLLINK")
        }
        let hdrSize = readUInt32LE(data, at: 0)
        guard hdrSize == 0x4C else {
            throw WindowsDiscoveryError.invalidLnkFile("unexpected ShellLinkHeader size \(hdrSize)")
        }

        let linkFlags = readUInt32LE(data, at: 20)
        let isUnicode = (linkFlags & 0x80) != 0
        var pos = 76

        // HasLinkTargetIDList
        if (linkFlags & 0x01) != 0 {
            guard pos + 2 <= data.count else {
                throw WindowsDiscoveryError.invalidLnkFile("truncated IDList")
            }
            let idSize = Int(readUInt16LE(data, at: pos))
            pos += 2 + idSize
            guard pos <= data.count else {
                throw WindowsDiscoveryError.invalidLnkFile("IDList extends past EOF")
            }
        }

        // HasLinkInfo
        var localBase = ""
        var commonSuffix = ""
        if (linkFlags & 0x02) != 0 {
            guard pos + 28 <= data.count else {
                throw WindowsDiscoveryError.invalidLnkFile("truncated LinkInfo")
            }
            let liSize = Int(readUInt32LE(data, at: pos))
            let liHdrSize = Int(readUInt32LE(data, at: pos + 4))
            let liFlags = readUInt32LE(data, at: pos + 8)
            let lbOff = Int(readUInt32LE(data, at: pos + 16))
            let suffixOff = Int(readUInt32LE(data, at: pos + 24))
            let liEnd = min(data.count, pos + liSize)

            if (liFlags & 0x01) != 0 {
                if liHdrSize >= 0x24 && pos + 36 <= liEnd {
                    let lbU = Int(readUInt32LE(data, at: pos + 28))
                    let sufU = Int(readUInt32LE(data, at: pos + 32))
                    localBase = lbU != 0
                        ? readCStringUTF16LE(data, start: pos + lbU, end: liEnd)
                        : (lbOff != 0 ? readCStringANSI(data, start: pos + lbOff, end: liEnd) : "")
                    commonSuffix = sufU != 0
                        ? readCStringUTF16LE(data, start: pos + sufU, end: liEnd)
                        : (suffixOff != 0 ? readCStringANSI(data, start: pos + suffixOff, end: liEnd) : "")
                } else {
                    localBase = lbOff != 0 ? readCStringANSI(data, start: pos + lbOff, end: liEnd) : ""
                    commonSuffix = suffixOff != 0 ? readCStringANSI(data, start: pos + suffixOff, end: liEnd) : ""
                }
            }
            pos += liSize
        }

        // StringData
        var nameStr = ""
        var relPath = ""
        var workDir = ""
        var arguments = ""
        var iconLoc = ""

        if (linkFlags & 0x04) != 0 {
            (nameStr, pos) = readCountedLnkString(data, offset: pos, isUnicode: isUnicode)
        }
        if (linkFlags & 0x08) != 0 {
            (relPath, pos) = readCountedLnkString(data, offset: pos, isUnicode: isUnicode)
        }
        if (linkFlags & 0x10) != 0 {
            (workDir, pos) = readCountedLnkString(data, offset: pos, isUnicode: isUnicode)
        }
        if (linkFlags & 0x20) != 0 {
            (arguments, pos) = readCountedLnkString(data, offset: pos, isUnicode: isUnicode)
        }
        if (linkFlags & 0x40) != 0 {
            (iconLoc, pos) = readCountedLnkString(data, offset: pos, isUnicode: isUnicode)
        }

        var targetWin = ""
        if !localBase.isEmpty && !commonSuffix.isEmpty {
            targetWin = trimTrailingBackslashes(localBase) + "\\" + trimLeadingBackslashes(commonSuffix)
        } else if !localBase.isEmpty {
            targetWin = localBase
        } else if !relPath.isEmpty && !workDir.isEmpty {
            targetWin = trimTrailingBackslashes(workDir) + "\\" + trimLeadingBackslashes(relPath)
        } else if !relPath.isEmpty {
            targetWin = relPath
        }

        targetWin = targetWin.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        workDir = workDir.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        arguments = arguments.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        iconLoc = iconLoc.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        nameStr = nameStr.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)

        var targetHost: String? = nil
        if let driveC, !targetWin.isEmpty,
           let hp = windowsToHostPath(targetWin, driveC: driveC) {
            let fm = FileManager.default
            if fm.fileExists(atPath: hp.path) || (try? fm.destinationOfSymbolicLink(atPath: hp.path)) != nil {
                targetHost = hp.path
                if let normWin = hostToWindowsPath(hp, driveC: driveC) {
                    targetWin = normWin
                }
            }
        }

        let title = lnkURL.deletingPathExtension().lastPathComponent
        return NativeDiscoveredShortcut(
            lnkPath: lnkURL.path,
            title: title,
            name: nameStr.isEmpty ? title : nameStr,
            targetWinPath: targetWin,
            targetHostPath: targetHost,
            workingDir: workDir,
            arguments: arguments,
            iconLocation: iconLoc
        )
    }

    public static func findLnkFiles(driveC: URL) -> [URL] {
        let fm = FileManager.default
        var roots: [URL] = [
            driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu/Programs", isDirectory: true),
            driveC.appendingPathComponent("users/Public/Desktop", isDirectory: true),
        ]
        let usersDir = driveC.appendingPathComponent("users", isDirectory: true)
        if let userDirs = try? fm.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
            for u in userDirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else { continue }
                roots.append(contentsOf: [
                    u.appendingPathComponent("AppData/Roaming/Microsoft/Windows/Start Menu/Programs", isDirectory: true),
                    u.appendingPathComponent("Start Menu/Programs", isDirectory: true),
                    u.appendingPathComponent("Desktop", isDirectory: true),
                ])
            }
        }

        var out: [URL] = []
        var seen = Set<String>()
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            var localLnks: [URL] = []
            for case let file as URL in en where file.pathExtension.lowercased() == "lnk" {
                localLnks.append(file)
            }
            for lp in localLnks.sorted(by: { $0.path < $1.path }) {
                if seen.insert(lp.path).inserted {
                    out.append(lp)
                }
            }
        }
        return out
    }

    public static func scanShortcuts(prefixPath: String, lnkURLs: [URL]? = nil) -> [NativeDiscoveredShortcut] {
        let driveC = URL(fileURLWithPath: prefixPath, isDirectory: true)
            .standardizedFileURL
            .appendingPathComponent("drive_c", isDirectory: true)
        let files = lnkURLs ?? findLnkFiles(driveC: driveC)
        var discovered: [NativeDiscoveredShortcut] = []
        var seenTargets = Set<String>()

        for lp in files {
            guard let info = try? parseLnkFile(lnkURL: lp, driveC: driveC) else { continue }
            let titleLow = info.title.lowercased()
            let targetLow = info.targetWinPath.lowercased()
            if skipShortcutTitleKeywords.contains(where: { titleLow.contains($0) }) {
                continue
            }
            guard targetLow.hasSuffix(".exe") else { continue }
            let exeName = URL(fileURLWithPath: info.targetWinPath.replacingOccurrences(of: "\\", with: "/")).lastPathComponent.lowercased()
            if noiseExePrefixes.contains(where: { exeName.hasPrefix($0) }) {
                continue
            }
            let dedupKey = "\(targetLow)|\(info.arguments)"
            guard seenTargets.insert(dedupKey).inserted else { continue }
            discovered.append(info)
        }
        return discovered
    }

    // MARK: - Installer Snapshot & Diff Discovery

    public static func snapshotProgramFilesDirs(prefixPath: String) -> Set<String> {
        let fm = FileManager.default
        let driveC = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL.appendingPathComponent("drive_c", isDirectory: true)
        var result = Set<String>()
        for rel in ["Program Files", "Program Files (x86)"] {
            let pfd = driveC.appendingPathComponent(rel, isDirectory: true)
            if let children = try? fm.contentsOfDirectory(at: pfd, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
                for child in children {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue {
                        result.insert(child.path)
                    }
                }
            }
        }
        return result
    }

    public static func discoverInstallApps(
        prefixPath: String,
        beforeLnkPaths: Set<String>,
        beforeProgramFilesDirs: Set<String>,
        startedAt: Date? = nil,
        fallbackAll: Bool = false
    ) -> NativeInstallDiscoveryResult {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true).standardizedFileURL
        let driveC = root.appendingPathComponent("drive_c", isDirectory: true)
        let afterLnks = findLnkFiles(driveC: driveC)
        let allShortcuts = afterLnks.isEmpty ? [] : scanShortcuts(prefixPath: root.path, lnkURLs: afterLnks)

        var matchedShortcuts: [NativeDiscoveredShortcut] = []
        for sc in allShortcuts {
            let isNew = !sc.lnkPath.isEmpty && !beforeLnkPaths.contains(sc.lnkPath)
            var isUpdated = false
            if let startedAt {
                if !sc.lnkPath.isEmpty,
                   let mtime = (try? fm.attributesOfItem(atPath: sc.lnkPath)[.modificationDate]) as? Date,
                   mtime >= startedAt {
                    isUpdated = true
                }
                if !isUpdated, let hostExe = sc.targetHostPath, !hostExe.isEmpty,
                   let mtime = (try? fm.attributesOfItem(atPath: hostExe)[.modificationDate]) as? Date,
                   mtime >= startedAt {
                    isUpdated = true
                }
            }
            if isNew || isUpdated {
                matchedShortcuts.append(sc)
            }
        }
        if !matchedShortcuts.isEmpty {
            return NativeInstallDiscoveryResult(
                discoveredApps: matchedShortcuts,
                newLnkCount: matchedShortcuts.count,
                isFallback: false
            )
        }

        let pfDirs = [
            driveC.appendingPathComponent("Program Files", isDirectory: true),
            driveC.appendingPathComponent("Program Files (x86)", isDirectory: true),
        ]
        var discovered: [NativeDiscoveredShortcut] = []
        var seenTargets = Set<String>()

        for pfd in pfDirs {
            guard let children = try? fm.contentsOfDirectory(at: pfd, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
                continue
            }
            for c in children.sorted(by: { $0.path < $1.path }) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: c.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let isNewDir = !beforeProgramFilesDirs.contains(c.path)
                guard let scan = try? scanFolderExecutables(folderURL: c, prefixPath: root.path, maxDepth: 4) else { continue }
                var chosen: NativeScannedExecutable? = nil
                if isNewDir {
                    chosen = scan.recommended
                } else if let startedAt {
                    chosen = scan.candidates.first { cand in
                        guard let mtime = (try? fm.attributesOfItem(atPath: cand.path)[.modificationDate]) as? Date else {
                            return false
                        }
                        return mtime >= startedAt
                    }
                }
                if let chosen {
                    let targetKey = chosen.windowsPath ?? chosen.path
                    if seenTargets.insert(targetKey).inserted {
                        discovered.append(shortcutFromCandidate(folderName: c.lastPathComponent, cand: chosen))
                    }
                }
            }
        }

        if !discovered.isEmpty {
            return NativeInstallDiscoveryResult(discoveredApps: discovered, newLnkCount: 0, isFallback: false)
        }

        if fallbackAll {
            if !allShortcuts.isEmpty {
                return NativeInstallDiscoveryResult(discoveredApps: allShortcuts, newLnkCount: 0, isFallback: true)
            }
            var fallbackApps: [NativeDiscoveredShortcut] = []
            for parentDir in pfDirs + [
                driveC.appendingPathComponent("VulmetApps", isDirectory: true),
                // Legacy compatibility: continue discovering portable apps linked under `Port86Apps` in older prefixes.
                driveC.appendingPathComponent("Port86Apps", isDirectory: true),
            ] {
                guard let children = try? fm.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
                    continue
                }
                for c in children.sorted(by: { $0.path < $1.path }) {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: c.path, isDirectory: &isDir), isDir.boolValue else { continue }
                    guard let scan = try? scanFolderExecutables(folderURL: c, prefixPath: root.path, maxDepth: 4),
                          let rec = scan.recommended else { continue }
                    let targetKey = rec.windowsPath ?? rec.path
                    if seenTargets.insert(targetKey).inserted {
                        fallbackApps.append(shortcutFromCandidate(folderName: c.lastPathComponent, cand: rec))
                    }
                }
            }
            if !fallbackApps.isEmpty {
                return NativeInstallDiscoveryResult(discoveredApps: fallbackApps, newLnkCount: 0, isFallback: true)
            }
        }

        return NativeInstallDiscoveryResult(discoveredApps: [], newLnkCount: 0, isFallback: false)
    }

    private static func shortcutFromCandidate(folderName: String, cand: NativeScannedExecutable) -> NativeDiscoveredShortcut {
        NativeDiscoveredShortcut(
            lnkPath: "",
            title: folderName,
            name: folderName,
            targetWinPath: cand.windowsPath ?? cand.path,
            targetHostPath: cand.path,
            workingDir: cand.windowsWorkdir ?? "",
            arguments: "",
            iconLocation: ""
        )
    }

    // MARK: - Binary Helpers

    private struct InodeKey: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    private static func alphanumericLower(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func trimLeadingBackslashes(_ s: String) -> String {
        var out = s
        while out.hasPrefix("\\") { out.removeFirst() }
        return out
    }

    private static func trimTrailingBackslashes(_ s: String) -> String {
        var out = s
        while out.hasSuffix("\\") { out.removeLast() }
        return out
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readCountedLnkString(_ data: Data, offset: Int, isUnicode: Bool) -> (String, Int) {
        guard offset + 2 <= data.count else { return ("", offset) }
        let cch = Int(readUInt16LE(data, at: offset))
        let start = offset + 2
        let byteLen = cch * (isUnicode ? 2 : 1)
        let end = min(data.count, start + byteLen)
        let slice = data[start..<end]
        let decoded: String
        if isUnicode {
            decoded = String(data: slice, encoding: .utf16LittleEndian) ?? ""
        } else {
            decoded = String(data: slice, encoding: .windowsCP1252)
                ?? String(data: slice, encoding: .isoLatin1)
                ?? ""
        }
        return (decoded.replacingOccurrences(of: "\0", with: ""), end)
    }

    private static func readCStringANSI(_ data: Data, start: Int, end: Int) -> String {
        guard start >= 0, start < end, start < data.count else { return "" }
        let limit = min(end, data.count)
        var idx = start
        while idx < limit && data[idx] != 0 {
            idx += 1
        }
        let slice = data[start..<idx]
        return String(data: slice, encoding: .windowsCP1252)
            ?? String(data: slice, encoding: .isoLatin1)
            ?? ""
    }

    private static func readCStringUTF16LE(_ data: Data, start: Int, end: Int) -> String {
        guard start >= 0, start + 1 < end, start + 1 < data.count else { return "" }
        let limit = min(end, data.count)
        var idx = start
        while idx + 1 < limit {
            if data[idx] == 0 && data[idx + 1] == 0 {
                break
            }
            idx += 2
        }
        return String(data: data[start..<idx], encoding: .utf16LittleEndian) ?? ""
    }
}
