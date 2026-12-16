import Darwin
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
    case registryFileReadFailed(path: String, reason: String)
    case registryFileWriteFailed(path: String, reason: String)
    case registryCommandFailedWhileOnline(prefixPath: String, exitCode: Int32, stderr: String)
    case activeWineserverRequiresEngine(prefixPath: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPrefixPath(let path):
            return "Invalid or protected Wine prefix path: \(path)"
        case .unsupportedWindowsVersion(let version):
            return "Unsupported Windows version '\(version)'. Expected one of: win11, win10, win81, win7, winxp."
        case .invalidDLLOverrideSpec(let raw):
            return "Invalid DLL override specification: '\(raw)' (expected NAME=MODE)."
        case .registryFileReadFailed(let path, let reason):
            return "Failed to safely read Wine registry file '\(path)': \(reason)"
        case .registryFileWriteFailed(let path, let reason):
            return "Failed to safely write Wine registry file '\(path)': \(reason)"
        case .registryCommandFailedWhileOnline(let prefixPath, let exitCode, let stderr):
            let detail = stderr.isEmpty ? "exit code \(exitCode)" : "exit code \(exitCode): \(stderr)"
            return "Wine registry command failed while prefix '\(prefixPath)' is actively running (\(detail)); refusing to overwrite .reg files on disk."
        case .activeWineserverRequiresEngine(let prefixPath):
            return "Prefix '\(prefixPath)' has an active wineserver; a valid Wine binary is required to update the registry via wine reg add/delete."
        }
    }
}

/// Decoded Wine registry file snapshot that preserves the source encoding so non-UTF-8
/// legacy bytes (e.g. GBK / Shift-JIS / Windows-1252) round-trip 1:1 without loss.
public struct WineRegistryFileContents: Equatable, Sendable {
    public var text: String
    public let encoding: String.Encoding
    public let existedOnDisk: Bool
    public let originalByteCount: Int

    public init(
        text: String,
        encoding: String.Encoding = .utf8,
        existedOnDisk: Bool = false,
        originalByteCount: Int = 0
    ) {
        self.text = text
        self.encoding = encoding
        self.existedOnDisk = existedOnDisk
        self.originalByteCount = originalByteCount
    }
}

/// Pure-Swift Wine registry (`user.reg` / `system.reg`) reader & atomic editor.
public enum WineRegistryEditor {
    public static let defaultRegistryHeader = "WINE REGISTRY Version 2\n"
    public static let hardwareFontsSection =
        "[System\\\\ControlSet001\\\\Hardware Profiles\\\\Current\\\\Software\\\\Fonts]"
    public static let internetSettingsSection =
        "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings]"
    public static let internetSettingsConnectionsSection =
        "[Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings\\\\Connections]"
    public static let winHttpConnectionsWow64Section =
        "[Software\\\\Wow6432Node\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Internet Settings\\\\Connections]"
    public static let displayClass0000Section =
        "[System\\\\ControlSet001\\\\Control\\\\Class\\\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\\\0000]"
    public static let hardwareDeviceMapVideoSection =
        "[Hardware\\\\Devicemap\\\\Video]"
    public static let atiTechnologiesCBTSection =
        "[Software\\\\ATI Technologies\\\\CBT]"
    public static let wineDbgSection =
        "[Software\\\\Wine\\\\WineDbg]"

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

