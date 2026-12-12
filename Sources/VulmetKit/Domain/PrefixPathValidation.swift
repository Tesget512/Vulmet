import Foundation

public enum PrefixPathValidationError: LocalizedError, Equatable, Sendable {
    case emptyName
    case invalidContainerName(String)
    case destinationEscapesManagedRoot(name: String, managedRoot: String)

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "Container name is required."
        case .invalidContainerName(let name):
            return "Invalid container name '\(name)': must not be '.', '..', or contain path separators or control characters."
        case .destinationEscapesManagedRoot(let name, let root):
            return "Container destination for '\(name)' escapes managed prefixes root: \(root)"
        }
    }
}

/// Validates container names and enforces managed `Prefixes/` root containment against path traversal
/// and symlink escapes.
public enum PrefixPathValidation {
    /// Validates and trims a container name.
    /// Rejects empty/whitespace-only values, `.`, `..`, `/`, `\`, NUL, and newline characters.
    public static func validateContainerName(_ rawName: String) throws -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PrefixPathValidationError.emptyName
        }
        guard trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              !trimmed.contains("\n"),
              !trimmed.contains("\r") else {
            throw PrefixPathValidationError.invalidContainerName(rawName)
        }
        return trimmed
    }

    /// Validates `rawName` and resolves its managed destination directory strictly under `managedPrefixesRoot`,
    /// checking both lexical standardization and symlink resolution containment.
    public static func validatedManagedPrefixURL(
        name rawName: String,
        managedPrefixesRoot: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let cleanName = try validateContainerName(rawName)
        let standardizedRoot = managedPrefixesRoot.standardizedFileURL
        let lexicalDest = standardizedRoot
            .appendingPathComponent(cleanName, isDirectory: true)
            .standardizedFileURL

        guard lexicalDest.deletingLastPathComponent().path == standardizedRoot.path,
              lexicalDest.path != standardizedRoot.path,
              lexicalDest.path.hasPrefix(standardizedRoot.path + "/") else {
            throw PrefixPathValidationError.destinationEscapesManagedRoot(
                name: rawName,
                managedRoot: standardizedRoot.path
            )
        }

        let resolvedRoot = standardizedRoot.resolvingSymlinksInPath().standardizedFileURL
        let resolvedDest: URL
        if let linkTarget = try? fileManager.destinationOfSymbolicLink(atPath: lexicalDest.path) {
            let linkDestURL: URL
            if linkTarget.hasPrefix("/") {
                linkDestURL = URL(fileURLWithPath: linkTarget).standardizedFileURL
            } else {
                linkDestURL = resolvedRoot.appendingPathComponent(linkTarget).standardizedFileURL
            }
            guard linkDestURL.path != resolvedRoot.path,
                  linkDestURL.path.hasPrefix(resolvedRoot.path + "/") else {
                throw PrefixPathValidationError.destinationEscapesManagedRoot(
                    name: rawName,
                    managedRoot: resolvedRoot.path
                )
            }
            resolvedDest = lexicalDest.resolvingSymlinksInPath().standardizedFileURL
        } else if fileManager.fileExists(atPath: lexicalDest.path) {
            resolvedDest = lexicalDest.resolvingSymlinksInPath().standardizedFileURL
        } else {
            resolvedDest = resolvedRoot
                .appendingPathComponent(cleanName, isDirectory: true)
                .standardizedFileURL
        }

        guard resolvedDest.path != resolvedRoot.path,
              resolvedDest.path.hasPrefix(resolvedRoot.path + "/") else {
            throw PrefixPathValidationError.destinationEscapesManagedRoot(
                name: rawName,
                managedRoot: resolvedRoot.path
            )
        }

        _ = try WineRegistryEditor.validatePrefixRoot(lexicalDest.path)
        return lexicalDest
    }
}
