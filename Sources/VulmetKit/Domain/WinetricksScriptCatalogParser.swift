import Foundation

public enum WinetricksScriptCategory: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case all
    case dlls
    case fonts
    case settings
    case apps
    case benchmarks

    public var id: String { rawValue }

    public var zhTitle: String {
        switch self {
        case .all: return "全部"
        case .dlls: return "DLL 组件"
        case .fonts: return "字体"
        case .settings: return "系统调优"
        case .apps: return "工具应用"
        case .benchmarks: return "基准测试"
        }
    }

    public var enTitle: String {
        switch self {
        case .all: return "All"
        case .dlls: return "DLLs"
        case .fonts: return "Fonts"
        case .settings: return "Settings"
        case .apps: return "Apps"
        case .benchmarks: return "Benchmarks"
        }
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .dlls: return "shippingbox"
        case .fonts: return "textformat"
        case .settings: return "slider.horizontal.3"
        case .apps: return "app.badge"
        case .benchmarks: return "gauge.with.dots.needle.67percent"
        }
    }

    public static func fromScriptToken(_ token: String) -> WinetricksScriptCategory? {
        switch token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "dlls": return .dlls
        case "fonts": return .fonts
        case "settings": return .settings
        case "apps": return .apps
        case "benchmarks": return .benchmarks
        default: return nil
        }
    }
}

public struct WinetricksScriptEntry: Identifiable, Hashable, Codable, Sendable {
    public let verb: String
    public let category: WinetricksScriptCategory
    public let title: String
    public let zhTitle: String?
    public let publisher: String?
    public let year: String?
    public let conflicts: [String]

    public var id: String { verb }

    public init(
        verb: String,
        category: WinetricksScriptCategory,
        title: String,
        zhTitle: String? = nil,
        publisher: String? = nil,
        year: String? = nil,
        conflicts: [String] = []
    ) {
        self.verb = verb
        self.category = category
        self.title = title
        self.zhTitle = zhTitle
        self.publisher = publisher
        self.year = year
        self.conflicts = conflicts
    }
}

/// Offline static parser and in-memory cache for the bundled `winetricks` script's `w_metadata` catalog.
public enum WinetricksScriptCatalogParser {
    private struct CacheKey: Hashable {
        let path: String
        let size: UInt64
        let mtime: TimeInterval
    }

    private final class CacheBox: @unchecked Sendable {
        let lock = NSLock()
        var entriesByKey: [CacheKey: [WinetricksScriptEntry]] = [:]
    }

    private static let cache = CacheBox()

    /// Resolves the best local `winetricks` script path without requiring network access.
    public static func resolveLocalScriptPath(
        supportDir: URL,
        bundleResourceURL: URL? = Bundle.main.resourceURL,
        extraSearchPaths: [String] = []
    ) -> String? {
        let fm = FileManager.default
        let standard = WinetricksRunner.winetricksSearchCandidates(
            supportDir: supportDir,
            extraPaths: extraSearchPaths,
            bundleResourceURL: bundleResourceURL
        )
        if let found = standard.first(where: { fm.isReadableFile(atPath: $0) }) {
            return found
        }
        // Development fallback (swift run / swift test inside repo checkout)
        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Resources/tools/winetricks").path
        if fm.isReadableFile(atPath: cwdCandidate) {
            return cwdCandidate
        }
        return nil
    }

    /// Loads and caches all parsed `w_metadata` entries from a local `winetricks` script file.
    public static func loadCachedCatalog(from scriptPath: String) throws -> [WinetricksScriptEntry] {
        let attrs = try FileManager.default.attributesOfItem(atPath: scriptPath)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = CacheKey(path: scriptPath, size: size, mtime: mtime)

        cache.lock.lock()
        if let cached = cache.entriesByKey[key] {
            cache.lock.unlock()
            return cached
        }
        cache.lock.unlock()

        let data = try Data(contentsOf: URL(fileURLWithPath: scriptPath))
        let text = String(decoding: data, as: UTF8.self)
        let parsed = parse(scriptText: text)

        cache.lock.lock()
        cache.entriesByKey[key] = parsed
        cache.lock.unlock()
        return parsed
    }

