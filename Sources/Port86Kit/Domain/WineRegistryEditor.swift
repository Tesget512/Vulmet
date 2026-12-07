import Foundation

public struct WinverSpec: Equatable, Sendable {
    public let id: String
    public let currentVersion: String
    public let currentBuild: String
    public let major: Int
    public let minor: Int
    public let productName: String
    public let csdVersion: String

    public init(
        id: String,
        currentVersion: String,
        currentBuild: String,
        major: Int,
        minor: Int,
        productName: String,
        csdVersion: String
    ) {
        self.id = id
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.major = major
        self.minor = minor
        self.productName = productName
        self.csdVersion = csdVersion
    }
}

public enum WineRegistryError: LocalizedError, Equatable {
    case invalidPrefixPath(String)
    case unsupportedWindowsVersion(String)
    case invalidDLLOverrideSpec(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPrefixPath(let path):
            return "Invalid or protected Wine prefix path: \(path)"
        case .unsupportedWindowsVersion(let version):
            return "Unsupported Windows version '\(version)'. Expected one of: win11, win10, win81, win7, winxp."
        case .invalidDLLOverrideSpec(let raw):
            return "Invalid DLL override specification: '\(raw)' (expected NAME=MODE)."
        }
    }
}

/// Pure-Swift Wine registry (`user.reg` / `system.reg`) reader & atomic editor.
public enum WineRegistryEditor {
    public static let winverSpecs: [String: WinverSpec] = [
        "win11": WinverSpec(
            id: "win11",
            currentVersion: "6.3",
            currentBuild: "22000",
            major: 10,
            minor: 0,
            productName: "Microsoft Windows 11",
            csdVersion: ""
        ),
        "win10": WinverSpec(
            id: "win10",
            currentVersion: "6.3",
            currentBuild: "19045",
            major: 10,
            minor: 0,
            productName: "Microsoft Windows 10",
            csdVersion: ""
        ),
        "win81": WinverSpec(
            id: "win81",
            currentVersion: "6.3",
            currentBuild: "9600",
            major: 6,
            minor: 3,
            productName: "Microsoft Windows 8.1",
            csdVersion: ""
        ),
        "win7": WinverSpec(
            id: "win7",
            currentVersion: "6.1",
            currentBuild: "7601",
            major: 6,
            minor: 1,
            productName: "Microsoft Windows 7",
            csdVersion: "Service Pack 1"
        ),
        "winxp": WinverSpec(
            id: "winxp",
            currentVersion: "5.1",
            currentBuild: "2600",
            major: 5,
            minor: 1,
            productName: "Microsoft Windows XP",
            csdVersion: "Service Pack 3"
        ),
    ]

    private static let validDLLOverrideModes: Set<String> = [
        "", "n", "b", "n,b", "b,n", "native", "builtin", "native,builtin", "builtin,native",
    ]