    private static func isNoSuchFileError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT) {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isNoSuchFileError(underlying)
        }
        return false
    }

    /// Safely reads a Wine `.reg` file while preserving its source encoding.
    /// - Returns `defaultRegistryHeader` ONLY when the file genuinely does not exist (`ENOENT`).
    /// - For existing files, decodes UTF-8 first and falls back to lossless `.isoLatin1` so
    ///   non-UTF-8 bytes are preserved 1:1 on write-back.
    /// - Throws `WineRegistryError.registryFileReadFailed` on I/O errors, directories, broken symlinks,
    ///   or undecodable data; NEVER silently wipes an existing file.
    public static func readRegistryFileWithEncoding(at url: URL) throws -> WineRegistryFileContents {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
        if !exists {
            if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
                throw WineRegistryError.registryFileReadFailed(
                    path: url.path,
                    reason: "Registry path is a broken symbolic link."
                )
            }
            return WineRegistryFileContents(
                text: defaultRegistryHeader,
                encoding: .utf8,
                existedOnDisk: false,
                originalByteCount: 0
            )
        }
        if isDir.boolValue {
            throw WineRegistryError.registryFileReadFailed(
                path: url.path,
                reason: "Registry path is a directory, not a regular file."
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if isNoSuchFileError(error),
               (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil {
                return WineRegistryFileContents(
                    text: defaultRegistryHeader,
                    encoding: .utf8,
                    existedOnDisk: false,
                    originalByteCount: 0
                )
            }
            throw WineRegistryError.registryFileReadFailed(
                path: url.path,
                reason: error.localizedDescription
            )
        }

        if let utf8 = String(data: data, encoding: .utf8) {
            return WineRegistryFileContents(
                text: utf8,
                encoding: .utf8,
                existedOnDisk: true,
                originalByteCount: data.count
            )
        }
        if let latin1 = String(data: data, encoding: .isoLatin1) {
            return WineRegistryFileContents(
                text: latin1,
                encoding: .isoLatin1,
                existedOnDisk: true,
                originalByteCount: data.count
            )
        }
        throw WineRegistryError.registryFileReadFailed(
            path: url.path,
            reason: "Unable to decode existing registry file as UTF-8 or ISO-Latin-1."
        )
    }

    /// Safely reads a Wine `.reg` file, returning `defaultRegistryHeader` ONLY when the file does not exist.
    public static func readRegistryFile(at url: URL) throws -> String {
        try readRegistryFileWithEncoding(at: url).text
    }

    /// Safely reads an existing `.reg` file, returning `nil` ONLY when the file genuinely does not exist.
    /// Throws if the file exists but cannot be read or decoded.
    public static func readExistingRegistryFileIfExists(at url: URL) throws -> WineRegistryFileContents? {
        let snapshot = try readRegistryFileWithEncoding(at: url)
        return snapshot.existedOnDisk ? snapshot : nil
    }

    /// Lossless read-only helper for inspection paths that should return `""` when a `.reg` file is absent.
    /// Decodes UTF-8 first and falls back to `.isoLatin1` so non-UTF-8 `.reg` files remain readable.
    public static func readRegistryFileIfExists(at url: URL) -> String {
        guard let snapshot = try? readExistingRegistryFileIfExists(at: url) else {
            return ""
        }
        return snapshot.text
    }

    /// Atomically writes a Wine `.reg` file using the preserved `encoding` (`.utf8` or `.isoLatin1`).
    /// Refuses to overwrite an existing non-empty file with empty content.
    public static func writeRegistryFile(
        _ content: String,
        to url: URL,
        encoding: String.Encoding = .utf8
    ) throws {
        if content.isEmpty,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 0 {
            throw WineRegistryError.registryFileWriteFailed(
                path: url.path,
                reason: "Refusing to overwrite non-empty registry file with empty content."
            )
        }
        guard let data = content.data(using: encoding, allowLossyConversion: false) else {
            throw WineRegistryError.registryFileWriteFailed(
                path: url.path,
                reason: "Content could not be encoded losslessly using \(encoding)."
            )
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw WineRegistryError.registryFileWriteFailed(
                path: url.path,
                reason: error.localizedDescription
            )
        }
    }

    /// Safely reads, transforms, and atomically writes a `.reg` file while preserving its source encoding.
    @discardableResult
    public static func updateRegistryFile(
        at url: URL,
        createIfMissing: Bool = true,
        transform: (String) throws -> String
    ) throws -> Bool {
        let snapshot: WineRegistryFileContents
        if createIfMissing {
            snapshot = try readRegistryFileWithEncoding(at: url)
        } else {
            guard let existing = try readExistingRegistryFileIfExists(at: url) else {
                return false
            }
            snapshot = existing
        }
        let baseText = (snapshot.existedOnDisk && snapshot.originalByteCount == 0 && snapshot.text.isEmpty)
            ? defaultRegistryHeader
            : snapshot.text
        let updated = try transform(baseText)
        if snapshot.existedOnDisk && updated == snapshot.text {
            return false
        }
        try writeRegistryFile(updated, to: url, encoding: snapshot.encoding)
        return true
    }

    private static func handleRuntimeCommandResult(
        _ result: WineRegistryCommandExecutionResult,
        prefixPath: String
    ) throws -> Bool {
        if result.succeeded {
            return true
        }
        if WineRegistryCommandRunner.isPrefixOnline(prefixPath) {
            throw WineRegistryError.registryCommandFailedWhileOnline(
                prefixPath: prefixPath,
                exitCode: result.lastExitCode,
                stderr: result.stderr
            )
        }
        return false
    }

    private static let horizontalWhitespaceAndCR = CharacterSet(charactersIn: " \t\r")

    private static func trimHorizontalAndCR(_ line: String) -> String {
        line.trimmingCharacters(in: horizontalWhitespaceAndCR)
    }

    private static func hasLineContinuation(_ line: String) -> Bool {
        trimHorizontalAndCR(line).hasSuffix("\\")
    }

    /// Exact section-aware upsert into Wine registry text (`user.reg` or `system.reg`).
    /// `section` must include brackets, e.g. `"[Software\\\\Wine]"`.
    /// Properly replaces multi-line backslash (`\`) continuation values without leaving orphaned lines.
    public static func upsertRegValue(in text: String, section: String, key: String, value: String) -> String {
        applySectionMutations(in: text, section: section, updates: [(key: key, value: value)])
    }

    /// Escapes a string for Wine's `WINE REGISTRY Version 2` format (`server/registry.c`).
    /// Non-ASCII scalars (> 0x7F) are encoded as lowercase 4-hex-digit UTF-16 code units (`\xXXXX`).
    public static func escapeRegString(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C: // '\\'
                out.append("\\\\")
            case 0x22: // '"'
                out.append("\\\"")
            case 0x0A: // '\n'
                out.append("\\n")
            case 0x0D: // '\r'
                out.append("\\r")
            case 0x09: // '\t'
                out.append("\\t")
            case 0x00...0x7F:
                out.unicodeScalars.append(scalar)
            default:
                for unit in scalar.utf16 {
                    out.append(String(format: "\\x%04x", unit))
                }
            }
        }
        return out
    }

    /// Decodes a Wine `.reg` escaped string (`\\`, `\"`, `\n`, `\r`, `\t`, `\0`, and `\xXXXX` UTF-16 hex units).
    public static func unescapeRegString(_ raw: String) -> String {
        var utf16Units: [UInt16] = []
        utf16Units.reserveCapacity(raw.utf16.count)

        let scalars = Array(raw.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar == "\\", i + 1 < scalars.count {
                let next = scalars[i + 1]
                switch next {
                case "\\":
                    utf16Units.append(0x5C)
                    i += 2
                    continue
                case "\"":
                    utf16Units.append(0x22)
                    i += 2
                    continue
                case "n":
                    utf16Units.append(0x0A)
                    i += 2
                    continue
                case "r":
                    utf16Units.append(0x0D)
                    i += 2
                    continue
                case "t":
                    utf16Units.append(0x09)
                    i += 2
                    continue
                case "0":
                    utf16Units.append(0x00)
                    i += 2
                    continue
                case "x", "X":
                    var hexValue: UInt16 = 0
                    var digits = 0
                    var j = i + 2
                    while j < scalars.count && digits < 4 {
                        if let nibble = hexDigitValue(scalars[j]) {
                            hexValue = (hexValue << 4) | nibble
                            digits += 1
                            j += 1
                        } else {
                            break
                        }
                    }
                    if digits > 0 {
                        utf16Units.append(hexValue)
                        i = j
                        continue
                    }
                default:
                    break
                }
            }
            for unit in scalar.utf16 {
                utf16Units.append(unit)
            }
            i += 1
        }
        return String(decoding: utf16Units, as: UTF16.self)
    }

    private static func hexDigitValue(_ scalar: UnicodeScalar) -> UInt16? {
        switch scalar.value {
        case 0x30...0x39: return UInt16(scalar.value - 0x30)       // '0'...'9'
        case 0x41...0x46: return UInt16(scalar.value - 0x41 + 10)  // 'A'...'F'
        case 0x61...0x66: return UInt16(scalar.value - 0x61 + 10)  // 'a'...'f'
        default: return nil
        }
    }

    private static func splitRegLine(_ rawLine: String) -> (key: String, value: String)? {
        let trimmed = trimHorizontalAndCR(rawLine)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("["), !trimmed.hasPrefix("#"), !trimmed.hasPrefix(";") else {
            return nil
        }
        if trimmed.hasPrefix("\"") {
            var idx = trimmed.index(after: trimmed.startIndex)
            var escaped = false
            while idx < trimmed.endIndex {
                let ch = trimmed[idx]
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    let afterQuote = trimmed.index(after: idx)
                    var eqIdx = afterQuote
                    while eqIdx < trimmed.endIndex && trimmed[eqIdx].isWhitespace {
                        eqIdx = trimmed.index(after: eqIdx)
                    }
                    guard eqIdx < trimmed.endIndex && trimmed[eqIdx] == "=" else {
                        return nil
                    }
                    let key = String(trimmed[...idx])
                    let value = String(trimmed[trimmed.index(after: eqIdx)...])
                    return (key, value)
                }
                idx = trimmed.index(after: idx)
            }
            return nil
        }
        guard let eqIdx = trimmed.firstIndex(of: "=") else { return nil }
        let key = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
        let value = String(trimmed[trimmed.index(after: eqIdx)...])
        return (key, value)
    }

    private static func normalizedKeyForComparison(_ rawKey: String) -> String {
        let trimmed = rawKey.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 {
            let inner = String(trimmed.dropFirst().dropLast())
            return "\"\(unescapeRegString(inner).lowercased())\""
        }
        return trimmed.lowercased()
    }

    private static func unquoteAndUnescapeRegToken(_ token: String) -> String {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 {
            let inner = String(trimmed.dropFirst().dropLast())
            return unescapeRegString(inner)
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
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
            let trimmed = trimHorizontalAndCR(rawLine)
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

        let removalNorms = Set(removals.map { normalizedKeyForComparison($0) })
        var updateMap: [String: (key: String, value: String)] = [:]
        var updateOrder: [String] = []
        for item in updates {
            let norm = normalizedKeyForComparison(item.key)
            if updateMap[norm] == nil {
                updateOrder.append(norm)
            }
            updateMap[norm] = item
        }

        if let sIdx = sectionIdx {
            var updatedKeys = Set<String>()
            var newBody: [String] = []
            var i = sIdx + 1
            while i < nextSectionIdx {
                let line = lines[i]
                if let parsed = splitRegLine(line) {
                    let norm = normalizedKeyForComparison(parsed.key)
                    if let replacement = updateMap[norm] {
                        if !updatedKeys.contains(norm) {
                            newBody.append("\(replacement.key)=\(replacement.value)")
                            updatedKeys.insert(norm)
                        }
                        var cursor = i
                        while cursor + 1 < nextSectionIdx,
                              hasLineContinuation(lines[cursor]) {
                            cursor += 1
                        }
                        i = cursor + 1
                        continue
                    }
                    if removalNorms.contains(norm) {
                        var cursor = i
                        while cursor + 1 < nextSectionIdx,
                              hasLineContinuation(lines[cursor]) {
                            cursor += 1
                        }
                        i = cursor + 1
                        continue
                    }
                    newBody.append(line)
                    var cursor = i
                    while cursor + 1 < nextSectionIdx,
                          hasLineContinuation(lines[cursor]) {
                        cursor += 1
                        newBody.append(lines[cursor])
                    }
                    i = cursor + 1
                    continue
                }
                newBody.append(line)
                i += 1
            }

            var insertIdx = 0
            if !newBody.isEmpty && trimHorizontalAndCR(newBody[0]).hasPrefix("#time=") {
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
            let trimmed = trimHorizontalAndCR(rawLine)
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
        let targetKeyNorm = normalizedKeyForComparison(key)
        var inSection = false
        let lines = text.components(separatedBy: .newlines)
        var idx = 0
        while idx < lines.count {
            let trimmed = trimHorizontalAndCR(lines[idx])
            if trimmed.hasPrefix("[") {
                let low = trimmed.lowercased()
                inSection = (low == targetLower || low.hasPrefix(targetLower + " "))
                idx += 1
                continue
            }
            if inSection,
               let parsed = splitRegLine(trimmed),
               normalizedKeyForComparison(parsed.key) == targetKeyNorm {
                var combined = parsed.value
                while combined.hasSuffix("\\"), idx + 1 < lines.count {
                    combined.removeLast()
                    idx += 1
                    combined += trimHorizontalAndCR(lines[idx])
                }
                return combined
            }
            idx += 1
        }
        return nil
    }

    /// Canonicalizes a Wine `hex:...` registry value for equality checks regardless of line wrapping or case.
    public static func normalizeHexRegValue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .replacingOccurrences(of: "\\", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
        return cleaned.isEmpty ? nil : cleaned
    }

    public static func readSectionValues(in text: String, section: String) -> [String: String] {
        let targetLower = section.lowercased()
        var inSection = false
        var values: [String: String] = [:]
        let lines = text.components(separatedBy: .newlines)
        var idx = 0
        while idx < lines.count {
            let trimmed = trimHorizontalAndCR(lines[idx])
            if trimmed.hasPrefix("[") {
                let low = trimmed.lowercased()
                inSection = (low == targetLower || low.hasPrefix(targetLower + " "))
                idx += 1
                continue
            }
            if inSection, trimmed.hasPrefix("\""), let parsed = splitRegLine(trimmed) {
                var combinedValue = parsed.value
                while combinedValue.hasSuffix("\\"), idx + 1 < lines.count {
                    combinedValue.removeLast()
                    idx += 1
                    combinedValue += trimHorizontalAndCR(lines[idx])
                }
                let rawKey = unquoteAndUnescapeRegToken(parsed.key)
                let rawVal = unquoteAndUnescapeRegToken(combinedValue)
                if !rawKey.isEmpty {
                    values[rawKey] = rawVal
                }
            }
            idx += 1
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
                guard !normalized.isEmpty, !normalized.unicodeScalars.contains("\0") else {
                    throw WineRegistryError.invalidDLLOverrideSpec(raw)
                }
                parsed.append((name: normalized, mode: mode))
            }
        }
        return parsed
    }

    public static func applyDPI(
        prefixPath: String,
        dpi: Int,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let clampedDPI = max(72, min(384, dpi))

        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.dpiPlan(dpi: clampedDPI)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    return
                }
            }

            let hexDPI = String(format: "%08x", clampedDPI)

            let userRegURL = root.appendingPathComponent("user.reg")
            try updateRegistryFile(at: userRegURL, createIfMissing: true) { userText in
                upsertRegValue(
                    in: userText,
                    section: "[Control Panel\\\\Desktop]",
                    key: "\"LogPixels\"",
                    value: "dword:\(hexDPI)"
                )
            }

            let sysRegURL = root.appendingPathComponent("system.reg")
            try updateRegistryFile(at: sysRegURL, createIfMissing: false) { sysText in
                upsertRegValue(
                    in: sysText,
                    section: hardwareFontsSection,
                    key: "\"LogPixels\"",
                    value: "dword:\(hexDPI)"
                )
            }
        }
    }

    public static func applyRetinaMode(
        prefixPath: String,
        enabled: Bool,
        dpi: Int,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.retinaModePlan(enabled: enabled, dpi: dpi)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    syncPrefixMetadataRetinaMode(prefixRoot: root, enabled: enabled)
                    return
                }
            }

            let retinaVal = enabled ? "Y" : "N"

            let userRegURL = root.appendingPathComponent("user.reg")
            try updateRegistryFile(at: userRegURL, createIfMissing: true) { userText in
                upsertRegValue(
                    in: userText,
                    section: "[Software\\\\Wine\\\\Mac Driver]",
                    key: "\"RetinaMode\"",
                    value: "\"\(retinaVal)\""
                )
            }
            try applyDPI(prefixPath: root.path, dpi: dpi)
            syncPrefixMetadataRetinaMode(prefixRoot: root, enabled: enabled)
        }
    }

    /// Synchronizes `[Software\\Wine\\Mac Driver] "RetinaMode"` (`"Y"` / `"N"`) in `user.reg`
    /// without altering `LogPixels`. Persists `retina_mode` into `.vulmet-prefix.json`.
    public static func syncRetinaModeOnly(
        prefixPath: String,
        enabled: Bool,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.retinaModeOnlyPlan(enabled: enabled)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    syncPrefixMetadataRetinaMode(prefixRoot: root, enabled: enabled)
                    return
                }
            }

            let retinaVal = enabled ? "Y" : "N"
            let userRegURL = root.appendingPathComponent("user.reg")
            try updateRegistryFile(at: userRegURL, createIfMissing: true) { userText in
                upsertRegValue(
                    in: userText,
                    section: "[Software\\\\Wine\\\\Mac Driver]",
                    key: "\"RetinaMode\"",
                    value: "\"\(retinaVal)\""
                )
            }
            syncPrefixMetadataRetinaMode(prefixRoot: root, enabled: enabled)
        }
    }

    /// Synchronizes per-executable `HKCU\Software\Wine\AppDefaults\<exe>\Mac Driver\RetinaMode`
    /// (and optional `explorer.exe` Retina coordination) in `prefixPath`.
    ///
    /// Safe while `wineserver` / Steam is actively running: uses live `wine reg add/delete` when an
    /// engine is available, and falls back to atomic `user.reg` mutation only when offline.
    @discardableResult
    public static func syncAppRetinaMode(
        prefixPath: String,
        executableNames: [String],
        mode: AppHiDPIMode,
        ensureExplorerRetina: Bool? = nil,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> [String] {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        var sanitized: [String] = []
        var seen = Set<String>()
        for raw in executableNames {
            if let exe = ContainerDisplayPolicy.sanitizeAppDefaultExecutableName(raw),
               seen.insert(exe.lowercased()).inserted {
                sanitized.append(exe)
            }
        }
        guard !sanitized.isEmpty || ensureExplorerRetina != nil else {
            return []
        }

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let online = WineRegistryCommandRunner.isPrefixOnline(root.path)
            let userRegURL = root.appendingPathComponent("user.reg")

            // Fast idempotent short-circuit when prefix is offline and `user.reg` already matches
            // the desired per-app and explorer.exe RetinaMode rules (avoids spawning cold wineserver).
            if !online {
                let existingText = readRegistryFileIfExists(at: userRegURL)
                var allMatch = true
                for exe in sanitized {
                    let currentVal = ContainerDisplayPolicy.readAppRetinaModeValue(
                        fromUserReg: existingText,
                        executableName: exe
                    )?.uppercased()
                    if currentVal != mode.registryRetinaValue {
                        allMatch = false
                        break
                    }
                }
                if allMatch, let ensureExplorerRetina {
                    let expCurrent = ContainerDisplayPolicy.readAppRetinaModeValue(
                        fromUserReg: existingText,
                        executableName: ContainerDisplayPolicy.explorerExecutableName
                    )?.uppercased()
                    let expDesired: String? = ensureExplorerRetina ? "Y" : nil
                    if expCurrent != expDesired {
                        allMatch = false
                    }
                }
                if allMatch {
                    return sanitized
                }
            }

            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.appDefaultRetinaModePlan(
                    executableNames: sanitized,
                    mode: mode,
                    ensureExplorerRetina: ensureExplorerRetina,
                    flushWithWineserver: !online
                )
                if !plan.wineInvocations.isEmpty {
                    let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                    if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                        return sanitized
                    }
                }
            }

            if online {
                throw WineRegistryError.activeWineserverRequiresEngine(prefixPath: root.path)
            }

            try updateRegistryFile(at: userRegURL, createIfMissing: mode.registryRetinaValue != nil || ensureExplorerRetina == true) { text in
                var updated = text
                for exe in sanitized {
                    let section = ContainerDisplayPolicy.appDefaultsMacDriverSection(executableName: exe)
                    if let val = mode.registryRetinaValue {
                        updated = applySectionMutations(
                            in: updated,
                            section: section,
                            updates: [("\"RetinaMode\"", "\"\(val)\"")]
                        )
                    } else if readRegValue(in: updated, section: section, key: "\"RetinaMode\"") != nil {
                        updated = applySectionMutations(
                            in: updated,
                            section: section,
                            updates: [],
                            removals: ["\"RetinaMode\""]
                        )
                    }
                }
                if let ensureExplorerRetina {
                    let expSection = ContainerDisplayPolicy.appDefaultsMacDriverSection(
                        executableName: ContainerDisplayPolicy.explorerExecutableName
                    )
                    if ensureExplorerRetina {
                        updated = applySectionMutations(
                            in: updated,
                            section: expSection,
                            updates: [("\"RetinaMode\"", "\"Y\"")]
                        )
                    } else if readRegValue(in: updated, section: expSection, key: "\"RetinaMode\"") != nil {
                        updated = applySectionMutations(
                            in: updated,
                            section: expSection,
                            updates: [],
                            removals: ["\"RetinaMode\""]
                        )
                    }
                }
                return updated
            }
            return sanitized
        }
    }

    @discardableResult
    public static func applyWinver(
        prefixPath: String,
        version: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> WinverSpec {
        let root = try validatePrefixRoot(prefixPath)
        let (spec, plan) = try WineRegistryCommandPlan.winverPlan(version: version)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    syncPrefixMetadataWinver(prefixRoot: root, version: spec.id)
                    return spec
                }
            }

            let userRegURL = root.appendingPathComponent("user.reg")
            try updateRegistryFile(at: userRegURL, createIfMissing: true) { userText in
                upsertRegValue(
                    in: userText,
                    section: "[Software\\\\Wine]",
                    key: "\"Version\"",
                    value: "\"\(spec.id)\""
                )
            }

            let sysRegURL = root.appendingPathComponent("system.reg")
            let majorHex = String(format: "%08x", spec.major)
            let minorHex = String(format: "%08x", spec.minor)
            try updateRegistryFile(at: sysRegURL, createIfMissing: true) { existingSys in
                var sysText = existingSys
                for section in [
                    "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion]",
                    "[Software\\\\Wow6432Node\\\\Microsoft\\\\Windows NT\\\\CurrentVersion]",
                ] {
                    sysText = applySectionMutations(
                        in: sysText,
                        section: section,
                        updates: [
                            ("\"CurrentVersion\"", "\"\(spec.currentVersion)\""),
                            ("\"CurrentBuild\"", "\"\(spec.currentBuild)\""),
                            ("\"CurrentBuildNumber\"", "\"\(spec.currentBuild)\""),
                            ("\"CurrentMajorVersionNumber\"", "dword:\(majorHex)"),
                            ("\"CurrentMinorVersionNumber\"", "dword:\(minorHex)"),
                            ("\"ProductName\"", "\"\(spec.productName)\""),
                            ("\"CSDVersion\"", "\"\(spec.csdVersion)\""),
                        ]
                    )
                }
                return sysText
            }

            // Keep .vulmet-prefix.json metadata in sync if present.
            syncPrefixMetadataWinver(prefixRoot: root, version: spec.id)
            return spec
        }
    }

    private static func syncPrefixMetadataWinver(prefixRoot: URL, version: String) {
        let fm = FileManager.default
        let hasMeta = fm.fileExists(atPath: prefixRoot.appendingPathComponent(WineFontManager.prefixMetadataFileName).path)
            || fm.fileExists(atPath: prefixRoot.appendingPathComponent(WineFontManager.legacyPrefixMetadataFileName).path)
        if hasMeta {
            WineFontManager.updatePrefixMetadata(root: prefixRoot, fields: ["winver": version])
        }
    }

    private static func syncPrefixMetadataRetinaMode(prefixRoot: URL, enabled: Bool) {
        WineFontManager.updatePrefixMetadata(
            root: prefixRoot,
            fields: [ContainerDisplayPolicy.metadataRetinaModeKey: enabled]
        )
    }

    @discardableResult
    public static func applyDLLOverrides(
        prefixPath: String,
        specifications: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> [String: String] {
        let root = try validatePrefixRoot(prefixPath)
        let specs = try parseDLLOverrideSpecs(specifications)
        guard !specs.isEmpty else { return [:] }
        return try applyDLLOverrides(
            prefixPath: root.path,
            overrides: specs.map { (dll: $0.name, mode: $0.mode) },
            wineBinaryPath: wineBinaryPath,
            wineserverPath: wineserverPath,
            frameworksDir: frameworksDir
        )
    }

    @discardableResult
    public static func applyDLLOverrides(
        prefixPath: String,
        overrides: [(dll: String, mode: String)],
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> [String: String] {
        let root = try validatePrefixRoot(prefixPath)
        guard !overrides.isEmpty else { return [:] }

        var normalizedOverrides: [(dll: String, mode: String)] = []
        var applied: [String: String] = [:]
        for item in overrides {
            let rawName = item.dll.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedName = rawName.lowercased().hasSuffix(".dll")
                ? String(rawName.dropLast(4))
                : rawName
            let mode = item.mode
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
            guard !normalizedName.isEmpty,
                  !normalizedName.unicodeScalars.contains("\0"),
                  validDLLOverrideModes.contains(mode) else {
                throw WineRegistryError.invalidDLLOverrideSpec("\(item.dll)=\(item.mode)")
            }
            normalizedOverrides.append((dll: normalizedName, mode: mode))
            applied[normalizedName] = mode
        }

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.dllOverridesPlan(overrides: normalizedOverrides)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    return applied
                }
            }

            let userRegURL = root.appendingPathComponent("user.reg")
            try updateRegistryFile(at: userRegURL, createIfMissing: true) { userText in
                applySectionMutations(
                    in: userText,
                    section: "[Software\\\\Wine\\\\DllOverrides]",
                    updates: normalizedOverrides.map { item in
                        ("\"\(escapeRegString(item.dll))\"", "\"\(escapeRegString(item.mode))\"")
                    }
                )
            }
            return applied
        }
    }

    public static func applyGamepadMode(
        prefixPath: String,
        mode: GamepadInputMode,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.gamepadPlan(mode: mode)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    return
                }
            }

            let spec = GamepadConfig.registrySpec(for: mode)
            let sysRegURL = root.appendingPathComponent("system.reg")
            let section = GamepadRegistrySpec.wineBusSystemRegSection
            try updateRegistryFile(at: sysRegURL, createIfMissing: true) { sysText in
                applySectionMutations(
                    in: sysText,
                    section: section,
                    updates: [
                        ("\"Enable SDL\"", String(format: "dword:%08x", spec.enableSDL)),
                        ("\"DisableHidraw\"", String(format: "dword:%08x", spec.disableHidraw)),
                        ("\"Map Controllers\"", String(format: "dword:%08x", spec.mapControllers)),
                    ]
                )
            }
        }
    }

    /// Pure string transform syncing `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`
    /// to the macOS system proxy state:
    /// - Enabled: sets `ProxyEnable=dword:00000001`, `ProxyServer`, and Windows semicolon `ProxyOverride`
    ///   guaranteed to include `localhost;127.0.0.1;[::1];*.local;<local>` + system `ExceptionsList`.
    /// - Disabled: resets `ProxyEnable=dword:00000000` and removes stale `ProxyServer`.
    public static func applyInternetSettingsProxy(
        in userRegText: String,
        proxy: SystemProxyConfiguration
    ) -> String {
        let defaultConnValue = SystemProxyConfiguration.wineRegHexValue(
            from: proxy.defaultConnectionSettingsBinaryData()
        )
        var updated: String
        if proxy.isEnabled {
            var updates: [(key: String, value: String)] = [
                ("\"ProxyEnable\"", "dword:00000001"),
                ("\"ProxyOverride\"", "\"\(escapeRegString(proxy.windowsProxyOverrideValue()))\""),
            ]
            if let server = proxy.windowsProxyServerValue(), !server.isEmpty {
                updates.append(("\"ProxyServer\"", "\"\(escapeRegString(server))\""))
            }
            updated = applySectionMutations(
                in: userRegText,
                section: internetSettingsSection,
                updates: updates
            )
        } else {
            updated = applySectionMutations(
                in: userRegText,
                section: internetSettingsSection,
                updates: [
                    ("\"ProxyEnable\"", "dword:00000000"),
                ],
                removals: ["\"ProxyServer\""]
            )
        }
        updated = applySectionMutations(
            in: updated,
            section: internetSettingsConnectionsSection,
            updates: [
                ("\"DefaultConnectionSettings\"", defaultConnValue),
            ]
        )
        return updated
    }

    /// Pure string transform syncing `HKLM\Software\[Wow6432Node\]Microsoft\Windows\CurrentVersion\Internet Settings\Connections\WinHttpSettings`.
    public static func applyWinHttpProxySettings(
        in systemRegText: String,
        proxy: SystemProxyConfiguration
    ) -> String {
        let winHttpValue = SystemProxyConfiguration.wineRegHexValue(
            from: proxy.winHttpSettingsBinaryData()
        )
        let step1 = applySectionMutations(
            in: systemRegText,
            section: internetSettingsConnectionsSection,
            updates: [("\"WinHttpSettings\"", winHttpValue)]
        )
        return applySectionMutations(
            in: step1,
            section: winHttpConnectionsWow64Section,
            updates: [("\"WinHttpSettings\"", winHttpValue)]
        )
    }

    /// Synchronizes `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings` in a standalone
    /// Wine prefix to match `proxy`. No-ops cleanly if already up to date. Returns `true` if updated.
    @discardableResult
    public static func syncInternetSettingsProxy(
        prefixPath: String,
        proxy: SystemProxyConfiguration,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> Bool {
        let root = try validatePrefixRoot(prefixPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let userRegURL = root.appendingPathComponent("user.reg")
            let sysRegURL = root.appendingPathComponent("system.reg")
            let userSnapshot = try readRegistryFileWithEncoding(at: userRegURL)
            let sysSnapshot = try readRegistryFileWithEncoding(at: sysRegURL)
            let existingText = (userSnapshot.existedOnDisk && userSnapshot.originalByteCount == 0 && userSnapshot.text.isEmpty)
                ? defaultRegistryHeader
                : userSnapshot.text
            let existingSysText = (sysSnapshot.existedOnDisk && sysSnapshot.originalByteCount == 0 && sysSnapshot.text.isEmpty)
                ? defaultRegistryHeader
                : sysSnapshot.text

            let currentEnable = readRegValue(in: existingText, section: internetSettingsSection, key: "\"ProxyEnable\"")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let currentServer = readRegValue(in: existingText, section: internetSettingsSection, key: "\"ProxyServer\"")
            let currentOverride = readRegValue(in: existingText, section: internetSettingsSection, key: "\"ProxyOverride\"")
            let currentDefaultConn = normalizeHexRegValue(
                readRegValue(in: existingText, section: internetSettingsConnectionsSection, key: "\"DefaultConnectionSettings\"")
            )
            let currentWinHttp64 = normalizeHexRegValue(
                readRegValue(in: existingSysText, section: internetSettingsConnectionsSection, key: "\"WinHttpSettings\"")
            )
            let currentWinHttp32 = normalizeHexRegValue(
                readRegValue(in: existingSysText, section: winHttpConnectionsWow64Section, key: "\"WinHttpSettings\"")
            )

            let desiredEnable = proxy.isEnabled ? "dword:00000001" : "dword:00000000"
            let desiredServer = proxy.windowsProxyServerValue().map { "\"\(escapeRegString($0))\"" }
            let desiredOverride = proxy.isEnabled ? "\"\(escapeRegString(proxy.windowsProxyOverrideValue()))\"" : nil
            let desiredDefaultConn = normalizeHexRegValue(
                SystemProxyConfiguration.wineRegHexValue(from: proxy.defaultConnectionSettingsBinaryData())
            )
            let desiredWinHttp = normalizeHexRegValue(
                SystemProxyConfiguration.wineRegHexValue(from: proxy.winHttpSettingsBinaryData())
            )

            let alreadyInSync: Bool
            if proxy.isEnabled {
                alreadyInSync = (currentEnable == desiredEnable)
                    && (currentServer == desiredServer)
                    && (currentOverride == desiredOverride)
                    && (currentDefaultConn == desiredDefaultConn)
                    && (currentWinHttp64 == desiredWinHttp)
                    && (currentWinHttp32 == desiredWinHttp)
            } else {
                alreadyInSync = (currentEnable == desiredEnable) && (currentServer == nil || currentServer == "\"\"")
                    && (currentDefaultConn == desiredDefaultConn)
                    && (currentWinHttp64 == desiredWinHttp)
                    && (currentWinHttp32 == desiredWinHttp)
            }
            if alreadyInSync {
                return false
            }

            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.internetSettingsProxyPlan(proxy: proxy)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    return true
                }
            }

            let updated = applyInternetSettingsProxy(in: existingText, proxy: proxy)
            try writeRegistryFile(updated, to: userRegURL, encoding: userSnapshot.encoding)
            let updatedSys = applyWinHttpProxySettings(in: existingSysText, proxy: proxy)
            try writeRegistryFile(updatedSys, to: sysRegURL, encoding: sysSnapshot.encoding)
            return true
        }
    }

    /// Computes any missing Windows display-adapter driver metadata values required by
    /// Unreal Engine 4/5 (`FWindowsPlatformMisc::GetGPUDriverInfo`), AMD AGS, and RE Engine.
    /// Wine's `win32u` writes `DEVPKEY_Device_DriverProvider` under `Enum\PCI\...\Properties`
    /// but omits `ProviderName`, `ReleaseVersion`, and `Catalyst_Version` from
    /// `Control\Class\{4D36E968-E325-11CE-BFC1-08002BE10318}\0000`, causing UE5/AGS checks
    /// to miss the AMD branch and treat the user driver version as empty/too low.
    /// Never overwrites or downgrades existing version strings.
    public static func missingDisplayDriverMetadata(
        in systemRegText: String,
        isAccelVK: Bool
    ) -> [(key: String, section: String, valueName: String, data: String)] {
        let classValues = readSectionValues(in: systemRegText, section: displayClass0000Section)
        guard !classValues.isEmpty else { return [] }

        let desc = (classValues["DriverDesc"] ?? classValues["HardwareInformation.AdapterString"] ?? "").lowercased()
        let isAMD = isAccelVK
            || desc.contains("amd")
            || desc.contains("radeon")
            || desc.contains("ati ")
            || systemRegText.localizedCaseInsensitiveContains("Enum\\\\PCI\\\\VEN_1002&")
        let isNVIDIA = !isAMD && (desc.contains("nvidia") || desc.contains("geforce") || desc.contains("rtx") || desc.contains("gtx"))
        let isIntel = !isAMD && !isNVIDIA && (desc.contains("intel") || desc.contains("arc") || desc.contains("uhd") || desc.contains("iris"))

        var missing: [(key: String, section: String, valueName: String, data: String)] = []
        func addIfMissing(key: String, section: String, existing: [String: String], name: String, value: String) {
            let existingVal = existing.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if existingVal.isEmpty {
                missing.append((key, section, name, value))
            }
        }

        if isAMD {
            let radeonVer = classValues.first(where: { $0.key.caseInsensitiveCompare("RadeonSoftwareVersion") == .orderedSame })?.value
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveRadeonVer = (radeonVer?.isEmpty == false) ? radeonVer! : "28.10.10"
            let releaseVer = "\(effectiveRadeonVer).01-261211a-AMD-Software-Adrenalin-Edition"
            let adapterDesc = classValues.first(where: { $0.key.caseInsensitiveCompare("DriverDesc") == .orderedSame })?.value
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveAdapterString = (adapterDesc?.isEmpty == false) ? adapterDesc! : "AMD Radeon Graphics"

            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "HardwareInformation.AdapterString",
                value: effectiveAdapterString
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "DriverDate",
                value: "12-12-2026"
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "ProviderName",
                value: "Advanced Micro Devices, Inc."
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "DriverVersion",
                value: "35.0.21025.1024"
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "RadeonSoftwareEdition",
                value: "AMD Software: Adrenalin Edition"
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "RadeonSoftwareVersion",
                value: effectiveRadeonVer
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "Catalyst_Version",
                value: effectiveRadeonVer
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "ReleaseVersion",
                value: releaseVer
            )

            let cbtValues = readSectionValues(in: systemRegText, section: atiTechnologiesCBTSection)
            addIfMissing(
                key: WineRegistryCommandPlan.atiTechnologiesCBTKey,
                section: atiTechnologiesCBTSection,
                existing: cbtValues,
                name: "ReleaseVersion",
                value: releaseVer
            )
        } else if isNVIDIA {
            let adapterDesc = classValues.first(where: { $0.key.caseInsensitiveCompare("DriverDesc") == .orderedSame })?.value
                .trimmingCharacters(in: .whitespacesAndNewlines)
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "HardwareInformation.AdapterString",
                value: (adapterDesc?.isEmpty == false) ? adapterDesc! : "NVIDIA Graphics"
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "DriverDate",
                value: "12-12-2026"
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "ProviderName",
                value: "NVIDIA"
            )
        } else if isIntel {
            let adapterDesc = classValues.first(where: { $0.key.caseInsensitiveCompare("DriverDesc") == .orderedSame })?.value
                .trimmingCharacters(in: .whitespacesAndNewlines)
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "HardwareInformation.AdapterString",
                value: (adapterDesc?.isEmpty == false) ? adapterDesc! : "Intel Graphics"
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "DriverDate",
                value: "12-12-2026"
            )
            addIfMissing(
                key: WineRegistryCommandPlan.displayClass0000Key,
                section: displayClass0000Section,
                existing: classValues,
                name: "ProviderName",
                value: "Intel Corporation"
            )
        }

        let videoMapValues = readSectionValues(in: systemRegText, section: hardwareDeviceMapVideoSection)
        addIfMissing(
            key: WineRegistryCommandPlan.hardwareDeviceMapVideoKey,
            section: hardwareDeviceMapVideoSection,
            existing: videoMapValues,
            name: "\\Device\\Video0",
            value: "\\Registry\\Machine\\System\\CurrentControlSet\\Control\\Class\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\0000"
        )

        return missing
    }

    public struct DisplayPCISupplement: Equatable, Sendable {
        public let key: String
        public let section: String
        public let valueName: String
        public let type: WineRegistryValueType
        public let data: String
        public let multiSZValues: [String]
    }

    /// Scans `HKLM\SYSTEM\CurrentControlSet\Enum\PCI\VEN_XXXX&DEV_YYYY...` Display-class nodes
    /// and ensures:
    /// 1) The live PCI node's `HardwareID` (`REG_MULTI_SZ`) includes the Vulkan/DXGI zero-subsys/zero-rev
    ///    identifier (`PCI\VEN_XXXX&DEV_YYYY&SUBSYS_00000000&REV_00`) and base `PCI\VEN_XXXX&DEV_YYYY`.
    /// 2) A matching DXGI zero-subsys sibling `Enum\PCI\VEN_XXXX&DEV_YYYY&SUBSYS_00000000&REV_00\00000000`
    ///    and `Control\DeviceClasses\{5B45201D-F2F2-4F3B-85BB-30FF1F953599}` interface exist so games
    ///    like Shadow of the Tomb Raider (Nixxes `NxApp`) calling `SetupDiGetClassDevsW` +
    ///    `SetupDiGetDeviceInstanceIdW` match the active DXGI adapter (`SubSysId=0, Revision=0`) and
    ///    read `DriverDesc`/`DriverVersion` without showing "No graphics card installed".
    public static func missingDisplayPCIHardwareIDs(
        in systemRegText: String,
        forceResync: Bool = false
    ) -> [DisplayPCISupplement] {
        let pattern = #"\[System\\\\ControlSet001\\\\Enum\\\\PCI\\\\(VEN_([0-9A-Fa-f]{4})&DEV_([0-9A-Fa-f]{4})[^\\\]]*)\\\\([^\\\]]+)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsText = systemRegText as NSString
        let matches = regex.matches(in: systemRegText, range: NSRange(location: 0, length: nsText.length))
        var updates: [DisplayPCISupplement] = []
        var seenSections = Set<String>()
        var seenZeroSubsys = Set<String>()

        for match in matches where match.numberOfRanges >= 5 {
            let sectionHeader = nsText.substring(with: match.range(at: 0))
            let sectionKeyLower = sectionHeader.lowercased()
            guard seenSections.insert(sectionKeyLower).inserted else { continue }

            let pciDeviceSegment = nsText.substring(with: match.range(at: 1))
            let ven = nsText.substring(with: match.range(at: 2)).uppercased()
            let dev = nsText.substring(with: match.range(at: 3)).uppercased()
            let instanceSegment = nsText.substring(with: match.range(at: 4))
            if instanceSegment.contains("\\\\") { continue }

            let vals = readSectionValues(in: systemRegText, section: sectionHeader)
            let cls = (vals["Class"] ?? "").lowercased()
            let guid = (vals["ClassGUID"] ?? "").lowercased()
            guard cls == "display" || guid.contains("4d36e968-e325-11ce-bfc1-08002be10318") else {
                continue
            }

            let rawHW = readRegValue(in: systemRegText, section: sectionHeader, key: "\"HardwareID\"") ?? ""
            var existingIDs = parseRegMultiSZ(rawHW)
            if existingIDs.isEmpty {
                existingIDs = ["PCI\\\(pciDeviceSegment)"]
            }
            let zeroSegment = "VEN_\(ven)&DEV_\(dev)&SUBSYS_00000000&REV_00"
            let zeroSubsysID = "PCI\\\(zeroSegment)"
            let baseVenDevID = "PCI\\VEN_\(ven)&DEV_\(dev)"
            let existingLower = Set(existingIDs.map { $0.lowercased() })
            var nextIDs = existingIDs
            var changed = false
            for extra in [zeroSubsysID, baseVenDevID] {
                if !existingLower.contains(extra.lowercased()) {
                    nextIDs.append(extra)
                    changed = true
                }
            }
            if changed || forceResync {
                let regKey = #"HKLM\System\CurrentControlSet\Enum\PCI\"# + pciDeviceSegment + #"\"# + instanceSegment
                updates.append(DisplayPCISupplement(
                    key: regKey,
                    section: sectionHeader,
                    valueName: "HardwareID",
                    type: .multiSZ,
                    data: nextIDs.joined(separator: "\\0"),
                    multiSZValues: nextIDs
                ))
            }

            // Emit sibling zero-subsys Enum\PCI + DeviceClasses interface when hardware node has non-zero SUBSYS/REV.
            if pciDeviceSegment.caseInsensitiveCompare(zeroSegment) != .orderedSame,
               seenZeroSubsys.insert(zeroSegment.lowercased()).inserted {
                let sibSection = "[System\\\\ControlSet001\\\\Enum\\\\PCI\\\\\(zeroSegment)\\\\\(instanceSegment)]"
                let sibVals = readSectionValues(in: systemRegText, section: sibSection)
                let dcGUID = "{5B45201D-F2F2-4F3B-85BB-30FF1F953599}"
                let dcLeaf = "##?#PCI#\(zeroSegment)#\(instanceSegment)#\(dcGUID)"
                let dcSection = "[System\\\\ControlSet001\\\\Control\\\\DeviceClasses\\\\\(dcGUID)\\\\\(dcLeaf)]"
                let dcVals = readSectionValues(in: systemRegText, section: dcSection)
                let needsSibling = forceResync || sibVals["Driver"] == nil || dcVals["DeviceInstance"] == nil
                if needsSibling {
                    let sibKey = #"HKLM\System\CurrentControlSet\Enum\PCI\"# + zeroSegment + #"\"# + instanceSegment
                    let deviceDesc = vals["DeviceDesc"] ?? "Display Adapter"
                    let driverRef = vals["Driver"] ?? #"{4D36E968-E325-11CE-BFC1-08002BE10318}\0000"#
                    let sibMulti = [zeroSubsysID, baseVenDevID]
                    updates.append(DisplayPCISupplement(key: sibKey, section: sibSection, valueName: "Class", type: .sz, data: "Display", multiSZValues: []))
                    updates.append(DisplayPCISupplement(key: sibKey, section: sibSection, valueName: "ClassGUID", type: .sz, data: "{4d36e968-e325-11ce-bfc1-08002be10318}", multiSZValues: []))
                    updates.append(DisplayPCISupplement(key: sibKey, section: sibSection, valueName: "DeviceDesc", type: .sz, data: deviceDesc, multiSZValues: []))
                    updates.append(DisplayPCISupplement(key: sibKey, section: sibSection, valueName: "Driver", type: .sz, data: driverRef, multiSZValues: []))
                    updates.append(DisplayPCISupplement(key: sibKey, section: sibSection, valueName: "HardwareID", type: .multiSZ, data: sibMulti.joined(separator: "\\0"), multiSZValues: sibMulti))

                    let dcKey = #"HKLM\System\CurrentControlSet\Control\DeviceClasses\"# + dcGUID + #"\"# + dcLeaf
                    let dcHashKey = dcKey + "\\#"
                    let dcHashSection = "[System\\\\ControlSet001\\\\Control\\\\DeviceClasses\\\\\(dcGUID)\\\\\(dcLeaf)\\\\#]"
                    let dcCtrlKey = dcHashKey + #"\Control"#
                    let dcCtrlSection = "[System\\\\ControlSet001\\\\Control\\\\DeviceClasses\\\\\(dcGUID)\\\\\(dcLeaf)\\\\#\\\\Control]"
                    let symLink = #"\\?\PCI#"# + zeroSegment + "#" + instanceSegment + "#" + dcGUID
                    updates.append(DisplayPCISupplement(key: dcKey, section: dcSection, valueName: "DeviceInstance", type: .sz, data: "\(zeroSubsysID)\\\(instanceSegment)", multiSZValues: []))
                    updates.append(DisplayPCISupplement(key: dcHashKey, section: dcHashSection, valueName: "SymbolicLink", type: .sz, data: symLink, multiSZValues: []))
                    updates.append(DisplayPCISupplement(key: dcCtrlKey, section: dcCtrlSection, valueName: "Linked", type: .dword, data: "1", multiSZValues: []))
                }
            }
        }
        return updates
    }

    private static func parseRegMultiSZ(_ rawValue: String) -> [String] {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.lowercased().hasPrefix("str(7):\"") {
            var inner = String(trimmed.dropFirst("str(7):\"".count))
            if inner.hasSuffix("\"") { inner.removeLast() }
            let parts = inner.components(separatedBy: "\\0")
            return parts
                .map { $0.replacingOccurrences(of: "\\\\", with: "\\").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 {
            let inner = String(trimmed.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\\", with: "\\")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return inner.isEmpty ? [] : [inner]
        }
        return []
    }

    /// Idempotently supplements missing Windows display-adapter driver metadata in `system.reg`.
    /// Returns the list of supplemented value names, or empty if already complete.
    @discardableResult
    public static func syncDisplayDriverMetadata(
        prefixPath: String,
        isAccelVK: Bool,
        forceClassResync: Bool = false,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> [String] {
        let root = try validatePrefixRoot(prefixPath)
        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let sysRegURL = root.appendingPathComponent("system.reg")
            guard let sysSnapshot = try readExistingRegistryFileIfExists(at: sysRegURL) else {
                return []
            }
            let existingSysText = sysSnapshot.text
            var missing = missingDisplayDriverMetadata(in: existingSysText, isAccelVK: isAccelVK)
            let missingPCI = missingDisplayPCIHardwareIDs(in: existingSysText, forceResync: forceClassResync)
            if forceClassResync {
                // On cold `wineserver` boot, Wine's `win32u.so` display init recreates
                // `Control\Class\{4D36E968-...}\0000` in memory and may not yet have flushed
                // `system.reg` to disk. Re-emit the non-destructive supplemental class keys
                // (`ProviderName`, `Catalyst_Version`, `ReleaseVersion`) so live registry queries
                // immediately observe them without overwriting Wine's `DriverVersion` / `RadeonSoftwareVersion`.
                let classValues = readSectionValues(in: existingSysText, section: displayClass0000Section)
                let rawDesc = (classValues.first(where: { $0.key.caseInsensitiveCompare("DriverDesc") == .orderedSame })?.value ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let desc = rawDesc.lowercased()
                let hasRadeonKey = classValues.keys.contains(where: { $0.caseInsensitiveCompare("RadeonSoftwareVersion") == .orderedSame })
                let isAMD = isAccelVK || hasRadeonKey || desc.contains("radeon") || desc.contains("amd")
                let isNVIDIA = !isAMD && (desc.contains("nvidia") || desc.contains("geforce") || desc.contains("rtx") || desc.contains("gtx"))
                let isIntel = !isAMD && !isNVIDIA && desc.contains("intel")
                func appendUnique(_ key: String, _ section: String, _ name: String, _ value: String) {
                    if !missing.contains(where: { $0.key == key && $0.valueName.caseInsensitiveCompare(name) == .orderedSame }) {
                        missing.append((key, section, name, value))
                    }
                }
                let effectiveAdapterString = !rawDesc.isEmpty ? rawDesc : (isAMD ? "AMD Radeon Graphics" : (isNVIDIA ? "NVIDIA Graphics" : "Intel Graphics"))
                appendUnique(WineRegistryCommandPlan.displayClass0000Key, displayClass0000Section, "HardwareInformation.AdapterString", effectiveAdapterString)
                appendUnique(WineRegistryCommandPlan.displayClass0000Key, displayClass0000Section, "DriverDate", "12-12-2026")
                appendUnique(
                    WineRegistryCommandPlan.hardwareDeviceMapVideoKey,
                    hardwareDeviceMapVideoSection,
                    "\\Device\\Video0",
                    "\\Registry\\Machine\\System\\CurrentControlSet\\Control\\Class\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\0000"
                )
                if isAMD {
                    let radeonVer = classValues.first(where: { $0.key.caseInsensitiveCompare("RadeonSoftwareVersion") == .orderedSame })?.value
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let effectiveRadeonVer = (radeonVer?.isEmpty == false) ? radeonVer! : "28.10.10"
                    let releaseVer = "\(effectiveRadeonVer).01-261211a-AMD-Software-Adrenalin-Edition"
                    appendUnique(WineRegistryCommandPlan.displayClass0000Key, displayClass0000Section, "ProviderName", "Advanced Micro Devices, Inc.")
                    appendUnique(WineRegistryCommandPlan.displayClass0000Key, displayClass0000Section, "Catalyst_Version", effectiveRadeonVer)
                    appendUnique(WineRegistryCommandPlan.displayClass0000Key, displayClass0000Section, "ReleaseVersion", releaseVer)
                } else if isNVIDIA {
                    appendUnique(WineRegistryCommandPlan.displayClass0000Key, displayClass0000Section, "ProviderName", "NVIDIA")
                } else if isIntel {
                    appendUnique(WineRegistryCommandPlan.displayClass0000Key, displayClass0000Section, "ProviderName", "Intel Corporation")
                }
            }
            guard !missing.isEmpty || !missingPCI.isEmpty else { return [] }

            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                // Wine treats `HKLM\HARDWARE` as a volatile kernel hive where `reg add` returns
                // exit code 1 ("Unable to access or create the specified registry key"), so exclude
                // `HKLM\HARDWARE\DEVICEMAP\VIDEO` from the online `reg add` batch to avoid aborting
                // the Display Class and Enum\PCI updates.
                let regSafeMissing = missing.filter {
                    !$0.key.lowercased().hasPrefix(#"hklm\hardware\"#)
                }
                // Never block on `wineserver -w` during live post-boot resync while Steam/games are running;
                // `wine reg add` updates the live wineserver registry immediately and wineserver flushes asynchronously.
                var typedEntries: [(key: String, valueName: String, type: WineRegistryValueType, data: String)] =
                    regSafeMissing.map { ($0.key, $0.valueName, .sz, $0.data) }
                for pci in missingPCI {
                    typedEntries.append((
                        key: pci.key,
                        valueName: pci.valueName,
                        type: pci.type,
                        data: pci.data
                    ))
                }
                if !typedEntries.isEmpty {
                    let plan = WineRegistryCommandPlan.displayDriverMetadataTypedPlan(
                        entries: typedEntries,
                        flushWithWineserver: !forceClassResync
                    )
                    let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                    if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                        return regSafeMissing.map(\.valueName) + missingPCI.map(\.valueName)
                    }
                }
            }

            var updated = existingSysText
            let grouped = Dictionary(grouping: missing, by: \.section)
            for section in grouped.keys.sorted() {
                let items = grouped[section] ?? []
                updated = applySectionMutations(
                    in: updated,
                    section: section,
                    updates: items.map { ("\"\(escapeRegString($0.valueName))\"", "\"\(escapeRegString($0.data))\"") }
                )
            }
            for pci in missingPCI {
                let formattedVal: String
                switch pci.type {
                case .multiSZ:
                    let encoded = pci.multiSZValues.map { escapeRegString($0) }.joined(separator: "\\0")
                    formattedVal = "str(7):\"\(encoded)\\0\""
                case .dword:
                    let num = UInt32(pci.data) ?? 1
                    formattedVal = String(format: "dword:%08x", num)
                default:
                    formattedVal = "\"\(escapeRegString(pci.data))\""
                }
                updated = applySectionMutations(
                    in: updated,
                    section: pci.section,
                    updates: [("\"\(escapeRegString(pci.valueName))\"", formattedVal)]
                )
            }
            try writeRegistryFile(updated, to: sysRegURL, encoding: sysSnapshot.encoding)
            return missing.map(\.valueName) + missingPCI.map(\.valueName)
        }
    }

    /// Sets `HKCU\Software\Wine\WineDbg\ShowCrashDialog = dword:00000000` when the key is absent,
    /// matching CrossOver/Proton defaults so transient helper faults (e.g. `steamwebhelper.exe`
    /// Chromium stack sampler or `steamsysinfo.exe`) do not freeze the UI behind a modal
    /// `Program Error` dialog and block Steam's automatic recovery. Respects explicit user values.
    @discardableResult
    public static func ensureCrashDialogDisabled(
        prefixPath: String,
        wineBinaryPath: String? = nil,
        wineserverPath: String? = nil,
        frameworksDir: String? = nil
    ) throws -> Bool {
        let root = try validatePrefixRoot(prefixPath)
        return try WineRegistryCommandRunner.withPrefixLock(prefixPath: root.path) {
            let userRegURL = root.appendingPathComponent("user.reg")
            let userSnapshot = try readRegistryFileWithEncoding(at: userRegURL)
            let existingUserText = (userSnapshot.existedOnDisk && userSnapshot.originalByteCount == 0 && userSnapshot.text.isEmpty)
                ? defaultRegistryHeader
                : userSnapshot.text
            if readRegValue(in: existingUserText, section: wineDbgSection, key: "\"ShowCrashDialog\"") != nil {
                return false
            }

            if let engine = WineRegistryEngineConfig.resolve(
                wineBinaryPath: wineBinaryPath,
                wineserverPath: wineserverPath,
                frameworksDir: frameworksDir
            ) {
                let plan = WineRegistryCommandPlan.wineDbgCrashDialogPlan(showCrashDialog: false)
                let result = WineRegistryCommandRunner.execute(plan: plan, prefixPath: root.path, engine: engine)
                if try handleRuntimeCommandResult(result, prefixPath: root.path) {
                    return true
                }
            }

            let updated = applySectionMutations(
                in: existingUserText,
                section: wineDbgSection,
                updates: [("\"ShowCrashDialog\"", "dword:00000000")]
            )
            try writeRegistryFile(updated, to: userRegURL, encoding: userSnapshot.encoding)
            return true
        }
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
