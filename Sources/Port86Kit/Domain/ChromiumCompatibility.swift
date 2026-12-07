import Foundation

public enum ChromiumCompatMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case disableDirectComposition = "disable_dcomp"
    case softwareFallback = "software_fallback"

    public var id: String { rawValue }

    public var launchArguments: [String] {
        switch self {
        case .off:
            return []
        case .disableDirectComposition:
            return ["--disable-direct-composition", "--disable-gpu-vsync"]
        case .softwareFallback:
            return ["--no-sandbox", "--in-process-gpu", "--disable-gpu", "--disable-gpu-compositing"]
        }
    }
}

public struct ElectronDetectionResult: Equatable, Sendable {
    public let detected: Bool
    public let markers: [String]

    public init(detected: Bool, markers: [String]) {
        self.detected = detected
        self.markers = markers
    }

    public var recommendedMode: ChromiumCompatMode {
        detected ? .softwareFallback : .off
    }

    public var recommendedBackend: GraphicsBackendKind {
        detected ? .wine : .d3dmetal
    }

    public func recommendedBackend(
        hasAMDRDNA: Bool,
        accelVKInstalled: Bool,
        d3dMetalAvailable: Bool
    ) -> GraphicsBackendKind {
        if detected { return .wine }
        if hasAMDRDNA && accelVKInstalled { return .accelvk }
        if d3dMetalAvailable { return .d3dmetal }
        return .wine
    }
}

public enum ChromiumCompatibility {
    public static func mergeLaunchArguments(
        mode: ChromiumCompatMode,
        existingArgs: [String]
    ) -> [String] {
        guard mode != .off else { return existingArgs }
        var result = existingArgs
        let existingLower = Set(existingArgs.map { $0.lowercased() })
        for flag in mode.launchArguments where !existingLower.contains(flag.lowercased()) {
            result.append(flag)
        }
        return result
    }

    public static func detectElectronOrChromium(atDirectory dirURL: URL) -> ElectronDetectionResult {
        let fm = FileManager.default
        var markers: [String] = []

        if hasCaseInsensitiveChild(in: dirURL, named: "chrome_elf.dll", isDirectory: false, fileManager: fm) {
            markers.append("chrome_elf.dll")
        }

        if let resourcesDir = findCaseInsensitiveChild(in: dirURL, named: "resources", isDirectory: true, fileManager: fm),
           hasCaseInsensitiveChild(in: resourcesDir, named: "app.asar", isDirectory: false, fileManager: fm) {
            markers.append("resources/app.asar")
        }

        return ElectronDetectionResult(detected: !markers.isEmpty, markers: markers)
    }

    public static func detectElectronOrChromium(forExecutable exeURL: URL) -> ElectronDetectionResult {
        let exeDir = exeURL.deletingLastPathComponent()
        let direct = detectElectronOrChromium(atDirectory: exeDir)
        if direct.detected {
            return direct
        }
        let parentDir = exeDir.deletingLastPathComponent()
        if parentDir.path != exeDir.path {
            return detectElectronOrChromium(atDirectory: parentDir)
        }
        return direct
    }

    public static func isElectronOrChromiumApp(
        exePath: String,
        mode: ChromiumCompatMode,
        prefixPath: String? = nil
    ) -> Bool {
        if mode != .off {
            return true
        }
        let trimmed = exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let resolved = prefixPath.flatMap {
            WineLaunchEnvironment.resolveWindowsPath(trimmed, prefixPath: $0)
        } ?? trimmed
        return detectElectronOrChromium(forExecutable: URL(fileURLWithPath: resolved).resolvingSymlinksInPath()).detected
    }

    private static func findCaseInsensitiveChild(
        in dirURL: URL,
        named target: String,
        isDirectory: Bool,
        fileManager: FileManager
    ) -> URL? {
        let exact = dirURL.appendingPathComponent(target, isDirectory: isDirectory)
        var exactIsDir: ObjCBool = false
        if fileManager.fileExists(atPath: exact.path, isDirectory: &exactIsDir),
           exactIsDir.boolValue == isDirectory {
            return exact
        }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return nil
        }
        let lowered = target.lowercased()
        for entry in entries where entry.lastPathComponent.lowercased() == lowered {
            let entryIsDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if entryIsDir == isDirectory {
                return entry
            }
        }
        return nil
    }

    private static func hasCaseInsensitiveChild(
        in dirURL: URL,
        named target: String,
        isDirectory: Bool,
        fileManager: FileManager
    ) -> Bool {
        findCaseInsensitiveChild(in: dirURL, named: target, isDirectory: isDirectory, fileManager: fileManager) != nil
    }
}