    public static func validatePrefixRoot(_ prefixPath: String) throws -> URL {
        let trimmed = prefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WineRegistryError.invalidPrefixPath(prefixPath)
        }
        let url = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
        guard !url.path.contains("/Applications/CrossOver.app") else {
            throw WineRegistryError.invalidPrefixPath(url.path)
        }
        return url
    }

    /// Exact section-aware upsert into Wine registry text (`user.reg` or `system.reg`).
    /// `section` must include brackets, e.g. `"[Software\\\\Wine]"`.
    public static func upsertRegValue(in text: String, section: String, key: String, value: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let targetLower = section.lowercased()
        let keyPrefixLower = key.lowercased() + "="
        var sectionIdx: Int? = nil
        var nextSectionIdx = lines.count

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                if sectionIdx != nil {
                    nextSectionIdx = idx
                    break
                }
                let low = trimmed.lowercased()
                if low == targetLower || low.hasPrefix(targetLower + " ") {
                    sectionIdx = idx
                }
            }
        }

        let entry = "\(key)=\(value)"
        if let sIdx = sectionIdx {
            var insertIdx = sIdx + 1
            if insertIdx < nextSectionIdx && lines[insertIdx].trimmingCharacters(in: .whitespaces).hasPrefix("#time=") {
                insertIdx += 1
            }
            for i in (sIdx + 1)..<nextSectionIdx {
                if lines[i].trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(keyPrefixLower) {
                    lines[i] = entry
                    return lines.joined(separator: "\n")
                }
            }
            lines.insert(entry, at: insertIdx)
            return lines.joined(separator: "\n")
        }

        if let last = lines.last, !last.isEmpty {
            lines.append("")
        }
        lines.append("\(section) \(Int(Date().timeIntervalSince1970))")
        lines.append(entry)
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func escapeRegString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Batch-applies key updates and removals inside a single Wine registry section in one pass.
    /// Keys in `updates` and `removals` must include surrounding quotes (e.g. `"\"Tahoma\""`).
    public static func applySectionMutations(
        in text: String,
        section: String,
        updates: [(key: String, value: String)],
        removals: Set<String> = []
    ) -> String {
        var lines = text.components(separatedBy: "\n")
        let targetLower = section.lowercased()
        var sectionIdx: Int? = nil
        var nextSectionIdx = lines.count

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                if sectionIdx != nil {
                    nextSectionIdx = idx
                    break
                }
                let low = trimmed.lowercased()
                if low == targetLower || low.hasPrefix(targetLower + " ") {
                    sectionIdx = idx
                }
            }
        }

        let removalLowers = Set(removals.map { $0.lowercased() + "=" })
        var updateMap: [String: (key: String, value: String)] = [:]
        var updateOrder: [String] = []
        for item in updates {
            let lower = item.key.lowercased() + "="
            if updateMap[lower] == nil {
                updateOrder.append(lower)
            }
            updateMap[lower] = item
        }

        if let sIdx = sectionIdx {
            var updatedKeys = Set<String>()
            var newBody: [String] = []
            for i in (sIdx + 1)..<nextSectionIdx {
                let line = lines[i]
                let trimmedLower = line.trimmingCharacters(in: .whitespaces).lowercased()
                if let eqRange = trimmedLower.firstIndex(of: "=") {
                    let prefix = String(trimmedLower[...eqRange])
                    if let replacement = updateMap[prefix] {
                        newBody.append("\(replacement.key)=\(replacement.value)")
                        updatedKeys.insert(prefix)
                        continue
                    }
                    if removalLowers.contains(prefix) {
                        continue
                    }
                }
                newBody.append(line)
            }

            var insertIdx = 0
            if !newBody.isEmpty && newBody[0].trimmingCharacters(in: .whitespaces).hasPrefix("#time=") {
                insertIdx = 1
            }
            var toInsert: [String] = []
            for keyPrefix in updateOrder where !updatedKeys.contains(keyPrefix) {
                if let item = updateMap[keyPrefix] {
                    toInsert.append("\(item.key)=\(item.value)")
                }
            }
            if !toInsert.isEmpty {
                newBody.insert(contentsOf: toInsert, at: insertIdx)
            }
            lines.replaceSubrange((sIdx + 1)..<nextSectionIdx, with: newBody)
            return lines.joined(separator: "\n")
        }

        guard !updates.isEmpty else { return text }
        if let last = lines.last, !last.isEmpty {
            lines.append("")
        }
        lines.append("\(section) \(Int(Date().timeIntervalSince1970))")
        for keyPrefix in updateOrder {
            if let item = updateMap[keyPrefix] {
                lines.append("\(item.key)=\(item.value)")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// Removes an entire section (header and all lines up to the next section) if present.
    public static func removeSection(in text: String, section: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let targetLower = section.lowercased()
        var sectionIdx: Int? = nil
        var nextSectionIdx = lines.count

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                if sectionIdx != nil {
                    nextSectionIdx = idx
                    break
                }
                let low = trimmed.lowercased()
                if low == targetLower || low.hasPrefix(targetLower + " ") {
                    sectionIdx = idx
                }
            }
        }
        guard let sIdx = sectionIdx else { return text }
        lines.removeSubrange(sIdx..<nextSectionIdx)
        return lines.joined(separator: "\n")
    }

    public static func readRegValue(in text: String, section: String, key: String) -> String? {
        let targetLower = section.lowercased()
        let keyPrefixLower = key.lowercased() + "="
        var inSection = false
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                let low = trimmed.lowercased()
                inSection = (low == targetLower || low.hasPrefix(targetLower + " "))
                continue
            }
            if inSection && trimmed.lowercased().hasPrefix(keyPrefixLower) {
                return String(trimmed.dropFirst(key.count + 1))
            }
        }
        return nil
    }

    public static func readSectionValues(in text: String, section: String) -> [String: String] {
        let targetLower = section.lowercased()
        var inSection = false
        var values: [String: String] = [:]
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                let low = trimmed.lowercased()
                inSection = (low == targetLower || low.hasPrefix(targetLower + " "))
                continue
            }
            guard inSection, trimmed.hasPrefix("\""), let eq = trimmed.firstIndex(of: "=") else { continue }
            let rawKey = String(trimmed[..<eq]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let rawVal = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !rawKey.isEmpty {
                values[rawKey] = rawVal
            }
        }
        return values
    }

    public static func parseDLLOverrideSpecs(_ specifications: String) throws -> [(name: String, mode: String)] {
        let parts = specifications
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var parsed: [(name: String, mode: String)] = []
        for raw in parts {
            guard let eqIdx = raw.firstIndex(of: "=") else {
                throw WineRegistryError.invalidDLLOverrideSpec(raw)
            }
            let rawNames = String(raw[..<eqIdx])
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let mode = String(raw[raw.index(after: eqIdx)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
            guard !rawNames.isEmpty, validDLLOverrideModes.contains(mode) else {
                throw WineRegistryError.invalidDLLOverrideSpec(raw)
            }
            for rawName in rawNames {
                let normalized = rawName.lowercased().hasSuffix(".dll")
                    ? String(rawName.dropLast(4))
                    : rawName
                guard !normalized.isEmpty else {
                    throw WineRegistryError.invalidDLLOverrideSpec(raw)
                }
                parsed.append((name: normalized, mode: mode))
            }
        }
        return parsed
    }

    public static func applyDPI(prefixPath: String, dpi: Int) throws {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let clampedDPI = max(72, min(384, dpi))
        let hexDPI = String(format: "%08x", clampedDPI)

        let userRegURL = root.appendingPathComponent("user.reg")
        var userText = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
        userText = upsertRegValue(
            in: userText,
            section: "[Control Panel\\\\Desktop]",
            key: "\"LogPixels\"",
            value: "dword:\(hexDPI)"
        )
        try userText.write(to: userRegURL, atomically: true, encoding: .utf8)

        let sysRegURL = root.appendingPathComponent("system.reg")
        if FileManager.default.fileExists(atPath: sysRegURL.path) {
            var sysText = (try? String(contentsOf: sysRegURL, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
            sysText = upsertRegValue(
                in: sysText,
                section: "[System\\\\CurrentControlSet\\\\Hardware Profiles\\\\Current\\\\Software\\\\Fonts]",
                key: "\"LogPixels\"",
                value: "dword:\(hexDPI)"
            )
            try sysText.write(to: sysRegURL, atomically: true, encoding: .utf8)
        }
    }

    public static func applyRetinaMode(prefixPath: String, enabled: Bool, dpi: Int) throws {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let retinaVal = enabled ? "Y" : "N"

        let userRegURL = root.appendingPathComponent("user.reg")
        var userText = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
        userText = upsertRegValue(
            in: userText,
            section: "[Software\\\\Wine\\\\Mac Driver]",
            key: "\"RetinaMode\"",
            value: "\"\(retinaVal)\""
        )
        try userText.write(to: userRegURL, atomically: true, encoding: .utf8)
        try applyDPI(prefixPath: root.path, dpi: dpi)
    }

    @discardableResult
    public static func applyWinver(prefixPath: String, version: String) throws -> WinverSpec {
        let root = try validatePrefixRoot(prefixPath)
        let ver = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let spec = winverSpecs[ver] else {
            throw WineRegistryError.unsupportedWindowsVersion(version)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let userRegURL = root.appendingPathComponent("user.reg")
        var userText = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
        userText = upsertRegValue(
            in: userText,
            section: "[Software\\\\Wine]",
            key: "\"Version\"",
            value: "\"\(spec.id)\""
        )
        try userText.write(to: userRegURL, atomically: true, encoding: .utf8)

        let sysRegURL = root.appendingPathComponent("system.reg")
        var sysText = (try? String(contentsOf: sysRegURL, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
        let majorHex = String(format: "%08x", spec.major)
        let minorHex = String(format: "%08x", spec.minor)
        for section in [
            "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion]",
            "[Software\\\\Wow6432Node\\\\Microsoft\\\\Windows NT\\\\CurrentVersion]",
        ] {
            sysText = upsertRegValue(in: sysText, section: section, key: "\"CurrentVersion\"", value: "\"\(spec.currentVersion)\"")
            sysText = upsertRegValue(in: sysText, section: section, key: "\"CurrentBuild\"", value: "\"\(spec.currentBuild)\"")
            sysText = upsertRegValue(in: sysText, section: section, key: "\"CurrentBuildNumber\"", value: "\"\(spec.currentBuild)\"")
            sysText = upsertRegValue(in: sysText, section: section, key: "\"CurrentMajorVersionNumber\"", value: "dword:\(majorHex)")
            sysText = upsertRegValue(in: sysText, section: section, key: "\"CurrentMinorVersionNumber\"", value: "dword:\(minorHex)")
            sysText = upsertRegValue(in: sysText, section: section, key: "\"ProductName\"", value: "\"\(spec.productName)\"")
            sysText = upsertRegValue(in: sysText, section: section, key: "\"CSDVersion\"", value: "\"\(spec.csdVersion)\"")
        }
        try sysText.write(to: sysRegURL, atomically: true, encoding: .utf8)

        // Keep .port86-prefix.json metadata in sync if present.
        let metaURL = root.appendingPathComponent(".port86-prefix.json")
        if let data = try? Data(contentsOf: metaURL),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj["winver"] = spec.id
            if let encoded = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                try? encoded.write(to: metaURL, options: .atomic)
            }
        }

        return spec
    }

    @discardableResult
    public static func applyDLLOverrides(prefixPath: String, specifications: String) throws -> [String: String] {
        let root = try validatePrefixRoot(prefixPath)
        let specs = try parseDLLOverrideSpecs(specifications)
        guard !specs.isEmpty else { return [:] }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let userRegURL = root.appendingPathComponent("user.reg")
        var userText = (try? String(contentsOf: userRegURL, encoding: .utf8)) ?? "WINE REGISTRY Version 2\n"
        var applied: [String: String] = [:]
        for item in specs {
            userText = upsertRegValue(
                in: userText,
                section: "[Software\\\\Wine\\\\DllOverrides]",
                key: "\"\(item.name)\"",
                value: "\"\(item.mode)\""
            )
            applied[item.name] = item.mode
        }
        try userText.write(to: userRegURL, atomically: true, encoding: .utf8)
        return applied
    }

    public static func parseWinver(userReg: String, systemReg: String) -> String {
        if let raw = readRegValue(in: userReg, section: "[Software\\\\Wine]", key: "\"Version\"") {
            let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
            if winverSpecs[cleaned] != nil {
                return cleaned
            }
        }
        for key in ["\"CurrentBuild\"", "\"CurrentBuildNumber\""] {
            if let raw = readRegValue(
                in: systemReg,
                section: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion]",
                key: key
            ) {
                let build = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if build.hasPrefix("22") || build.hasPrefix("26") { return "win11" }
                if ["19045", "19044", "19043", "19042", "19041", "18363", "17763", "10240"].contains(build) { return "win10" }
                if ["9600", "9200"].contains(build) { return "win81" }
                if ["7601", "7600"].contains(build) { return "win7" }
                if ["2600", "3790"].contains(build) { return "winxp" }
            }
        }
        if systemReg.contains("\"CurrentBuildNumber\"=\"22000\"") || systemReg.contains("Windows 11") { return "win11" }
        if systemReg.contains("\"CurrentVersion\"=\"6.1\"") { return "win7" }
        if systemReg.contains("\"CurrentVersion\"=\"5.1\"") { return "winxp" }
        return "win10"
    }

    public static func cleanTemplates(supportDir: URL) throws -> Int {
        let fm = FileManager.default
        let templatesDir = supportDir.standardizedFileURL.appendingPathComponent("Templates", isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: templatesDir.path, isDirectory: &isDir), isDir.boolValue else {
            return 0
        }
        let entries = try fm.contentsOfDirectory(at: templatesDir, includingPropertiesForKeys: nil, options: [])
        var removed = 0
        for entry in entries {
            if entry.lastPathComponent.hasPrefix(".") {
                try? fm.removeItem(at: entry)
                continue
            }
            try fm.removeItem(at: entry)
            removed += 1
        }
        return removed
    }
}
