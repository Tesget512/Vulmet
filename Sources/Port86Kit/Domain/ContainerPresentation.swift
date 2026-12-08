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
        for asset in FontCatalog.managedCJKAssets {
            let hasAsset = asset.weightEntries.contains { weight in
                lower.contains(weight.filename.lowercased())
                    || lower.contains(weight.ttcFilename.lowercased())
            }
            if hasAsset {
                roles.insert(asset.role)
            }
        }
        return roles
    }

    public var builtinCount: Int {
        builtinFiles.count
    }

    public var customCount: Int {
        customFiles.count
    }

    public var sortedAllInstalledFonts: [String] {
        Array(Set(builtinFiles + customFiles)).sorted()
    }
}

/// Lightweight pure geometry input for `ContainerFlowLayoutPlanner`.
public struct FlowItemSize: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = max(0, width)
        self.height = max(0, height)
    }
}

public struct FlowItemPlacement: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct ContainerFlowLayoutResult: Equatable, Sendable {
    public let totalWidth: Double
    public let totalHeight: Double
    public let placements: [FlowItemPlacement]

    public init(totalWidth: Double, totalHeight: Double, placements: [FlowItemPlacement]) {
        self.totalWidth = totalWidth
        self.totalHeight = totalHeight
        self.placements = placements
    }
}

/// Pure wrapping flow layout solver so SwiftUI `ContainerFlowLayout` measures each subview once
/// in its layout cache and reuses cached sizes across `sizeThatFits` and `placeSubviews`.
public enum ContainerFlowLayoutPlanner {
    public static func layout(
        itemSizes: [FlowItemSize],
        maxWidth: Double?,
        horizontalSpacing: Double,
        verticalSpacing: Double
    ) -> ContainerFlowLayoutResult {
        guard !itemSizes.isEmpty else {
            return ContainerFlowLayoutResult(
                totalWidth: maxWidth ?? 0,
                totalHeight: 0,
                placements: []
            )
        }

        let limit = maxWidth ?? Double.infinity
        var currentX: Double = 0
        var currentY: Double = 0
        var rowHeight: Double = 0
        var measuredWidth: Double = 0
        var placements: [FlowItemPlacement] = []
        placements.reserveCapacity(itemSizes.count)

        for size in itemSizes {
            if currentX > 0 && currentX + size.width > limit {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            placements.append(
                FlowItemPlacement(x: currentX, y: currentY, width: size.width, height: size.height)
            )
            measuredWidth = max(measuredWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return ContainerFlowLayoutResult(
            totalWidth: maxWidth ?? measuredWidth,
            totalHeight: currentY + rowHeight,
            placements: placements
        )
    }
}

public enum HostExecutionMode: Equatable, Sendable {
    case native
    case translated

    public init(procTranslated: Int) {
        self = procTranslated == 1 ? .translated : .native
    }
}
