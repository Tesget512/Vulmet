import Foundation

/// De-`.app`-ifies downloaded or imported upstream Wine bundles (such as Gcenx `Wine Staging.app` /
/// `Wine Devel.app`) into plain runtime directories (`engine/` + optional `frameworks/`) and marks
/// the managed `Engines/` root with `.metadata_never_index` so Spotlight and Launch Services never
/// index nested `.app` bundles or pollute Finder's `.exe` "Open With" menu.
public enum WineEngineBundleNormalizer {
    public static let lsregisterPath =
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    public enum NormalizerError: LocalizedError, Equatable {
        case invalidWineAppBundle(String)
        case missingWinePayload(String)

        public var errorDescription: String? {
            switch self {
            case .invalidWineAppBundle(let path):
                return "Selected .app bundle does not contain a valid Wine runtime: \(path)"
            case .missingWinePayload(let path):
                return "Extracted Wine bundle is missing Contents/Resources/wine: \(path)"
            }
        }
    }

    public struct NormalizationResult: Equatable, Sendable {
        public let destinationDir: URL
        public let wineRoot: URL
        public let frameworksDir: URL?
        public let strippedAppNames: [String]

        public init(
            destinationDir: URL,
            wineRoot: URL,
            frameworksDir: URL?,
            strippedAppNames: [String]
        ) {
            self.destinationDir = destinationDir
            self.wineRoot = wineRoot
            self.frameworksDir = frameworksDir
            self.strippedAppNames = strippedAppNames
        }
    }

    public static let wineExecutableNames = ["wine", "wine64", "wineloader"]

