import Foundation
import VulmetKit

enum GraphicsBackend: String, Codable, CaseIterable, Identifiable {
    case accelvk
    case nvidiaNVK = "nvidia-nvk"
    case d3dmetal
    case dxvk
    case dxmt
    case wineNative = "wine"

    var id: String { rawValue }

    var requiresExternalLayer: Bool {
        self == .accelvk || self == .nvidiaNVK || self == .dxvk || self == .dxmt
    }

    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .accelvk: return "AccelVK (RADV)"
        case .nvidiaNVK: return "NVIDIA NVK (Beta)"
        case .d3dmetal: return "D3DMetal-x86"
        case .dxvk: return "DXVK-macOS"
        case .dxmt: return "DXMT"
        case .wineNative: return l10n.t("Wine 原生渲染", "WineD3D")
        }
    }

    @MainActor
    func shortDescription(_ l10n: L10n) -> String {
        switch self {
        case .accelvk:
            return l10n.t("AMD RDNA 推荐 · DX10/11/12 → Vulkan 1.4 (RADV + vkd3d-proton / DXVK)", "AMD RDNA Recommended · DX10/11/12 → Vulkan 1.4 (RADV + vkd3d-proton / DXVK)")
        case .nvidiaNVK:
            return l10n.t("NVIDIA 独显（Beta / 实验性）· 经 /Library/GPUBundles/nvmtl/wine 原生 NVK 直通（DX11/12 + 可选 DLSS）", "NVIDIA GPU (Beta / Experimental) · Native NVK via /Library/GPUBundles/nvmtl/wine (DX11/12 + optional DLSS)")
        case .d3dmetal:
            return l10n.t("主力 · DX10/11/12 → Metal 3", "Primary · DX10/11/12 → Metal 3")
        case .dxvk:
            return l10n.t("DX10/11 → Vulkan → MoltenVK（自动关闭 Argument Buffers）", "DX10/11 → Vulkan → MoltenVK (Argument Buffers off)")
        case .dxmt:
            return l10n.t("实验性 Intel Mac · DX10/11 → 原生 Metal", "Experimental Intel · DX10/11 → Native Metal")
        case .wineNative:
            return l10n.t("WineD3D · 2D 软件 / 视觉小说 / Electron 兜底", "WineD3D · 2D Apps / Visual Novel / Electron Fallback")
        }
    }
}


struct GcenxReleaseAsset: Codable, Identifiable, Equatable {
    let name: String
    let browserDownloadUrl: String
    let size: UInt64

    var id: String { browserDownloadUrl }

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadUrl = "browser_download_url"
        case size
    }
}

struct GcenxRelease: Codable, Identifiable, Equatable {
    let tagName: String
    let name: String
    let prerelease: Bool
    let publishedAt: String?
    let assets: [GcenxReleaseAsset]

    var id: String { tagName }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case prerelease
        case publishedAt = "published_at"
        case assets
    }
}

struct GraphicsLayerStatus: Codable, Identifiable, Equatable {
    let kind: String
    let label: String
    let repo: String?
    let path: String?
    let installed: Bool
    let builtin: Bool
    let version: String?
    let installedAt: Int?
    let sourceUrl: String?
    let hasI386: Bool
    let errors: [String]

    var id: String { kind }

    enum CodingKeys: String, CodingKey {
        case kind, label, repo, path, installed, builtin, version, errors
        case installedAt = "installed_at"
        case sourceUrl = "source_url"
        case hasI386 = "has_i386"
    }

    init(
        kind: String,
        label: String,
        repo: String?,
        path: String?,
        installed: Bool,
        builtin: Bool,
        version: String?,
        installedAt: Int? = nil,
        sourceUrl: String? = nil,
        hasI386: Bool = false,
        errors: [String] = []
    ) {
        self.kind = kind
        self.label = label
        self.repo = repo
        self.path = path
        self.installed = installed
        self.builtin = builtin
        self.version = version
        self.installedAt = installedAt
        self.sourceUrl = sourceUrl
        self.hasI386 = hasI386
        self.errors = errors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? kind
        repo = try c.decodeIfPresent(String.self, forKey: .repo)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        builtin = try c.decodeIfPresent(Bool.self, forKey: .builtin) ?? false
        version = try c.decodeIfPresent(String.self, forKey: .version)
        installedAt = try c.decodeIfPresent(Int.self, forKey: .installedAt)
        sourceUrl = try c.decodeIfPresent(String.self, forKey: .sourceUrl)
        hasI386 = try c.decodeIfPresent(Bool.self, forKey: .hasI386) ?? false
        errors = try c.decodeIfPresent([String].self, forKey: .errors) ?? []
    }
}

struct GraphicsLayersListResponse: Codable {
    let layersDir: String
    let layers: [GraphicsLayerStatus]

    enum CodingKeys: String, CodingKey {
        case layersDir = "layers_dir"
        case layers
    }
}

func formatByteCount(_ bytes: UInt64) -> String {
    let fmt = ByteCountFormatter()
    fmt.countStyle = .binary
    return fmt.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))))
}

extension HUDDisplayMode {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .off: return l10n.t("关闭", "Off")
        case .compact: return l10n.t("精简 (FPS + 帧时间)", "Compact (FPS + Frame Time)")
        case .detailed: return l10n.t("详细 (含曲线与统计)", "Detailed (Graphs & Stats)")
        }
    }

    @MainActor
    func shortTitle(_ l10n: L10n) -> String {
        switch self {
        case .off: return l10n.t("关闭", "Off")
        case .compact: return l10n.t("精简", "Compact")
        case .detailed: return l10n.t("详细", "Detailed")
        }
    }
}

extension HUDCorner {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .topLeft: return l10n.t("左上角", "Top Left")
        case .topRight: return l10n.t("右上角", "Top Right")
        case .bottomRight: return l10n.t("右下角", "Bottom Right")
        case .bottomLeft: return l10n.t("左下角", "Bottom Left")
        }
    }
}

extension HUDOverride {
    @MainActor
    func title(_ l10n: L10n) -> String {
        switch self {
        case .inherit: return l10n.t("跟随全局", "Follow Global")
        case .off: return l10n.t("关闭", "Off")
        case .mangoMinimal: return l10n.t("MangoHud · 极简 FPS", "MangoHud · Minimal FPS")
        case .mangoHorizontal: return l10n.t("MangoHud · 横向顶栏", "MangoHud · Top Bar")
        case .mangoDetailed: return l10n.t("MangoHud · 详细监控卡片", "MangoHud · Detailed Card")
        case .mangoCustom: return l10n.t("MangoHud · 使用全局样式", "MangoHud · Global Style")
        case .compact: return l10n.t("Mesa · 精简", "Mesa · Compact")
        case .detailed: return l10n.t("Mesa · 详细", "Mesa · Detailed")
        }
    }
}

extension SteamUIScaleMode {
    @MainActor
    func title(_ l10n: L10n) -> String {
        l10n.t(localizedLabelZH, localizedLabelEN)
    }
}
