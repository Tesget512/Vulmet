import Foundation

public struct LibraryItemDefaultOptions: Equatable, Sendable {
    public let extendedHUD: Bool
    public let dxrRaytracing: Bool
    public let mtlDebugLayer: Bool
    public let amdGPUErrors: Bool
    public let profile: Bool

    public static let standard = LibraryItemDefaultOptions(
        extendedHUD: false,
        dxrRaytracing: false,
        mtlDebugLayer: false,
        amdGPUErrors: false,
        profile: false
    )
}

public struct ContainerFontInventory: Equatable, Sendable {
    public let mode: String
    public let smooth: String
    public let builtinFiles: [String]
    public let customFiles: [String]

    public init(
        mode: String,
        smooth: String,
        builtinFiles: [String],
        customFiles: [String]
    ) {
        self.mode = mode
        self.smooth = smooth
        self.builtinFiles = builtinFiles
        self.customFiles = customFiles
    }

    public var usesOpenSourceCJK: Bool {
        (mode == "noto" || mode == "standard-cjk" || mode == "lxgw") && !builtinFiles.isEmpty
    }

    public var usesStandardMultiStyleCJK: Bool {
        (mode == "noto" || mode == "standard-cjk") && !builtinFiles.isEmpty
    }

    public var usesLXGWSingleCJK: Bool {
        mode == "lxgw" && !builtinFiles.isEmpty
    }

    public var usesGalgameCNOverride: Bool {
        mode == "galgame-cn" && !builtinFiles.isEmpty
    }

    public var usesWindowsNativeFonts: Bool {
        mode == "reset" || mode == "windows-native"
    }

    public var installedRoles: Set<CJKFontRole> {
        let lower = Set(builtinFiles.map { $0.lowercased() })
        var roles = Set<CJKFontRole>()
        for asset in FontCatalog.managedCJKAssets where lower.contains(asset.filename.lowercased()) {
            roles.insert(asset.role)
        }
        return roles
    }

    public var builtinCount: Int {
        builtinFiles.count
    }

    public var customCount: Int {
        customFiles.count
    }
}

public enum HostExecutionMode: Equatable, Sendable {
    case native
    case translated

    public init(procTranslated: Int) {
        self = procTranslated == 1 ? .translated : .native
    }
}
