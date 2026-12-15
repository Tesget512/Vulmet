import Foundation

/// Resolves the same managed layer for the app and its companion CLI. An import
/// never writes into the signed bundle and survives replacement of Vulmet.app.
public struct MangoHUDComponent: Sendable {
    public static let layerName = "VK_LAYER_MANGOHUD_overlay_x86_64"
    private static let manifestName = "MangoHud.x86_64.json"
    private static let libraryName = "libMangoHud.dylib"

    public struct Status: Encodable, Equatable, Sendable {
        public let source: String
        public let directory: String?
        public let bundledDirectory: String?
        public let invalidOverride: Bool
    }

    private let bundled: URL
    private let overrideDirectory: URL

    public init() {
        // The CLI is a sibling of CFBundleExecutable. Derive Resources from
        // the actual binary, not the working directory or a shell's argv[0].
        let executable = Bundle.main.executableURL?.resolvingSymlinksInPath()
        let contents = executable?.deletingLastPathComponent().deletingLastPathComponent()
        let resources: URL
        if let contents, contents.lastPathComponent == "Contents" {
            resources = contents.appendingPathComponent("Resources", isDirectory: true)
        } else {
            resources = URL(fileURLWithPath: "/Applications/Vulmet.app/Contents/Resources", isDirectory: true)
        }
        self.init(resourcesDirectory: resources, supportDirectory: VulmetPaths.supportDirectory())
    }

    init(resourcesDirectory: URL, supportDirectory: URL) {
        bundled = resourcesDirectory.appendingPathComponent("layers/mangohud/explicit_layer.d", isDirectory: true)
        overrideDirectory = supportDirectory.appendingPathComponent("Layers/MangoHud/override/explicit_layer.d", isDirectory: true)
    }

    public func status() -> Status {
        let builtIn = Self.validDirectory(bundled)
        let custom = Self.validDirectory(overrideDirectory)
        return Status(
            source: custom != nil ? "override" : (builtIn != nil ? "bundled" : "missing"),
            directory: custom ?? builtIn,
            bundledDirectory: builtIn,
            invalidOverride: custom == nil && FileManager.default.fileExists(atPath: overrideDirectory.path)
        )
    }

    /// Only copy the two known files: the loader discovers every JSON document
    /// in the search directory. Preserve any signature supplied by the publisher.
    public func install(from url: URL) throws {
        let fm = FileManager.default
        let nested = url.appendingPathComponent("explicit_layer.d", isDirectory: true)
        let source = fm.fileExists(atPath: nested.path) ? nested : url
        try Self.validate(source)

        // A same-volume replacement keeps a partial copy or failed re-import
        // from invalidating the currently selected layer.
        let parent = overrideDirectory.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer {
            if fm.fileExists(atPath: staging.path) {
                do { try fm.removeItem(at: staging) }
                catch { NSLog("MangoHud: unable to clean up %@: %@", staging.path, error.localizedDescription) }
            }
        }
        for file in [Self.manifestName, Self.libraryName] {
            try fm.copyItem(at: source.appendingPathComponent(file), to: staging.appendingPathComponent(file))
        }
        try Self.validate(staging)
        if fm.fileExists(atPath: overrideDirectory.path) {
            _ = try fm.replaceItemAt(overrideDirectory, withItemAt: staging, options: .usingNewMetadataOnly)
        } else {
            try fm.moveItem(at: staging, to: overrideDirectory)
        }
    }

    /// Remove only Vulmet's copy, never the selected source or another layer.
    public func restore() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: overrideDirectory.path) {
            try fm.removeItem(at: overrideDirectory)
        }
    }

    private static func validDirectory(_ url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            try validate(url)
            return url.path
        } catch {
            NSLog("MangoHud: ignoring invalid component at %@: %@", url.path, error.localizedDescription)
            return nil
        }
    }

    private struct Manifest: Decodable {
        struct Layer: Decodable {
            let name: String
            let libraryPath: String

            // Accept only the loader's exact key, not a camelCase alias.
            enum CodingKeys: String, CodingKey {
                case name
                case libraryPath = "library_path"
            }
        }
        let layer: Layer
    }

    private static func validate(_ directory: URL) throws {
        // Reject paths the colon-separated Vulkan search list cannot represent.
        // Check regular files rather than following links outside the package.
        guard directory.isFileURL, !directory.path.contains(":") else {
            throw CocoaError(.fileReadInvalidFileName, userInfo: [NSURLErrorKey: directory])
        }
        let fm = FileManager.default
        for file in [manifestName, libraryName] {
            let url = directory.appendingPathComponent(file)
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.intValue > 0,
                  fm.isReadableFile(atPath: url.path) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
            }
        }
        let manifest = directory.appendingPathComponent(manifestName)
        let layer = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest)).layer
        // A bare filename may resolve through the platform library search path.
        guard layer.name == layerName, layer.libraryPath == "./\(libraryName)" else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: manifest])
        }
    }
}
