import Foundation

public enum WindowsExecutableKind: String, Codable, Equatable, Sendable, CaseIterable {
    case exe
    case msi
    case bat
    case cmd

    public static let supportedExtensions: Set<String> = ["exe", "msi", "bat", "cmd"]

    public static func classify(path: String) -> WindowsExecutableKind? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ext = URL(fileURLWithPath: trimmed).pathExtension.lowercased()
        return WindowsExecutableKind(rawValue: ext)
    }

    public var badgeText: String {
        ".\(rawValue)"
    }
}

public enum IncomingFileActionKind: String, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    case temporaryRun
    case installer
    case addToLibrary

    public var id: String { rawValue }

    private static let installerKeywords: [String] = [
        "setup",
        "install",
        "installer",
        "vcredist",
        "dxsetup",
        "redist",
        "update",
        "updater",
        "patcher",
        "bootstrapper",
    ]

    public static func recommendedAction(for path: String) -> IncomingFileActionKind {
        guard let kind = WindowsExecutableKind.classify(path: path) else {
            return .temporaryRun
        }
        switch kind {
        case .msi:
            return .installer
        case .bat, .cmd:
            return .temporaryRun
        case .exe:
            let stem = URL(fileURLWithPath: path)
                .deletingPathExtension()
                .lastPathComponent
                .lowercased()
            if installerKeywords.contains(where: { stem.contains($0) }) {
                return .installer
            }
            return .temporaryRun
        }
    }
}

public struct IncomingFileRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let fileURL: URL
    public let kind: WindowsExecutableKind
    public let preselectedPrefixPath: String?
    public let recommendedAction: IncomingFileActionKind

    public init(
        id: UUID = UUID(),
        fileURL: URL,
        kind: WindowsExecutableKind,
        preselectedPrefixPath: String? = nil,
        recommendedAction: IncomingFileActionKind? = nil
    ) {
        self.id = id
        self.fileURL = fileURL
        self.kind = kind
        self.preselectedPrefixPath = preselectedPrefixPath
        self.recommendedAction = recommendedAction ?? IncomingFileActionKind.recommendedAction(for: fileURL.path)
    }
}

public struct RunCommandRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let initialFileURL: URL?
    public let preselectedPrefixPath: String?

    public init(
        id: UUID = UUID(),
        initialFileURL: URL? = nil,
        preselectedPrefixPath: String? = nil
    ) {
        self.id = id
        self.initialFileURL = initialFileURL
        self.preselectedPrefixPath = preselectedPrefixPath
    }
}

public struct InstallExecutableRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let initialURL: URL?
    public let preselectedPrefixPath: String?

    public init(
        id: UUID = UUID(),
        initialURL: URL? = nil,
        preselectedPrefixPath: String? = nil
    ) {
        self.id = id
        self.initialURL = initialURL
        self.preselectedPrefixPath = preselectedPrefixPath
    }
}

public enum WineCommandInvocation {
    /// Builds the argument list passed to the `wine` binary for `.exe`, `.msi`, `.bat`, and `.cmd`,
    /// preserving optional virtual desktop wrapping.
    public static func buildWineArguments(
        exePath: String,
        appArguments: [String],
        virtualDesktopEnabled: Bool = false,
        virtualDesktopResolution: String = ""
    ) -> [String] {
        var wineArgs: [String] = []
        if virtualDesktopEnabled {
            let res = virtualDesktopResolution.trimmingCharacters(in: .whitespacesAndNewlines)
            if !res.isEmpty {
                wineArgs += ["explorer", "/desktop=Vulmet,\(res)"]
            }
        }

        let trimmedExe = exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        switch WindowsExecutableKind.classify(path: trimmedExe) {
        case .msi:
            wineArgs += ["msiexec", "/i", trimmedExe]
        case .bat, .cmd:
            wineArgs += ["cmd", "/c", trimmedExe]
        case .exe, nil:
            wineArgs.append(trimmedExe)
        }
        wineArgs.append(contentsOf: appArguments)
        return wineArgs
    }

    public static func defaultTitle(forPath path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Windows Command" }
        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        let stem = URL(fileURLWithPath: normalized)
            .deletingPathExtension()
            .lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "Windows Command" : stem
    }

    public static func defaultWorkingDirectory(forPath path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return "" }
        let parent = URL(fileURLWithPath: trimmed).deletingLastPathComponent().path
        return parent == "/" ? "" : parent
    }

    public static func isSupportedIncomingURL(
        _ url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return true
        }
        return WindowsExecutableKind.classify(path: url.path) != nil
    }
}
