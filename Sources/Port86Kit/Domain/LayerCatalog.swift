import Foundation

public enum ManagedLayerKind: String, CaseIterable, Sendable {
    case accelvk = "accelvk"
    case vkd3dProton = "vkd3d-proton"
    case dxvkUpstream = "dxvk-upstream"
    case d3dmetal = "d3dmetal"
    case dxvk = "dxvk"
    case dxmt = "dxmt"

    public var githubRepo: String {
        switch self {
        case .accelvk: return "Tesget512/AccelVK"
        case .vkd3dProton: return "HansKristian-Work/vkd3d-proton"
        case .dxvkUpstream: return "doitsujin/dxvk"
        case .d3dmetal: return "Tesget512/GPTK_For_x86"
        case .dxvk: return "Gcenx/DXVK-macOS"
        case .dxmt: return "3Shain/dxmt"
        }
    }

    public var storageFolderName: String {
        switch self {
        case .accelvk: return "AccelVK"
        case .vkd3dProton: return "vkd3d-proton"
        case .dxvkUpstream: return "DXVK-Upstream"
        case .d3dmetal: return "D3DMetal-x86"
        case .dxvk: return "dxvk"
        case .dxmt: return "dxmt"
        }
    }

    public var displayLabel: String {
        switch self {
        case .accelvk: return "AccelVK (RADV)"
        case .vkd3dProton: return "vkd3d-proton"
        case .dxvkUpstream: return "DXVK (Upstream)"
        case .d3dmetal: return "D3DMetal-x86"
        case .dxvk: return "DXVK-macOS"
        case .dxmt: return "DXMT"
        }
    }

    public var isLegacyMetalLayer: Bool {
        self == .dxvk || self == .dxmt
    }
}

public struct LayerReleaseAssetCandidate: Equatable, Sendable {
    public let name: String
    public let downloadURL: String
    public let size: UInt64

    public init(name: String, downloadURL: String, size: UInt64) {
        self.name = name
        self.downloadURL = downloadURL
        self.size = size
    }
}

public enum LayerCatalog {
    public static func defaultGraphicsBackend(
        hasAMDRDNA: Bool,
        accelVKInstalled: Bool,
        d3dMetalAvailable: Bool,
        isElectron: Bool = false
    ) -> GraphicsBackendKind {
        if isElectron {
            return .wine
        }
        if hasAMDRDNA && accelVKInstalled {
            return .accelvk
        }
        if d3dMetalAvailable {
            return .d3dmetal
        }
        return .wine
    }

    public static func matchesArchiveAsset(kind: ManagedLayerKind, assetName: String) -> Bool {
        let low = assetName.lowercased()
        if low.hasSuffix(".sha256") || low.hasSuffix(".sha256sum") || low.hasSuffix(".asc") || low.hasSuffix(".sig") {
            return false
        }
        switch kind {
        case .accelvk:
            return low.hasPrefix("accelvk-") && low.hasSuffix("-macos-x86_64.tar.gz")
        case .vkd3dProton:
            return low.hasPrefix("vkd3d-proton-") && low.hasSuffix(".tar.zst")
        case .dxvkUpstream:
            return low.hasPrefix("dxvk-")
                && !low.hasPrefix("dxvk-native-")
                && (low.hasSuffix(".tar.gz") || low.hasSuffix(".tar.xz"))
        case .d3dmetal:
            return low.hasPrefix("d3dmetal-x86-") && low.hasSuffix("-macos-x86_64.tar.gz")
        case .dxvk:
            return low.hasSuffix(".tar.gz") || low.hasSuffix(".tar.xz") || low.hasSuffix(".tgz")
        case .dxmt:
            return low.hasSuffix(".tar.gz") || low.hasSuffix(".tar.xz") || low.hasSuffix(".tgz")
        }
    }

    public static func findPrimaryAsset(
        kind: ManagedLayerKind,
        in assets: [LayerReleaseAssetCandidate]
    ) -> LayerReleaseAssetCandidate? {
        assets.first(where: { matchesArchiveAsset(kind: kind, assetName: $0.name) })
    }

    public static func findSha256Asset(
        for archiveName: String,
        in assets: [LayerReleaseAssetCandidate]
    ) -> LayerReleaseAssetCandidate? {
        let targetExact = "\(archiveName).sha256".lowercased()
        if let exact = assets.first(where: { $0.name.lowercased() == targetExact }) {
            return exact
        }
        let targetSum = "\(archiveName).sha256sum".lowercased()
        if let exact = assets.first(where: { $0.name.lowercased() == targetSum }) {
            return exact
        }
        return assets.first(where: {
            let low = $0.name.lowercased()
            return low == "sha256sums" || low == "sha256sums.txt" || low.hasSuffix(".sha256")
        })
    }

    public static func parseSha256(
        from text: String,
        expectedFilename: String? = nil
    ) -> String? {
        let targetBase = expectedFilename.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() }
        var firstHex: String? = nil
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard let candidate = parts.first else { continue }
            let hex = String(candidate).lowercased()
            guard hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                continue
            }
            if firstHex == nil { firstHex = hex }
            if let targetBase, parts.count >= 2 {
                let rawFile = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
                let fileBase = URL(fileURLWithPath: rawFile).lastPathComponent.lowercased()
                if fileBase == targetBase {
                    return hex
                }
            }
        }
        return firstHex
    }
}