    /// Parses all `w_metadata <verb> <category>` declarations from a `winetricks` shell script offline.
    public static func parse(scriptText: String) -> [WinetricksScriptEntry] {
        let lines = scriptText.components(separatedBy: .newlines)
        var entries: [WinetricksScriptEntry] = []
        var seen = Set<String>()

        var index = 0
        while index < lines.count {
            let rawLine = lines[index]
            guard rawLine.hasPrefix("w_metadata ") || rawLine.hasPrefix("w_metadata\t") else {
                index += 1
                continue
            }

            // Assemble backslash-continued w_metadata block
            var blockParts: [String] = []
            var cursor = index
            while cursor < lines.count {
                let line = lines[cursor]
                let trimmedRight = line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                if trimmedRight.hasSuffix("\\") {
                    blockParts.append(String(trimmedRight.dropLast()))
                    cursor += 1
                } else {
                    blockParts.append(trimmedRight)
                    cursor += 1
                    break
                }
            }
            index = cursor

            let block = blockParts.joined(separator: " ")
            let headerTokens = block.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard headerTokens.count >= 3 else { continue }
            let verb = String(headerTokens[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let catToken = String(headerTokens[2]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !verb.isEmpty,
                  !verb.contains("$"),
                  let category = WinetricksScriptCategory.fromScriptToken(catToken) else {
                continue
            }
            let dedupKey = verb.lowercased()
            guard seen.insert(dedupKey).inserted else { continue }

            let fields = extractQuotedKeyValues(from: block)
            let title = (fields["title"]?.isEmpty == false ? fields["title"]! : verb)
            let zhTitle = fields["title_zh_CN"].flatMap { $0.isEmpty ? nil : $0 }
            let publisher = fields["publisher"].flatMap { $0.isEmpty ? nil : $0 }
            let year = fields["year"].flatMap { $0.isEmpty ? nil : $0 }
            let conflicts: [String]
            if let rawConflicts = fields["conflicts"], !rawConflicts.isEmpty {
                conflicts = rawConflicts
                    .split(whereSeparator: { $0.isWhitespace || $0 == "," })
                    .map(String.init)
                    .filter { !$0.isEmpty }
            } else {
                conflicts = []
            }

            entries.append(WinetricksScriptEntry(
                verb: verb,
                category: category,
                title: title,
                zhTitle: zhTitle,
                publisher: publisher,
                year: year,
                conflicts: conflicts
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.category != rhs.category {
                return categorySortOrder(lhs.category) < categorySortOrder(rhs.category)
            }
            return lhs.verb.localizedCaseInsensitiveCompare(rhs.verb) == .orderedAscending
        }
    }

    /// Filters entries by category and real-time search query across verb, English/Chinese title, and publisher.
    public static func filter(
        entries: [WinetricksScriptEntry],
        category: WinetricksScriptCategory,
        query: String
    ) -> [WinetricksScriptEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { entry in
            if category != .all && entry.category != category {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            if entry.verb.lowercased().contains(trimmed) { return true }
            if entry.title.lowercased().contains(trimmed) { return true }
            if let zh = entry.zhTitle, zh.lowercased().contains(trimmed) { return true }
            if let pub = entry.publisher, pub.lowercased().contains(trimmed) { return true }
            return false
        }
    }

    /// Returns a user-facing conflict or compatibility advisory for an entry in the browser.
    public static func conflictHint(
        for entry: WinetricksScriptEntry,
        installedVerbs: Set<String>,
        selectedVerbs: Set<String>,
        hasNativeVC2022: Bool,
        isChinese: Bool
    ) -> String? {
        let lower = entry.verb.lowercased()
        let normalizedInstalled = Set(installedVerbs.map { $0.lowercased() })
        let normalizedSelected = Set(selectedVerbs.map { $0.lowercased() })

        if NativeRuntimeInstaller.vc14LegacyAliases.contains(lower) {
            if hasNativeVC2022 || normalizedInstalled.contains("vcrun2022") || normalizedSelected.contains("vcrun2022") {
                return isChinese
                    ? "容器已有或已勾选原生 VC++ 2015–2022 (vcrun2022)，请勿重复安装 \(entry.verb) 以免冲突"
                    : "Native VC++ 2015–2022 (vcrun2022) is already installed or queued; skip \(entry.verb) to avoid conflicts"
            }
            return isChinese
                ? "安装时将自动路由至微软官方原生 VC++ 2015–2022 静默安装（零冲突）"
                : "Automatically routed to native Microsoft VC++ 2015–2022 silent installer"
        }

        if lower == "faudio" {
            return isChinese
                ? "Wine 10/11 已内置 FAudio，覆盖安装可能导致 XAudio2_9 与 32 位游戏无声"
                : "Wine 10/11 already bundles FAudio; overriding may break XAudio2_9 & 32-bit audio"
        }

        let activeSet = normalizedInstalled.union(normalizedSelected)
        let conflicting = entry.conflicts.filter { activeSet.contains($0.lowercased()) }
        if !conflicting.isEmpty {
            let list = conflicting.joined(separator: ", ")
            return isChinese
                ? "与已安装或已勾选组件存在冲突：\(list)"
                : "Conflicts with installed or queued component(s): \(list)"
        }
        return nil
    }

    private static func categorySortOrder(_ category: WinetricksScriptCategory) -> Int {
        switch category {
        case .all: return 0
        case .dlls: return 1
        case .fonts: return 2
        case .settings: return 3
        case .apps: return 4
        case .benchmarks: return 5
        }
    }

    /// Extracts `key="value"` pairs from a normalized `w_metadata` declaration block.
    private static func extractQuotedKeyValues(from block: String) -> [String: String] {
        var result: [String: String] = [:]
        let chars = Array(block)
        let count = chars.count
        var i = 0

        while i < count {
            while i < count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
            let keyStart = i
            while i < count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                i += 1
            }
            if i > keyStart && i + 1 < count && chars[i] == "=" && (chars[i + 1] == "\"" || chars[i + 1] == "'") {
                let key = String(chars[keyStart..<i])
                let quote = chars[i + 1]
                i += 2
                var value = ""
                while i < count {
                    let c = chars[i]
                    if c == "\\" && quote == "\"" && i + 1 < count {
                        value.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    if c == quote {
                        i += 1
                        break
                    }
                    value.append(c)
                    i += 1
                }
                result[key] = value
            } else {
                // Advance past non-matching token
                while i < count && chars[i] != " " && chars[i] != "\t" {
                    if chars[i] == "\"" || chars[i] == "'" {
                        let q = chars[i]
                        i += 1
                        while i < count && chars[i] != q {
                            if chars[i] == "\\" && q == "\"" && i + 1 < count { i += 2 } else { i += 1 }
                        }
                    }
                    i += 1
                }
            }
        }
        return result
    }
}
