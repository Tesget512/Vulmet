import Foundation

public enum ManagedLayerKind: String, CaseIterable, Sendable {
    case accelvk = "accelvk"
    case nvidiaNVK = "nvidia-nvk"
    case vkd3dProton = "vkd3d-proton"
    case dxvkUpstream = "dxvk-upstream"
    case d3dmetal = "d3dmetal"
    case dxvk = "dxvk"
    case dxmt = "dxmt"

    public var githubRepo: String {
        switch self {
        case .accelvk: return "Tesget512/AccelVK"
        case .nvidiaNVK: return "HighDelay/nvidia-macos-driver-nvk"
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
        case .nvidiaNVK: return "NVIDIA-NVK"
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
        case .nvidiaNVK: return "NVIDIA NVK (Beta)"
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
    /// Recommended AccelVK release aligned with Vulmet v0.3.0 (includes VK_LAYER_MESA_overlay HUD).
    public static let recommendedAccelVKVersion = "v0.2.2"
    public static let recommendedAccelVKArchiveName = "AccelVK-v0.2.2-macos-x86_64.tar.gz"
    public static let recommendedAccelVKArchiveSHA256 = "c18ffb9d4bb482cfbdedd1e3980705a7686655a6c8afe96f7d7c57bb73450239"
    public static let recommendedAccelVKDownloadURL = "https://github.com/Tesget512/AccelVK/releases/download/v0.2.2/AccelVK-v0.2.2-macos-x86_64.tar.gz"

    public static func defaultGraphicsBackend(
        hasAMDRDNA: Bool,
        accelVKInstalled: Bool,
        d3dMetalAvailable: Bool,
        isElectron: Bool = false,
        hasNVIDIAGPU: Bool = false,
        nvidiaNVKReady: Bool = false,
        preferredDiscreteVendor: String? = nil
    ) -> GraphicsBackendKind {
        _ = isElectron
        let normalizedVendor = preferredDiscreteVendor?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        // Multi-GPU machines: honor the active discrete GPU vendor when its backend is ready.
        if normalizedVendor == "0x10de" && hasNVIDIAGPU && nvidiaNVKReady {
            return .nvidiaNVK
        }
        if normalizedVendor == "0x1002" && hasAMDRDNA && accelVKInstalled {
            return .accelvk
        }

        // Standard priority: AMD RDNA + AccelVK (100% preserved from v0.4.4), then NVIDIA + NVK.
        if hasAMDRDNA && accelVKInstalled {
            return .accelvk
        }
        if hasNVIDIAGPU && nvidiaNVKReady {
            return .nvidiaNVK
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
        case .nvidiaNVK:
            // Strictly match ONLY the standalone user-space Wine/NVK provider archive (~13.6 MB).
            // Never match the full kernel driver kext package (`nvidia-macos-driver-*.tar.gz`).
            return low.hasPrefix("wine-nvk-provider-") && low.hasSuffix(".tar.gz")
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
        let trimmedExpected = expectedFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetBase: String? = (trimmedExpected?.isEmpty == false)
            ? URL(fileURLWithPath: trimmedExpected!.replacingOccurrences(of: "\\", with: "/")).lastPathComponent.lowercased()
            : nil

        struct ParsedLine {
            let hex: String
            let filenameBase: String?
        }

        var validLines: [ParsedLine] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let firstTokenEnd = line.firstIndex(where: { $0.isWhitespace }) ?? line.endIndex
            let hex = String(line[..<firstTokenEnd]).lowercased()
            guard hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                continue
            }

            let remainder = line[firstTokenEnd...].trimmingCharacters(in: .whitespaces)
            let filenameBase: String?
            if remainder.isEmpty {
                filenameBase = nil
            } else {
                var rawFile = remainder
                if rawFile.hasPrefix("*") {
                    rawFile.removeFirst()
                }
                let normalized = rawFile.replacingOccurrences(of: "\\", with: "/")
                let base = URL(fileURLWithPath: normalized).lastPathComponent.lowercased()
                filenameBase = base.isEmpty ? nil : base
            }

            if let targetBase, let filenameBase {
                if filenameBase == targetBase {
                    return hex
                }
            }
            validLines.append(ParsedLine(hex: hex, filenameBase: filenameBase))
        }

        if targetBase != nil {
            // Only accept a bare hash (no filename column at all) when the file contains
            // a single unambiguous 64-hex hash line. Never fall back to another file's hash.
            if validLines.count == 1, validLines[0].filenameBase == nil {
                return validLines[0].hex
            }
            return nil
        }
        return validLines.first?.hex
    }
}