    /// Creates `Engines/` if needed and writes `.metadata_never_index` to block Spotlight indexing.
    public static func ensureEnginesNoIndexMarker(enginesRoot: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: enginesRoot, withIntermediateDirectories: true)
        let marker = enginesRoot.appendingPathComponent(".metadata_never_index")
        if !fm.fileExists(atPath: marker.path) {
            fm.createFile(atPath: marker.path, contents: Data(), attributes: nil)
        }
    }

    /// Best-effort unregistration of an `.app` bundle from Launch Services before removal.
    public static func unregisterBundleFromLaunchServices(at bundleURL: URL) {
        guard FileManager.default.isExecutableFile(atPath: lsregisterPath) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: lsregisterPath)
        process.arguments = ["-u", bundleURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // Best-effort cleanup; ignore errors if LS has no entry for this bundle.
        }
    }

    /// Returns a clean non-`.app` directory name under `Engines/` for an imported `.app` bundle.
    public static func sanitizedDirectoryName(forAppBundleURL appURL: URL) -> String {
        var base = appURL.lastPathComponent
        while base.lowercased().hasSuffix(".app") {
            base = String(base.dropLast(4))
        }
        let trimmed = base
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "ImportedWine"
        }
        return trimmed
    }

    /// Checks whether a directory contains an executable `bin/wine`, `bin/wine64`, or `bin/wineloader`.
    public static func hasWineBinary(in wineRoot: URL) -> Bool {
        let fm = FileManager.default
        for name in wineExecutableNames {
            let candidate = wineRoot.appendingPathComponent("bin/\(name)").path
            if fm.isExecutableFile(atPath: candidate) {
                return true
            }
        }
        return false
    }

    /// Locates the internal Wine runtime root and optional `Frameworks` directory inside an `.app` bundle.
    public static func locatePayloadInsideAppBundle(_ appBundleURL: URL) -> (wineRoot: URL, frameworksDir: URL?)? {
        let fm = FileManager.default
        let wineCandidates = [
            appBundleURL.appendingPathComponent("Contents/Resources/wine", isDirectory: true),
            appBundleURL.appendingPathComponent("Contents/SharedSupport/wine", isDirectory: true),
            appBundleURL.appendingPathComponent("wswine.bundle", isDirectory: true),
        ]
        guard let wineRoot = wineCandidates.first(where: { hasWineBinary(in: $0) }) else {
            return nil
        }
        let fwCandidate = appBundleURL.appendingPathComponent("Contents/Frameworks", isDirectory: true)
        var isDir: ObjCBool = false
        let frameworksDir: URL? = (fm.fileExists(atPath: fwCandidate.path, isDirectory: &isDir) && isDir.boolValue)
            ? fwCandidate
            : nil
        return (wineRoot, frameworksDir)
    }

    /// Imports a local `Wine *.app` bundle into `enginesRoot/<SanitizedName>/` as plain `engine/`
    /// and optional `frameworks/` directories without ever copying the outer `.app` shell.
    public static func importAppBundleAsPlainDirectory(
        sourceAppURL: URL,
        enginesRoot: URL,
        destinationName: String? = nil,
        unregisterBundle: (URL) -> Void = unregisterBundleFromLaunchServices
    ) throws -> NormalizationResult {
        guard let payload = locatePayloadInsideAppBundle(sourceAppURL) else {
            throw NormalizerError.invalidWineAppBundle(sourceAppURL.path)
        }
        ensureEnginesNoIndexMarker(enginesRoot: enginesRoot)

        let fm = FileManager.default
        let folderName = destinationName ?? sanitizedDirectoryName(forAppBundleURL: sourceAppURL)
        let destDir = enginesRoot.appendingPathComponent(folderName, isDirectory: true)
        let stagingDir = enginesRoot.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let stagedEngine = stagingDir.appendingPathComponent("engine", isDirectory: true)
        try fm.copyItem(at: payload.wineRoot, to: stagedEngine)

        var stagedFrameworks: URL?
        if let srcFW = payload.frameworksDir {
            let dstFW = stagingDir.appendingPathComponent("frameworks", isDirectory: true)
            try fm.copyItem(at: srcFW, to: dstFW)
            stagedFrameworks = dstFW
        }

        // Clean up any stale legacy `<name>.app` directory in Engines/ if present.
        let legacyAppPath = enginesRoot.appendingPathComponent("\(folderName).app", isDirectory: true)
        if fm.fileExists(atPath: legacyAppPath.path) {
            unregisterBundle(legacyAppPath)
            try? fm.removeItem(at: legacyAppPath)
        }

        if fm.fileExists(atPath: destDir.path) {
            try fm.removeItem(at: destDir)
        }
        try fm.moveItem(at: stagingDir, to: destDir)

        let finalEngine = destDir.appendingPathComponent("engine", isDirectory: true)
        let finalFW = stagedFrameworks != nil ? destDir.appendingPathComponent("frameworks", isDirectory: true) : nil
        return NormalizationResult(
            destinationDir: destDir,
            wineRoot: finalEngine,
            frameworksDir: finalFW,
            strippedAppNames: [sourceAppURL.lastPathComponent]
        )
    }

    /// De-`.app`-ifies an extracted engine directory in place (for example after untarring a Gcenx
    /// tarball that contained `Wine Staging.app/` or migrating an existing `Engines/*.app` entry).
    ///
    /// - If `destDir` itself ends in `.app`, its payload is moved into a sibling non-`.app` directory
    ///   (`engine/` + `frameworks/`) and the `.app` directory is unregistered and removed.
    /// - If `destDir` contains one or more nested `*.app` bundles (e.g. `Engines/<tag>/Wine Staging.app`),
    ///   the Wine payload is moved into `<destDir>/engine` and `<destDir>/frameworks`, and every outer
    ///   `*.app` shell is unregistered and removed.
    /// - If `destDir` is already a plain directory without any `.app` bundles, returns `nil` (no-op).
    @discardableResult
    public static func normalizeExtractedEngineDirectory(
        at destDir: URL,
        enginesRoot: URL? = nil,
        unregisterBundle: (URL) -> Void = unregisterBundleFromLaunchServices
    ) throws -> NormalizationResult? {
        let fm = FileManager.default
        if let enginesRoot {
            ensureEnginesNoIndexMarker(enginesRoot: enginesRoot)
        }

        // Case 1: The engine entry itself is a `.app` bundle (e.g. Engines/Wine Staging.app).
        if destDir.pathExtension.lowercased() == "app" {
            let parentDir = enginesRoot ?? destDir.deletingLastPathComponent()
            ensureEnginesNoIndexMarker(enginesRoot: parentDir)
            guard let payload = locatePayloadInsideAppBundle(destDir) else {
                throw NormalizerError.missingWinePayload(destDir.path)
            }
            unregisterBundle(destDir)

            let targetName = sanitizedDirectoryName(forAppBundleURL: destDir)
            let targetDir = parentDir.appendingPathComponent(targetName, isDirectory: true)
            let stagingDir = parentDir.appendingPathComponent(".migrate-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stagingDir) }

            let stagedEngine = stagingDir.appendingPathComponent("engine", isDirectory: true)
            try fm.moveItem(at: payload.wineRoot, to: stagedEngine)
            var hasFrameworks = false
            if let srcFW = payload.frameworksDir {
                let dstFW = stagingDir.appendingPathComponent("frameworks", isDirectory: true)
                try fm.moveItem(at: srcFW, to: dstFW)
                hasFrameworks = true
            }

            // Preserve any existing vulmet-engine.json metadata if present inside the old bundle root.
            for metaName in ["vulmet-engine.json", "port86-engine.json"] {
                let oldMeta = destDir.appendingPathComponent(metaName)
                if fm.fileExists(atPath: oldMeta.path) {
                    try? fm.moveItem(at: oldMeta, to: stagingDir.appendingPathComponent(metaName))
                }
            }

            try fm.removeItem(at: destDir)
            if fm.fileExists(atPath: targetDir.path) {
                try fm.removeItem(at: targetDir)
            }
            try fm.moveItem(at: stagingDir, to: targetDir)

            let finalEngine = targetDir.appendingPathComponent("engine", isDirectory: true)
            let finalFW = hasFrameworks ? targetDir.appendingPathComponent("frameworks", isDirectory: true) : nil
            updateEngineMetadataPathsIfPresent(in: targetDir, hasFrameworks: hasFrameworks)
            return NormalizationResult(
                destinationDir: targetDir,
                wineRoot: finalEngine,
                frameworksDir: finalFW,
                strippedAppNames: [destDir.lastPathComponent]
            )
        }

        // Case 2: Nested `*.app` bundle(s) inside `destDir` (e.g. Gcenx tarball layout).
        let nestedApps = findNestedAppBundles(in: destDir)
        guard !nestedApps.isEmpty else {
            return nil
        }

        var extractedEngine: URL?
        var extractedFrameworks: URL?
        var strippedNames: [String] = []

        let targetEngine = destDir.appendingPathComponent("engine", isDirectory: true)
        let targetFrameworks = destDir.appendingPathComponent("frameworks", isDirectory: true)

        for appURL in nestedApps {
            unregisterBundle(appURL)
            strippedNames.append(appURL.lastPathComponent)
            if extractedEngine == nil, let payload = locatePayloadInsideAppBundle(appURL) {
                if fm.fileExists(atPath: targetEngine.path) {
                    try fm.removeItem(at: targetEngine)
                }
                try fm.moveItem(at: payload.wineRoot, to: targetEngine)
                extractedEngine = targetEngine

                if let srcFW = payload.frameworksDir {
                    if fm.fileExists(atPath: targetFrameworks.path) {
                        try fm.removeItem(at: targetFrameworks)
                    }
                    try fm.moveItem(at: srcFW, to: targetFrameworks)
                    extractedFrameworks = targetFrameworks
                }
            }
            try fm.removeItem(at: appURL)
        }

        // Also verify whether a valid wine binary already exists at `destDir/engine` if a secondary .app was stripped.
        let resolvedEngine: URL
        if let extractedEngine {
            resolvedEngine = extractedEngine
        } else if hasWineBinary(in: targetEngine) {
            resolvedEngine = targetEngine
        } else {
            throw NormalizerError.missingWinePayload(destDir.path)
        }

        let resolvedFW: URL? = extractedFrameworks ?? (
            fm.fileExists(atPath: targetFrameworks.path) ? targetFrameworks : nil
        )
        updateEngineMetadataPathsIfPresent(in: destDir, hasFrameworks: resolvedFW != nil)

        return NormalizationResult(
            destinationDir: destDir,
            wineRoot: resolvedEngine,
            frameworksDir: resolvedFW,
            strippedAppNames: strippedNames
        )
    }

    /// Finds top-most `*.app` bundles nested under `root` (up to depth 3) without descending inside matched `.app` bundles.
    public static func findNestedAppBundles(in root: URL, maxDepth: Int = 3) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []

        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
                if item.pathExtension.lowercased() == "app" {
                    found.append(item)
                } else {
                    walk(item, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 1)
        return found
    }

    /// Updates `vulmet-engine.json` (`wine_subdir` / `frameworks_subdir`) if it already existed and referenced a stripped `.app`.
    private static func updateEngineMetadataPathsIfPresent(in dir: URL, hasFrameworks: Bool) {
        let metaURL = dir.appendingPathComponent("vulmet-engine.json")
        guard let data = try? Data(contentsOf: metaURL),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        json["wine_subdir"] = "engine"
        if hasFrameworks {
            json["frameworks_subdir"] = "frameworks"
        } else {
            json.removeValue(forKey: "frameworks_subdir")
        }
        if let updated = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? updated.write(to: metaURL, options: .atomic)
        }
    }
}
