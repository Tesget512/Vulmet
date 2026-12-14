import CryptoKit
import CVulkanProbe
import Foundation

// MARK: - FSR 4 Configuration & Capability Models (All Mesa RADV GPUs, Zero Hardcoded device_id)

public enum FSR4Mode: String, Codable, CaseIterable, Sendable {
    case auto
    case native
    case optiscaler
    case off
}

public enum FSR4Model: String, Codable, CaseIterable, Sendable {
    case auto
    case fp8
    case int8
    case int8Lite = "int8_lite"
    case int8Rdna2 = "int8_rdna2"

    public var optiScalerForceInt8Value: Int {
        switch self {
        case .fp8: return 0
        case .int8: return 1
        case .int8Rdna2: return 2
        case .int8Lite: return 3
        case .auto: return 0
        }
    }

    public var expectedWatermarkTag: String {
        switch self {
        case .fp8: return "FSR4"
        case .int8: return "FSR4-i8"
        case .int8Rdna2: return "FSR4-i8-2"
        case .int8Lite: return "FSR4-i8-L"
        case .auto: return "FSR4"
        }
    }
}

public enum FSR4MLFGMode: String, Codable, CaseIterable, Sendable {
    case auto
    case on
    case off
}

public enum OptiScalerInputMode: String, Codable, CaseIterable, Sendable {
    case auto
    case dlss
    case xess
    case fsr
}

public enum OptiScalerDxgiSpoofMode: String, Codable, CaseIterable, Sendable {
    case auto
    case on
    case off

    public static func parse(_ raw: String) -> OptiScalerDxgiSpoofMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto": return .auto
        case "on", "true", "1", "yes": return .on
        case "off", "false", "0", "no": return .off
        default: return nil
        }
    }
}

public enum OptiScalerProxyDLL: String, Codable, CaseIterable, Sendable {
    case dxgi = "dxgi.dll"
    case winmm = "winmm.dll"
    case version = "version.dll"
    case dbghelp = "dbghelp.dll"

    public var overrideStem: String {
        rawValue.replacingOccurrences(of: ".dll", with: "")
    }

    public static func parse(_ raw: String) -> OptiScalerProxyDLL? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "dxgi", "dxgi.dll": return .dxgi
        case "winmm", "winmm.dll": return .winmm
        case "version", "version.dll": return .version
        case "dbghelp", "dbghelp.dll": return .dbghelp
        default: return nil
        }
    }
}

public struct FSR4Config: Codable, Equatable, Sendable {
    public var mode: FSR4Mode
    public var model: FSR4Model
    public var mlfg: FSR4MLFGMode
    public var watermark: Bool
    public var optiScalerInput: OptiScalerInputMode
    public var optiScalerProxy: OptiScalerProxyDLL
    public var optiScalerOverlayMenu: Bool
    public var optiScalerDxgiSpoof: OptiScalerDxgiSpoofMode
    public var customAmdxcffx64Path: String?
    public var allowIGPU: Bool

    public init(
        mode: FSR4Mode = .auto,
        model: FSR4Model = .auto,
        mlfg: FSR4MLFGMode = .auto,
        watermark: Bool = false,
        optiScalerInput: OptiScalerInputMode = .auto,
        optiScalerProxy: OptiScalerProxyDLL = .dxgi,
        optiScalerOverlayMenu: Bool = false,
        optiScalerDxgiSpoof: OptiScalerDxgiSpoofMode = .auto,
        customAmdxcffx64Path: String? = nil,
        allowIGPU: Bool = false
    ) {
        self.mode = mode
        self.model = model
        self.mlfg = mlfg
        self.watermark = watermark
        self.optiScalerInput = optiScalerInput
        self.optiScalerProxy = optiScalerProxy
        self.optiScalerOverlayMenu = optiScalerOverlayMenu
        self.optiScalerDxgiSpoof = optiScalerDxgiSpoof
        self.customAmdxcffx64Path = customAmdxcffx64Path
        self.allowIGPU = allowIGPU
    }

    enum CodingKeys: String, CodingKey {
        case mode, model, mlfg, watermark
        case optiScalerInput, optiScalerProxy
        case optiScalerOverlayMenu, optiScalerDxgiSpoof
        case customAmdxcffx64Path, allowIGPU
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(FSR4Mode.self, forKey: .mode) ?? .auto
        model = try c.decodeIfPresent(FSR4Model.self, forKey: .model) ?? .auto
        mlfg = try c.decodeIfPresent(FSR4MLFGMode.self, forKey: .mlfg) ?? .auto
        watermark = try c.decodeIfPresent(Bool.self, forKey: .watermark) ?? false
        optiScalerInput = try c.decodeIfPresent(OptiScalerInputMode.self, forKey: .optiScalerInput) ?? .auto
        optiScalerProxy = try c.decodeIfPresent(OptiScalerProxyDLL.self, forKey: .optiScalerProxy) ?? .dxgi
        optiScalerOverlayMenu = try c.decodeIfPresent(Bool.self, forKey: .optiScalerOverlayMenu) ?? false
        optiScalerDxgiSpoof = try c.decodeIfPresent(OptiScalerDxgiSpoofMode.self, forKey: .optiScalerDxgiSpoof) ?? .auto
        customAmdxcffx64Path = try c.decodeIfPresent(String.self, forKey: .customAmdxcffx64Path)
        allowIGPU = try c.decodeIfPresent(Bool.self, forKey: .allowIGPU) ?? false
    }

    public static let defaultEnabled = FSR4Config(mode: .auto, model: .auto, mlfg: .auto, watermark: false)
    public static let disabled = FSR4Config(mode: .off)

    public func merged(over base: FSR4Config) -> FSR4Config {
        FSR4Config(
            mode: mode,
            model: model == .auto ? base.model : model,
            mlfg: mlfg == .auto ? base.mlfg : mlfg,
            watermark: watermark || base.watermark,
            optiScalerInput: optiScalerInput == .auto ? base.optiScalerInput : optiScalerInput,
            optiScalerProxy: optiScalerProxy,
            optiScalerOverlayMenu: optiScalerOverlayMenu || base.optiScalerOverlayMenu,
            optiScalerDxgiSpoof: optiScalerDxgiSpoof == .auto ? base.optiScalerDxgiSpoof : optiScalerDxgiSpoof,
            customAmdxcffx64Path: customAmdxcffx64Path ?? base.customAmdxcffx64Path,
            allowIGPU: allowIGPU || base.allowIGPU
        )
    }
}

/// Shared persistence for global default FSR 4 / OptiScaler configuration (used by both GUI & vulmet-cli).
public enum FSR4GlobalConfigStore {
    public static func load(from defaults: UserDefaults = .standard) -> FSR4Config {
        guard let data = defaults.data(forKey: VulmetDefaults.Keys.fsr4GlobalConfig),
              let decoded = try? JSONDecoder().decode(FSR4Config.self, from: data) else {
            return .defaultEnabled
        }
        return decoded
    }

    public static func save(_ config: FSR4Config, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: VulmetDefaults.Keys.fsr4GlobalConfig)
        }
    }
}

public enum FSR4CapabilityTier: String, Codable, Equatable, Sendable {
    case tier4FP8 = "tier4_fp8"
    case tier3INT8 = "tier3_int8"
    case tier2INT8RDNA2 = "tier2_int8_rdna2"
    case tier0Unsupported = "tier0_unsupported"

    public var isSupported: Bool {
        self != .tier0Unsupported
    }
}

public struct VulkanFSR4Capabilities: Codable, Equatable, Sendable {
    public let vendorID: UInt32
    public let deviceID: UInt32
    public let deviceType: UInt32 // 1 = integrated, 2 = discrete
    public let apiVersion: String
    public let driverID: UInt32
    public let deviceName: String
    public let driverName: String
    public let driverInfo: String
    public let totalDeviceExtensions: UInt32
    public let minSubgroupSize: UInt32
    public let maxSubgroupSize: UInt32
    public let hasFragmentShadingRate: Bool
    public let hasShaderIntegerDotProduct: Bool
    public let dot4x8SignedAccelerated: Bool
    public let dot4x8UnsignedAccelerated: Bool
    public let hasShaderFloat16: Bool
    public let hasShaderInt8: Bool
    public let has8BitStorage: Bool
    public let has16BitStorage: Bool
    public let hasCooperativeMatrix: Bool
    public let hasShaderFloat8: Bool
    public let hasShaderFloat8CooperativeMatrix: Bool

    public init(
        vendorID: UInt32,
        deviceID: UInt32 = 0,
        deviceType: UInt32 = 2,
        apiVersion: String = "1.4.0",
        driverID: UInt32 = 3,
        deviceName: String,
        driverName: String = "radv",
        driverInfo: String = "Mesa",
        totalDeviceExtensions: UInt32 = 0,
        minSubgroupSize: UInt32,
        maxSubgroupSize: UInt32,
        hasFragmentShadingRate: Bool,
        hasShaderIntegerDotProduct: Bool,
        dot4x8SignedAccelerated: Bool,
        dot4x8UnsignedAccelerated: Bool,
        hasShaderFloat16: Bool,
        hasShaderInt8: Bool,
        has8BitStorage: Bool,
        has16BitStorage: Bool,
        hasCooperativeMatrix: Bool,
        hasShaderFloat8: Bool,
        hasShaderFloat8CooperativeMatrix: Bool
    ) {
        self.vendorID = vendorID
        self.deviceID = deviceID
        self.deviceType = deviceType
        self.apiVersion = apiVersion
        self.driverID = driverID
        self.deviceName = deviceName
        self.driverName = driverName
        self.driverInfo = driverInfo
        self.totalDeviceExtensions = totalDeviceExtensions
        self.minSubgroupSize = minSubgroupSize
        self.maxSubgroupSize = maxSubgroupSize
        self.hasFragmentShadingRate = hasFragmentShadingRate
        self.hasShaderIntegerDotProduct = hasShaderIntegerDotProduct
        self.dot4x8SignedAccelerated = dot4x8SignedAccelerated
        self.dot4x8UnsignedAccelerated = dot4x8UnsignedAccelerated
        self.hasShaderFloat16 = hasShaderFloat16
        self.hasShaderInt8 = hasShaderInt8
        self.has8BitStorage = has8BitStorage
        self.has16BitStorage = has16BitStorage
        self.hasCooperativeMatrix = hasCooperativeMatrix
        self.hasShaderFloat8 = hasShaderFloat8
        self.hasShaderFloat8CooperativeMatrix = hasShaderFloat8CooperativeMatrix
    }

    public var isAMD: Bool { vendorID == 0x1002 }
    public var isDiscreteGPU: Bool { deviceType == 2 }
    public var isIntegratedGPU: Bool { deviceType == 1 }
}

public struct FSR4ProbeDecision: Codable, Equatable, Sendable {
    public let capabilities: VulkanFSR4Capabilities
    public let tier: FSR4CapabilityTier
    public let recommendedModel: FSR4Model?
    public let mlfgSupported: Bool
    public let shouldInjectByDefault: Bool
    public let reason: String

    public init(
        capabilities: VulkanFSR4Capabilities,
        tier: FSR4CapabilityTier,
        recommendedModel: FSR4Model?,
        mlfgSupported: Bool,
        shouldInjectByDefault: Bool,
        reason: String
    ) {
        self.capabilities = capabilities
        self.tier = tier
        self.recommendedModel = recommendedModel
        self.mlfgSupported = mlfgSupported
        self.shouldInjectByDefault = shouldInjectByDefault
        self.reason = reason
    }
}

public enum VulkanFSR4CapabilityProbe {
    /// Pure capability-driven 4-tier classifier across all AMD Mesa RADV GPUs.
    /// Deliberately NEVER inspects `deviceID` — only Vulkan extensions, features, and subgroup properties.
    public static func classify(_ caps: VulkanFSR4Capabilities, allowIGPU: Bool = false) -> FSR4ProbeDecision {
        guard caps.isAMD else {
            return FSR4ProbeDecision(
                capabilities: caps,
                tier: .tier0Unsupported,
                recommendedModel: nil,
                mlfgSupported: false,
                shouldInjectByDefault: false,
                reason: "Non-AMD Vulkan physical device (vendorID=0x\(String(caps.vendorID, radix: 16))); graceful fallback to native upscaler."
            )
        }

        // Tier 4: Native FP8 + Cooperative Matrix (RDNA 4 / GFX12 / GFX11.7+)
        if caps.hasShaderFloat8 && caps.hasShaderFloat8CooperativeMatrix && caps.hasCooperativeMatrix {
            return FSR4ProbeDecision(
                capabilities: caps,
                tier: .tier4FP8,
                recommendedModel: .fp8,
                mlfgSupported: true,
                shouldInjectByDefault: true,
                reason: "Native VK_EXT_shader_float8 + VK_KHR_cooperative_matrix detected (RDNA 4 / GFX12+ tier)."
            )
        }

        // Tier 3: Hardware WMMA Cooperative Matrix without native FP8 (RDNA 3 / RDNA 3.5 / GFX11+)
        if caps.hasCooperativeMatrix {
            let model: FSR4Model = caps.isIntegratedGPU ? .int8Lite : .int8
            return FSR4ProbeDecision(
                capabilities: caps,
                tier: .tier3INT8,
                recommendedModel: model,
                mlfgSupported: false,
                shouldInjectByDefault: !caps.isIntegratedGPU || allowIGPU,
                reason: "VK_KHR_cooperative_matrix without native FP8 detected (RDNA 3 / GFX11 tier -> \(model.rawValue))."
            )
        }

        // Tier 2: RDNA 2 (GFX10.3+) — MUST require VK_KHR_fragment_shading_rate (strictly GFX10.3+ in RADV)
        // PLUS hardware DP4A (4x8-bit signed & unsigned) + FP16/INT8 + 8/16-bit storage + Wave32.
        // This cleanly prevents misclassifying Vega 20 (DP4A but Wave64-only, no VRS) and
        // RDNA 1 Navi 12/14 (DP4A + Wave32, but no VRS) without hardcoding any PCI device_id!
        let hasRDNA2Math = caps.hasShaderIntegerDotProduct
            && caps.dot4x8SignedAccelerated
            && caps.dot4x8UnsignedAccelerated
            && caps.hasShaderFloat16
            && caps.hasShaderInt8
            && caps.has8BitStorage
            && caps.has16BitStorage
            && caps.minSubgroupSize == 32

        if caps.hasFragmentShadingRate && hasRDNA2Math {
            let allowDefault = !caps.isIntegratedGPU || allowIGPU
            return FSR4ProbeDecision(
                capabilities: caps,
                tier: .tier2INT8RDNA2,
                recommendedModel: .int8Rdna2,
                mlfgSupported: false,
                shouldInjectByDefault: allowDefault,
                reason: allowDefault
                    ? "VK_KHR_fragment_shading_rate + hardware DP4A (4x8-bit) + FP16/INT8 + Wave32 detected (RDNA 2 tier -> int8_rdna2, FSR 3.1 FG retained)."
                    : "Integrated RDNA 2 GPU detected; enable allowIGPU to opt into int8_rdna2."
            )
        }

        // Tier 0: Polaris (GFX8), Vega 10/20 (GFX9), RDNA 1 (Navi 10/12/14 GFX10.1), or missing requirements.
        var missing: [String] = []
        if !caps.hasFragmentShadingRate { missing.append("VK_KHR_fragment_shading_rate(GFX10.3+)") }
        if !caps.dot4x8SignedAccelerated || !caps.dot4x8UnsignedAccelerated { missing.append("DP4A(4x8-bit)") }
        if !caps.hasShaderFloat16 { missing.append("shaderFloat16") }
        if !caps.hasShaderInt8 { missing.append("shaderInt8") }
        if caps.minSubgroupSize != 32 { missing.append("Wave32(minSubgroupSize=32, got \(caps.minSubgroupSize))") }
        return FSR4ProbeDecision(
            capabilities: caps,
            tier: .tier0Unsupported,
            recommendedModel: nil,
            mlfgSupported: false,
            shouldInjectByDefault: false,
            reason: "GPU lacks required FSR 4 capability set (\(missing.joined(separator: ", "))); skipping injection for zero-crash FSR 3.1 fallback."
        )
    }

    public static func probe(accelVKDir: String, allowIGPU: Bool = false) throws -> FSR4ProbeDecision {
        let dir = URL(fileURLWithPath: accelVKDir, isDirectory: true)
        let loader = dir.appendingPathComponent("libvulkan.1.dylib").path
        let icd = dir.appendingPathComponent("accelvk_icd.json").path
        guard FileManager.default.fileExists(atPath: loader) else {
            throw NSError(domain: "VulmetFSR4Probe", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "AccelVK loader not found: \(loader)"
            ])
        }
        guard FileManager.default.fileExists(atPath: icd) else {
            throw NSError(domain: "VulmetFSR4Probe", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "AccelVK ICD manifest not found: \(icd)"
            ])
        }

        var raw = VulmetVulkanFSR4CapsC()
        vulmet_probe_vulkan_fsr4_caps(loader, icd, &raw)

        guard raw.ok != 0 else {
            let err = withUnsafePointer(to: raw.errorMessage) {
                $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
            }
            throw NSError(domain: "VulmetFSR4Probe", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Vulkan capability probe failed: \(err)"
            ])
        }

        func cstr256<T>(_ tuple: T) -> String {
            var copy = tuple
            return withUnsafePointer(to: &copy) {
                $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
            }
        }

        let maj = (raw.apiVersion >> 22) & 0x7F
        let min = (raw.apiVersion >> 12) & 0x3FF
        let pat = raw.apiVersion & 0xFFF

        let caps = VulkanFSR4Capabilities(
            vendorID: raw.vendorID,
            deviceID: raw.deviceID,
            deviceType: raw.deviceType,
            apiVersion: "\(maj).\(min).\(pat)",
            driverID: raw.driverID,
            deviceName: cstr256(raw.deviceName),
            driverName: cstr256(raw.driverName),
            driverInfo: cstr256(raw.driverInfo),
            totalDeviceExtensions: raw.totalDeviceExtensions,
            minSubgroupSize: raw.minSubgroupSize,
            maxSubgroupSize: raw.maxSubgroupSize,
            hasFragmentShadingRate: raw.hasFragmentShadingRate != 0,
            hasShaderIntegerDotProduct: raw.hasShaderIntegerDotProduct != 0,
            dot4x8SignedAccelerated: raw.dot4x8SignedAccelerated != 0,
            dot4x8UnsignedAccelerated: raw.dot4x8UnsignedAccelerated != 0,
            hasShaderFloat16: raw.shaderFloat16 != 0,
            hasShaderInt8: raw.shaderInt8 != 0,
            has8BitStorage: raw.has8BitStorage != 0,
            has16BitStorage: raw.has16BitStorage != 0,
            hasCooperativeMatrix: raw.hasCooperativeMatrix != 0 && raw.cooperativeMatrixFeature != 0,
            hasShaderFloat8: raw.hasShaderFloat8 != 0 && raw.shaderFloat8Feature != 0,
            hasShaderFloat8CooperativeMatrix: raw.hasShaderFloat8 != 0 && raw.shaderFloat8CoopMatFeature != 0
        )
        return classify(caps, allowIGPU: allowIGPU)
    }
}

// MARK: - Game Directory Upscaler Sniffing & Dual-Mode Selection

public enum GameUpscalerKind: String, Codable, Equatable, Sendable {
    case modularFSR31 = "modular_fsr31"
    case dlssOrXeSSOrStaticFSR = "dlss_xess_or_static_fsr"
    case unknown
}

public enum FSR4EffectiveMode: String, Codable, Equatable, Sendable {
    case native
    case optiscaler
    case disabled
}

public struct GameUpscalerProfile: Codable, Equatable, Sendable {
    public let gameRootDir: String
    public let binaryDir: String
    public let kind: GameUpscalerKind
    public let detectedModularFFXDLLs: [String]
    public let detectedDLSSDLLs: [String]
    public let detectedXeSSDLLs: [String]
    public let detectedLegacyFSRDLLs: [String]
    public let isUnrealEngineLayout: Bool

    public init(
        gameRootDir: String,
        binaryDir: String,
        kind: GameUpscalerKind,
        detectedModularFFXDLLs: [String],
        detectedDLSSDLLs: [String],
        detectedXeSSDLLs: [String],
        detectedLegacyFSRDLLs: [String],
        isUnrealEngineLayout: Bool
    ) {
        self.gameRootDir = gameRootDir
        self.binaryDir = binaryDir
        self.kind = kind
        self.detectedModularFFXDLLs = detectedModularFFXDLLs
        self.detectedDLSSDLLs = detectedDLSSDLLs
        self.detectedXeSSDLLs = detectedXeSSDLLs
        self.detectedLegacyFSRDLLs = detectedLegacyFSRDLLs
        self.isUnrealEngineLayout = isUnrealEngineLayout
    }
}

public enum GameUpscalerScanner {
    public static func scan(gameDir: String, exePath: String? = nil) -> GameUpscalerProfile {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: gameDir, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let binaryDirURL = resolveBinaryDirectory(gameRoot: rootURL, exePath: exePath)
        let isUE = fm.fileExists(atPath: rootURL.appendingPathComponent("Engine").path)
            || binaryDirURL.path.contains("/Binaries/Win64")

        var modularFFX: [String] = []
        var dlss: [String] = []
        var xess: [String] = []
        var legacyFSR: [String] = []

        if let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                let lower = name.lowercased()
                if lower == ".vulmet-optiscaler-backup" {
                    enumerator.skipDescendants()
                    continue
                }
                guard lower.hasSuffix(".dll") else { continue }
                let resolvedFilePath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                let rel = resolvedFilePath.replacingOccurrences(of: rootURL.path + "/", with: "")
                if lower == "amd_fidelityfx_dx12.dll"
                    || lower == "amd_fidelityfx_loader_dx12.dll"
                    || lower == "amd_fidelityfx_upscaler_dx12.dll" {
                    modularFFX.append(rel)
                } else if lower == "nvngx_dlss.dll" || lower == "nvngx_dlssg.dll" || lower == "nvngx_dlssd.dll" {
                    dlss.append(rel)
                } else if lower == "libxess.dll" || lower == "libxess_dx11.dll" {
                    xess.append(rel)
                } else if lower.hasPrefix("ffx_fsr2") || lower.hasPrefix("ffx_fsr3") || lower.hasPrefix("ffx_backend") {
                    legacyFSR.append(rel)
                }
            }
        }

        // Ignore files placed solely by Vulmet OptiScaler deployment so re-scanning stays accurate.
        let manifestURL = binaryDirURL.appendingPathComponent(OptiScalerDeploymentManager.manifestFileName)
        if let mData = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONDecoder().decode(OptiScalerDeploymentManifest.self, from: mData) {
            let addedSet = Set(manifest.addedFiles.map { $0.lowercased() })
            modularFFX.removeAll { rel in
                let base = URL(fileURLWithPath: rel).lastPathComponent.lowercased()
                return addedSet.contains(base)
            }
        }

        let kind: GameUpscalerKind
        if !modularFFX.isEmpty {
            kind = .modularFSR31
        } else if !dlss.isEmpty || !xess.isEmpty || !legacyFSR.isEmpty || isUE {
            kind = .dlssOrXeSSOrStaticFSR
        } else {
            kind = .unknown
        }

        return GameUpscalerProfile(
            gameRootDir: rootURL.path,
            binaryDir: binaryDirURL.path,
            kind: kind,
            detectedModularFFXDLLs: modularFFX.sorted(),
            detectedDLSSDLLs: dlss.sorted(),
            detectedXeSSDLLs: xess.sorted(),
            detectedLegacyFSRDLLs: legacyFSR.sorted(),
            isUnrealEngineLayout: isUE
        )
    }

    public static func resolveBinaryDirectory(gameRoot: URL, exePath: String?) -> URL {
        let fm = FileManager.default
        if let exePath, !exePath.isEmpty {
            let exeURL = URL(fileURLWithPath: exePath).standardizedFileURL
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: exeURL.path, isDirectory: &isDir) {
                return isDir.boolValue ? exeURL : exeURL.deletingLastPathComponent()
            }
            if exeURL.pathExtension.lowercased() == "exe" {
                return exeURL.deletingLastPathComponent()
            }
        }
        // Check standard Unreal Engine layout: <Root>/<Project>/Binaries/Win64/
        if let entries = try? fm.contentsOfDirectory(at: gameRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for entry in entries where entry.lastPathComponent != "Engine" {
                let ueWin64 = entry.appendingPathComponent("Binaries/Win64", isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: ueWin64.path, isDirectory: &isDir), isDir.boolValue {
                    return ueWin64
                }
            }
        }
        return gameRoot
    }

    public static func resolveEffectiveMode(
        config: FSR4Config,
        gameProfile: GameUpscalerProfile,
        probe: FSR4ProbeDecision
    ) -> FSR4EffectiveMode {
        guard config.mode != .off else { return .disabled }
        guard probe.tier.isSupported else { return .disabled }
        if !probe.shouldInjectByDefault && config.mode == .auto {
            return .disabled
        }
        switch config.mode {
        case .off:
            return .disabled
        case .native:
            return .native
        case .optiscaler:
            return .optiscaler
        case .auto:
            switch gameProfile.kind {
            case .modularFSR31:
                return .native
            case .dlssOrXeSSOrStaticFSR:
                return .optiscaler
            case .unknown:
                return .native
            }
        }
    }
}

// MARK: - FSR 4 Launch Environment & DLL Override Builder

public struct FSR4LaunchInjection: Codable, Equatable, Sendable {
    public let effectiveMode: FSR4EffectiveMode
    public let effectiveModel: FSR4Model?
    public let env: [String: String]
    public let dllOverrides: [String: String]
    public let additionalWineDLLPaths: [String]
    public let providerStrategy: String
    public let reason: String

    public init(
        effectiveMode: FSR4EffectiveMode,
        effectiveModel: FSR4Model?,
        env: [String: String],
        dllOverrides: [String: String],
        additionalWineDLLPaths: [String] = [],
        providerStrategy: String = "none",
        reason: String
    ) {
        self.effectiveMode = effectiveMode
        self.effectiveModel = effectiveModel
        self.env = env
        self.dllOverrides = dllOverrides
        self.additionalWineDLLPaths = additionalWineDLLPaths
        self.providerStrategy = providerStrategy
        self.reason = reason
    }
}

public enum FSR4EnvironmentBuilder {
    public static func build(
        config: FSR4Config,
        probe: FSR4ProbeDecision,
        effectiveMode: FSR4EffectiveMode,
        providerAmdxcffx64Path: String? = nil,
        providerAmdxcffx64SupportsRDNA2_412: Bool = false,
        ffx412Dir: String? = nil,
        proxyDLL: OptiScalerProxyDLL? = nil
    ) -> FSR4LaunchInjection {
        guard effectiveMode != .disabled, probe.tier.isSupported else {
            return FSR4LaunchInjection(
                effectiveMode: .disabled,
                effectiveModel: nil,
                env: [:],
                dllOverrides: [:],
                additionalWineDLLPaths: [],
                providerStrategy: "disabled",
                reason: probe.tier.isSupported ? "FSR 4 disabled by configuration." : probe.reason
            )
        }

        let resolvedModel: FSR4Model
        if config.model != .auto {
            resolvedModel = config.model
        } else {
            resolvedModel = probe.recommendedModel ?? .int8Rdna2
        }

        var env: [String: String] = [:]
        var overrides: [String: String] = [:]
        var extraDLLPaths: [String] = []
        let providerStrategy: String

        env["FSR4_UPGRADE"] = "1"
        env["FSR4_MODEL"] = resolvedModel.rawValue
        env["PROTON_FSR4_MODEL"] = resolvedModel.rawValue

        let enableMLFG: Bool
        switch config.mlfg {
        case .on: enableMLFG = true
        case .off: enableMLFG = false
        case .auto: enableMLFG = probe.mlfgSupported && resolvedModel == .fp8
        }
        env["MLFG_UPGRADE"] = enableMLFG ? "1" : "0"

        if config.watermark {
            env["PROTON_FSR4_INDICATOR"] = "1"
            env["FSR_WATERMARK"] = "1"
            env["MLSR-WATERMARK"] = "1"
        }

        // Provider priority alignment:
        // 1. User-specified custom amdxcffx64.dll ALWAYS wins.
        // 2. For RDNA 2 (`int8_rdna2`), prioritize a 4.1.2+ amdxcffx64.dll (FSR4-i8-2) if available;
        //    otherwise prioritize official GPUOpen FFX SDK v2.4.0 (`amd_fidelityfx_upscaler_dx12.dll`
        //    with `ffxProvider_FSR4_Int8_Navi2` / `FSR4-i8-2`) and prevent falling back to an older
        //    4.1.1 amdxcffx64.dll (`FSR4-i8` only) that would downgrade RDNA 2.
        // 3. For RDNA 3/4 (`fp8` / `int8` / `int8_lite`), managed amdxcffx64.dll is directly usable.
        if let custom = config.customAmdxcffx64Path, !custom.isEmpty {
            env["VULMET_AMDXCFFX64_PATH"] = custom
            providerStrategy = "custom_amdxcffx64"
        } else if resolvedModel == .int8Rdna2 {
            if let prov = providerAmdxcffx64Path, !prov.isEmpty, providerAmdxcffx64SupportsRDNA2_412 {
                env["VULMET_AMDXCFFX64_PATH"] = prov
                providerStrategy = "managed_amdxcffx64_412"
            } else if let ffxDir = ffx412Dir, !ffxDir.isEmpty {
                env["VULMET_FSR4_PREFER_FFX_240"] = "1"
                env["VULMET_FFX_UPSCALER_412_DIR"] = ffxDir
                if effectiveMode == .native {
                    extraDLLPaths.append(ffxDir)
                    overrides["amd_fidelityfx_dx12"] = "n,b"
                    overrides["amd_fidelityfx_upscaler_dx12"] = "n,b"
                }
                providerStrategy = "gpuopen_ffx_240_fsr412"
            } else if let prov = providerAmdxcffx64Path, !prov.isEmpty {
                env["VULMET_AMDXCFFX64_PATH"] = prov
                providerStrategy = "managed_amdxcffx64_fallback"
            } else {
                env["VULMET_FSR4_PREFER_FFX_240"] = "1"
                providerStrategy = "builtin_game_ffx"
            }
        } else {
            if let prov = providerAmdxcffx64Path, !prov.isEmpty {
                env["VULMET_AMDXCFFX64_PATH"] = prov
                providerStrategy = providerAmdxcffx64SupportsRDNA2_412 ? "managed_amdxcffx64_412" : "managed_amdxcffx64"
            } else if let ffxDir = ffx412Dir, !ffxDir.isEmpty {
                env["VULMET_FSR4_PREFER_FFX_240"] = "1"
                env["VULMET_FFX_UPSCALER_412_DIR"] = ffxDir
                if effectiveMode == .native {
                    extraDLLPaths.append(ffxDir)
                    overrides["amd_fidelityfx_dx12"] = "n,b"
                    overrides["amd_fidelityfx_upscaler_dx12"] = "n,b"
                }
                providerStrategy = "gpuopen_ffx_240_fsr412"
            } else {
                providerStrategy = "builtin_game_ffx"
            }
        }

        overrides["amdxc64"] = "n,b"
        if effectiveMode == .optiscaler {
            let proxy = proxyDLL ?? config.optiScalerProxy
            overrides[proxy.overrideStem] = "n,b"
            overrides["amd_fidelityfx_dx12"] = "n,b"
            overrides["amd_fidelityfx_upscaler_dx12"] = "n,b"
            overrides["amd_fidelityfx_framegeneration_dx12"] = "n,b"
            overrides["fakenvapi"] = "n,b"
        }

        return FSR4LaunchInjection(
            effectiveMode: effectiveMode,
            effectiveModel: resolvedModel,
            env: env,
            dllOverrides: overrides,
            additionalWineDLLPaths: extraDLLPaths,
            providerStrategy: providerStrategy,
            reason: "tier=\(probe.tier.rawValue) mode=\(effectiveMode.rawValue) model=\(resolvedModel.rawValue) mlfg=\(enableMLFG ? "1" : "0") provider=\(providerStrategy)"
        )
    }
}

// MARK: - Pure Swift PE64 Header & Export Table Verifier

public struct PE64VerificationResult: Codable, Equatable, Sendable {
    public let path: String
    public let fileSize: UInt64
    public let sha256: String
    public let isPE64: Bool
    public let exports: [String]
    public let matchedMarkers: [String]

    public init(path: String, fileSize: UInt64, sha256: String, isPE64: Bool, exports: [String], matchedMarkers: [String]) {
        self.path = path
        self.fileSize = fileSize
        self.sha256 = sha256
        self.isPE64 = isPE64
        self.exports = exports
        self.matchedMarkers = matchedMarkers
    }
}

public enum FSR4PEVerifier {
    public static func verifyPE64(
        at path: String,
        requiredExports: [String] = [],
        probeMarkers: [String] = []
    ) throws -> PE64VerificationResult {
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard data.count >= 0x100 else {
            throw NSError(domain: "VulmetFSR4PE", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "File too small to be a PE64 binary: \(path)"
            ])
        }

        func readU16(_ off: Int) -> UInt16 {
            guard off >= 0 && off + 2 <= data.count else { return 0 }
            return UInt16(data[off]) | (UInt16(data[off + 1]) << 8)
        }
        func readU32(_ off: Int) -> UInt32 {
            guard off >= 0 && off + 4 <= data.count else { return 0 }
            return UInt32(data[off])
                | (UInt32(data[off + 1]) << 8)
                | (UInt32(data[off + 2]) << 16)
                | (UInt32(data[off + 3]) << 24)
        }

        guard readU16(0) == 0x5A4D else {
            throw NSError(domain: "VulmetFSR4PE", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Invalid DOS MZ header: \(path)"
            ])
        }
        let peOff = Int(readU32(0x3C))
        guard peOff > 0 && peOff + 24 + 112 <= data.count && readU32(peOff) == 0x00004550 else {
            throw NSError(domain: "VulmetFSR4PE", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Invalid PE signature: \(path)"
            ])
        }
        let machine = readU16(peOff + 4)
        let numSections = Int(readU16(peOff + 6))
        let optHeaderSize = Int(readU16(peOff + 20))
        let optOff = peOff + 24
        let optMagic = readU16(optOff)
        guard machine == 0x8664 && optMagic == 0x020B else {
            throw NSError(domain: "VulmetFSR4PE", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Not an x86_64 PE32+ DLL (machine=0x\(String(machine, radix: 16)), magic=0x\(String(optMagic, radix: 16))): \(path)"
            ])
        }

        // Parse sections to convert RVAs to file offsets
        struct Section { let va: UInt32; let vsize: UInt32; let rawOff: UInt32; let rawSize: UInt32 }
        var sections: [Section] = []
        let secTableOff = optOff + optHeaderSize
        for i in 0..<numSections {
            let sOff = secTableOff + i * 40
            guard sOff + 40 <= data.count else { break }
            sections.append(Section(
                va: readU32(sOff + 12),
                vsize: readU32(sOff + 8),
                rawOff: readU32(sOff + 20),
                rawSize: readU32(sOff + 16)
            ))
        }

        func rvaToOffset(_ rva: UInt32) -> Int? {
            for s in sections {
                let span = max(s.vsize, s.rawSize)
                if rva >= s.va && rva < s.va &+ span {
                    let off = Int(s.rawOff) + Int(rva - s.va)
                    if off >= 0 && off < data.count { return off }
                }
            }
            return nil
        }

        var exports: [String] = []
        let exportDirRVA = readU32(optOff + 112)
        if exportDirRVA != 0, let expOff = rvaToOffset(exportDirRVA), expOff + 40 <= data.count {
            let numNames = Int(readU32(expOff + 24))
            let namesRVA = readU32(expOff + 32)
            if let namesOff = rvaToOffset(namesRVA) {
                for i in 0..<min(numNames, 4096) {
                    let nRVA = readU32(namesOff + i * 4)
                    if let strOff = rvaToOffset(nRVA) {
                        var end = strOff
                        while end < data.count && end - strOff < 256 && data[end] != 0 {
                            end += 1
                        }
                        if let name = String(bytes: data[strOff..<end], encoding: .utf8), !name.isEmpty {
                            exports.append(name)
                        }
                    }
                }
            }
        }

        for req in requiredExports {
            if !exports.contains(req) {
                throw NSError(domain: "VulmetFSR4PE", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "PE64 binary \(url.lastPathComponent) missing required export '\(req)' (found: \(exports.prefix(8).joined(separator: ", ")))"
                ])
            }
        }

        var matched: [String] = []
        for marker in probeMarkers {
            if let mData = marker.data(using: .utf8), data.range(of: mData) != nil {
                matched.append(marker)
            }
        }

        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return PE64VerificationResult(
            path: path,
            fileSize: UInt64(data.count),
            sha256: sha,
            isPE64: true,
            exports: exports,
            matchedMarkers: matched
        )
    }
}

// MARK: - FSR 4 Runtime Layer Auto-Downloader & Status Manager

public struct FSR4LayerComponentStatus: Codable, Equatable, Sendable {
    public let installed: Bool
    public let version: String?
    public let path: String?
    public let sha256: String?
    public let sourceURL: String?
    public let markers: [String]

    public init(installed: Bool, version: String?, path: String?, sha256: String?, sourceURL: String?, markers: [String] = []) {
        self.installed = installed
        self.version = version
        self.path = path
        self.sha256 = sha256
        self.sourceURL = sourceURL
        self.markers = markers
    }
}

public struct FSR4StackStatus: Codable, Equatable, Sendable {
    public let probe: FSR4ProbeDecision?
    public let probeError: String?
    public let shimAmdxc64: FSR4LayerComponentStatus
    public let ffx412Upscaler: FSR4LayerComponentStatus
    public let amdxcffx64Provider: FSR4LayerComponentStatus
    public let optiScaler: FSR4LayerComponentStatus

    public init(
        probe: FSR4ProbeDecision?,
        probeError: String?,
        shimAmdxc64: FSR4LayerComponentStatus,
        ffx412Upscaler: FSR4LayerComponentStatus,
        amdxcffx64Provider: FSR4LayerComponentStatus,
        optiScaler: FSR4LayerComponentStatus
    ) {
        self.probe = probe
        self.probeError = probeError
        self.shimAmdxc64 = shimAmdxc64
        self.ffx412Upscaler = ffx412Upscaler
        self.amdxcffx64Provider = amdxcffx64Provider
        self.optiScaler = optiScaler
    }
}

private struct FSR4ManagedLayerMetadata: Codable {
    let kind: String
    let version: String
    let path: String
    let sha256: String?
    let sourceURL: String?
    let installedAt: Int
    let markers: [String]?

    enum CodingKeys: String, CodingKey {
        case kind, version, path, sha256, markers
        case sourceURL = "source_url"
        case installedAt = "installed_at"
    }
}

public enum FSR4RuntimeManager {
    public static let defaultOptiScalerVersion = "v0.9.5"
    public static let defaultOptiScalerURL = "https://github.com/optiscaler/OptiScaler/releases/download/v0.9.5/Optiscaler_0.9.5-final.20261116.7z"

    public static let defaultFFXSDKVersion = "v2.4.0-fsr4.1.2"
    public static let defaultFFXUpscalerURL = "https://raw.githubusercontent.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/refs/tags/v2.4.0/Kits/FidelityFX/signedbin/amd_fidelityfx_upscaler_dx12.dll"
    public static let defaultFFXLoaderURL = "https://raw.githubusercontent.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/refs/tags/v2.4.0/Kits/FidelityFX/signedbin/amd_fidelityfx_loader_dx12.dll"
    public static let defaultFFXFGURL = "https://raw.githubusercontent.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/refs/tags/v2.4.0/Kits/FidelityFX/signedbin/amd_fidelityfx_framegeneration_dx12.dll"

    public static let defaultProtonUpscalersManifestURL = "https://loathingkernel.github.io/proton-upscalers/manifest.json"
    public static let defaultAmdxcffx64FallbackVersion = "4.1.1"
    public static let defaultAmdxcffx64FallbackURL = "https://loathingKernel.github.io/proton-upscalers/amdxcffx64_v4.1.1_398EA93C15D554EFB7ECE1F4CD057554.xz"

    public static func layersRoot(supportDir: URL) -> URL {
        supportDir.appendingPathComponent("Layers", isDirectory: true)
    }

    public static func shimLayerRoot(supportDir: URL) -> URL {
        layersRoot(supportDir: supportDir).appendingPathComponent("FSR4Shim", isDirectory: true)
    }

    public static func providerLayerRoot(supportDir: URL) -> URL {
        layersRoot(supportDir: supportDir).appendingPathComponent("FSR4Provider", isDirectory: true)
    }

    public static func optiScalerLayerRoot(supportDir: URL) -> URL {
        layersRoot(supportDir: supportDir).appendingPathComponent("OptiScaler", isDirectory: true)
    }

    private static func readMeta(at root: URL, fileName: String = "current.json") -> FSR4ManagedLayerMetadata? {
        let url = root.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FSR4ManagedLayerMetadata.self, from: data)
    }

    private static func writeMeta(_ meta: FSR4ManagedLayerMetadata, at root: URL, fileName: String = "current.json") throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(meta)
        try data.write(to: root.appendingPathComponent(fileName), options: .atomic)
    }

    public static func resolvedShimDLLPath(supportDir: URL) -> String? {
        let fm = FileManager.default
        if let meta = readMeta(at: shimLayerRoot(supportDir: supportDir)) {
            let p = URL(fileURLWithPath: meta.path).appendingPathComponent("x64/amdxc64.dll").path
            if fm.fileExists(atPath: p) { return p }
        }
        // Fallback: check bundled open-source amdxc64.dll inside Vulmet.app Resources
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/FSR4Shim/x64/amdxc64.dll").path
        if fm.fileExists(atPath: bundled) { return bundled }
        let installedAppBundled = "/Applications/Vulmet.app/Contents/Resources/FSR4Shim/x64/amdxc64.dll"
        if fm.fileExists(atPath: installedAppBundled) { return installedAppBundled }
        return nil
    }

    public static func resolvedOptiScalerDir(supportDir: URL) -> String? {
        let fm = FileManager.default
        if let meta = readMeta(at: optiScalerLayerRoot(supportDir: supportDir)) {
            let dll = URL(fileURLWithPath: meta.path).appendingPathComponent("OptiScaler.dll").path
            if fm.fileExists(atPath: dll) { return meta.path }
        }
        return nil
    }

    public static func resolvedAmdxcffx64Path(supportDir: URL) -> String? {
        let fm = FileManager.default
        if let meta = readMeta(at: providerLayerRoot(supportDir: supportDir), fileName: "amdxcffx64.json") {
            let p = URL(fileURLWithPath: meta.path).appendingPathComponent("amdxcffx64.dll").path
            if fm.fileExists(atPath: p) { return p }
        }
        return nil
    }

    public static func resolvedAmdxcffx64SupportsRDNA2_412(supportDir: URL) -> Bool {
        if let meta = readMeta(at: providerLayerRoot(supportDir: supportDir), fileName: "amdxcffx64.json"),
           let markers = meta.markers, !markers.isEmpty {
            if markers.contains("4.1.2") || markers.contains("FSR4-i8-2") || markers.contains("ffxProvider_FSR4_Int8_Navi2") {
                return true
            }
            return false
        }
        guard let path = resolvedAmdxcffx64Path(supportDir: supportDir),
              let info = try? FSR4PEVerifier.verifyPE64(
                  at: path,
                  requiredExports: [],
                  probeMarkers: ["4.1.2", "FSR4-i8-2", "ffxProvider_FSR4_Int8_Navi2"]
              ) else {
            return false
        }
        return !info.matchedMarkers.isEmpty
    }

    public static func resolvedFFX412Dir(supportDir: URL) -> String? {
        let fm = FileManager.default
        if let meta = readMeta(at: providerLayerRoot(supportDir: supportDir), fileName: "ffx_sdk.json") {
            let p = URL(fileURLWithPath: meta.path).appendingPathComponent("amd_fidelityfx_upscaler_dx12.dll").path
            if fm.fileExists(atPath: p) { return meta.path }
        }
        if let optiDir = resolvedOptiScalerDir(supportDir: supportDir) {
            let p = URL(fileURLWithPath: optiDir).appendingPathComponent("amd_fidelityfx_upscaler_dx12.dll").path
            if fm.fileExists(atPath: p) { return optiDir }
        }
        return nil
    }

    public static func status(supportDir: URL, accelVKDir: String?) -> FSR4StackStatus {
        let fm = FileManager.default
        var probeRes: FSR4ProbeDecision? = nil
        var probeErr: String? = nil
        if let accelVKDir, !accelVKDir.isEmpty {
            do {
                probeRes = try VulkanFSR4CapabilityProbe.probe(accelVKDir: accelVKDir)
            } catch {
                probeErr = error.localizedDescription
            }
        }

        let shimMeta = readMeta(at: shimLayerRoot(supportDir: supportDir))
        let shimPath = resolvedShimDLLPath(supportDir: supportDir)
        let shimStatus = FSR4LayerComponentStatus(
            installed: shimPath != nil,
            version: shimMeta?.version ?? (shimPath != nil ? "bundled" : nil),
            path: shimPath,
            sha256: shimMeta?.sha256,
            sourceURL: shimMeta?.sourceURL
        )

        let ffxMeta = readMeta(at: providerLayerRoot(supportDir: supportDir), fileName: "ffx_sdk.json")
        let ffxDir = resolvedFFX412Dir(supportDir: supportDir)
        let ffxUpscalerPath = ffxDir.map { URL(fileURLWithPath: $0).appendingPathComponent("amd_fidelityfx_upscaler_dx12.dll").path }
        let ffxStatus = FSR4LayerComponentStatus(
            installed: ffxUpscalerPath.map { fm.fileExists(atPath: $0) } ?? false,
            version: ffxMeta?.version ?? (ffxDir != nil ? defaultFFXSDKVersion : nil),
            path: ffxUpscalerPath,
            sha256: ffxMeta?.sha256,
            sourceURL: ffxMeta?.sourceURL,
            markers: ffxMeta?.markers ?? []
        )

        let provMeta = readMeta(at: providerLayerRoot(supportDir: supportDir), fileName: "amdxcffx64.json")
        let provPath = resolvedAmdxcffx64Path(supportDir: supportDir)
        let provStatus = FSR4LayerComponentStatus(
            installed: provPath != nil,
            version: provMeta?.version,
            path: provPath,
            sha256: provMeta?.sha256,
            sourceURL: provMeta?.sourceURL,
            markers: provMeta?.markers ?? []
        )

        let optiMeta = readMeta(at: optiScalerLayerRoot(supportDir: supportDir))
        let optiDir = resolvedOptiScalerDir(supportDir: supportDir)
        let optiStatus = FSR4LayerComponentStatus(
            installed: optiDir != nil,
            version: optiMeta?.version,
            path: optiDir,
            sha256: optiMeta?.sha256,
            sourceURL: optiMeta?.sourceURL
        )

        return FSR4StackStatus(
            probe: probeRes,
            probeError: probeErr,
            shimAmdxc64: shimStatus,
            ffx412Upscaler: ffxStatus,
            amdxcffx64Provider: provStatus,
            optiScaler: optiStatus
        )
    }

    public static func importAmdxcffx64(from sourcePath: String, supportDir: URL, versionLabel: String = "custom") throws -> FSR4LayerComponentStatus {
        let verified = try FSR4PEVerifier.verifyPE64(
            at: sourcePath,
            requiredExports: ["UpdateFfxApiProvider"],
            probeMarkers: ["4.1.2", "4.1.1", "4.1.0", "FSR4-i8-2", "FSR4-i8"]
        )
        let detectedVer: String
        if verified.matchedMarkers.contains("4.1.2") { detectedVer = "4.1.2-\(versionLabel)" }
        else if verified.matchedMarkers.contains("4.1.1") { detectedVer = "4.1.1-\(versionLabel)" }
        else { detectedVer = versionLabel }

        let targetDir = providerLayerRoot(supportDir: supportDir).appendingPathComponent("amdxcffx64-\(detectedVer)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let dest = targetDir.appendingPathComponent("amdxcffx64.dll")
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: URL(fileURLWithPath: sourcePath), to: dest)

        let meta = FSR4ManagedLayerMetadata(
            kind: "fsr4-provider-amdxcffx64",
            version: detectedVer,
            path: targetDir.path,
            sha256: verified.sha256,
            sourceURL: "local-import://\(sourcePath)",
            installedAt: Int(Date().timeIntervalSince1970),
            markers: verified.matchedMarkers
        )
        try writeMeta(meta, at: providerLayerRoot(supportDir: supportDir), fileName: "amdxcffx64.json")
        return FSR4LayerComponentStatus(
            installed: true,
            version: detectedVer,
            path: dest.path,
            sha256: verified.sha256,
            sourceURL: meta.sourceURL,
            markers: verified.matchedMarkers
        )
    }

    /// Downloads & verifies OptiScaler v0.9.5+ (including official GPUOpen FFX 2.4.0 FSR 4.1.2 DLLs)
    /// and official amdxcffx64.dll into managed Layers directories (never committed into Git).
    public static func prepare(
        supportDir: URL,
        accelVKDir: String?,
        proxyURL: String? = nil,
        customAmdxcffxURL: String? = nil,
        customAmdxcffxPath: String? = nil,
        force: Bool = false
    ) throws -> FSR4StackStatus {
        let fm = FileManager.default
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vulmet-fsr4-dl-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let effectiveProxy = resolveEffectiveProxy(explicit: proxyURL)

        // 1. Ensure open-source amdxc64.dll shim is staged in Layers/FSR4Shim
        if force || resolvedShimDLLPath(supportDir: supportDir) == nil {
            let candidates = [
                Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/FSR4Shim/x64/amdxc64.dll").path,
                "/Applications/Vulmet.app/Contents/Resources/FSR4Shim/x64/amdxc64.dll"
            ]
            if let src = candidates.first(where: { fm.fileExists(atPath: $0) }) {
                let verified = try FSR4PEVerifier.verifyPE64(at: src, requiredExports: ["AmdExtD3DCreateInterface"])
                let destDir = shimLayerRoot(supportDir: supportDir).appendingPathComponent("v1.0.0", isDirectory: true)
                let x64Dir = destDir.appendingPathComponent("x64", isDirectory: true)
                try fm.createDirectory(at: x64Dir, withIntermediateDirectories: true)
                let dst = x64Dir.appendingPathComponent("amdxc64.dll")
                try? fm.removeItem(at: dst)
                try fm.copyItem(atPath: src, toPath: dst.path)
                try writeMeta(FSR4ManagedLayerMetadata(
                    kind: "fsr4-shim",
                    version: "v1.0.0",
                    path: destDir.path,
                    sha256: verified.sha256,
                    sourceURL: "bundled://vulmet/fsr4-amdxc64/v1.0.0",
                    installedAt: Int(Date().timeIntervalSince1970),
                    markers: []
                ), at: shimLayerRoot(supportDir: supportDir))
            }
        }

        // 2. Download & extract official OptiScaler v0.9.5+ (MIT) — also carries AMD official signed GPUOpen FFX 2.4.0 (FSR 4.1.2) DLLs
        if force || resolvedOptiScalerDir(supportDir: supportDir) == nil {
            let archive = tmpDir.appendingPathComponent("OptiScaler.7z")
            try downloadFile(url: defaultOptiScalerURL, to: archive, proxy: effectiveProxy)
            let extractDir = tmpDir.appendingPathComponent("opti_extract", isDirectory: true)
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try runCommand("/usr/bin/bsdtar", args: ["-xf", archive.path, "-C", extractDir.path])

            let optiDLL = extractDir.appendingPathComponent("OptiScaler.dll").path
            let verifiedOpti = try FSR4PEVerifier.verifyPE64(at: optiDLL)

            let targetDir = optiScalerLayerRoot(supportDir: supportDir).appendingPathComponent(defaultOptiScalerVersion, isDirectory: true)
            try? fm.removeItem(at: targetDir)
            try fm.createDirectory(at: optiScalerLayerRoot(supportDir: supportDir), withIntermediateDirectories: true)
            try fm.moveItem(at: extractDir, to: targetDir)

            try writeMeta(FSR4ManagedLayerMetadata(
                kind: "optiscaler",
                version: defaultOptiScalerVersion,
                path: targetDir.path,
                sha256: verifiedOpti.sha256,
                sourceURL: defaultOptiScalerURL,
                installedAt: Int(Date().timeIntervalSince1970),
                markers: ["v0.9.5", "ffx2.4"]
            ), at: optiScalerLayerRoot(supportDir: supportDir))
        }

        // 3. Ensure official AMD GPUOpen FFX SDK 2.4.0 (FSR 4.1.2 with FSR4-i8-2) DLLs are indexed in Layers/FSR4Provider
        if force || readMeta(at: providerLayerRoot(supportDir: supportDir), fileName: "ffx_sdk.json") == nil {
            let ffxDir = providerLayerRoot(supportDir: supportDir).appendingPathComponent(defaultFFXSDKVersion, isDirectory: true)
            try fm.createDirectory(at: ffxDir, withIntermediateDirectories: true)

            let upscalerDst = ffxDir.appendingPathComponent("amd_fidelityfx_upscaler_dx12.dll")
            let loaderDst = ffxDir.appendingPathComponent("amd_fidelityfx_dx12.dll")
            let fgDst = ffxDir.appendingPathComponent("amd_fidelityfx_framegeneration_dx12.dll")

            // Reuse exact signed GPUOpen FFX 2.4.0 files from OptiScaler v0.9.5 if present; otherwise download directly from AMD GPUOpen GitHub.
            if let optiDir = resolvedOptiScalerDir(supportDir: supportDir) {
                let optiURL = URL(fileURLWithPath: optiDir, isDirectory: true)
                for (name, dst) in [
                    ("amd_fidelityfx_upscaler_dx12.dll", upscalerDst),
                    ("amd_fidelityfx_dx12.dll", loaderDst),
                    ("amd_fidelityfx_framegeneration_dx12.dll", fgDst),
                ] {
                    let src = optiURL.appendingPathComponent(name)
                    if fm.fileExists(atPath: src.path) {
                        try? fm.removeItem(at: dst)
                        try fm.copyItem(at: src, to: dst)
                    }
                }
            }
            if !fm.fileExists(atPath: upscalerDst.path) {
                try downloadFile(url: defaultFFXUpscalerURL, to: upscalerDst, proxy: effectiveProxy)
            }
            if !fm.fileExists(atPath: loaderDst.path) {
                try downloadFile(url: defaultFFXLoaderURL, to: loaderDst, proxy: effectiveProxy)
            }
            if !fm.fileExists(atPath: fgDst.path) {
                try? downloadFile(url: defaultFFXFGURL, to: fgDst, proxy: effectiveProxy)
            }

            let verifiedFFX = try FSR4PEVerifier.verifyPE64(
                at: upscalerDst.path,
                requiredExports: ["ffxCreateContext", "ffxDispatch"],
                probeMarkers: ["4.1.2", "FSR4-i8-2", "FSR4-i8", "ffxProvider_FSR4_Int8_Navi2"]
            )
            try writeMeta(FSR4ManagedLayerMetadata(
                kind: "fsr4-ffx-sdk",
                version: defaultFFXSDKVersion,
                path: ffxDir.path,
                sha256: verifiedFFX.sha256,
                sourceURL: defaultFFXUpscalerURL,
                installedAt: Int(Date().timeIntervalSince1970),
                markers: verifiedFFX.matchedMarkers
            ), at: providerLayerRoot(supportDir: supportDir), fileName: "ffx_sdk.json")
        }

        // 4. Ensure amdxcffx64.dll (user import > custom URL > upstream Valve/proton-upscalers manifest)
        if let customPath = customAmdxcffxPath, !customPath.isEmpty {
            _ = try importAmdxcffx64(from: customPath, supportDir: supportDir, versionLabel: "user")
        } else if force || resolvedAmdxcffx64Path(supportDir: supportDir) == nil {
            let dlURL = (customAmdxcffxURL?.isEmpty == false) ? customAmdxcffxURL! : defaultAmdxcffx64FallbackURL
            let verLabel = (customAmdxcffxURL?.isEmpty == false) ? "custom-url" : defaultAmdxcffx64FallbackVersion
            let rawDownload = tmpDir.appendingPathComponent("amdxcffx64_download")
            try downloadFile(url: dlURL, to: rawDownload, proxy: effectiveProxy)

            let finalDLL = tmpDir.appendingPathComponent("amdxcffx64.dll")
            if dlURL.lowercased().hasSuffix(".xz") {
                try runCommand("/usr/bin/python3", args: [
                    "-c",
                    "import lzma, sys; open(sys.argv[2], 'wb').write(lzma.decompress(open(sys.argv[1], 'rb').read()))",
                    rawDownload.path,
                    finalDLL.path
                ])
            } else {
                try fm.copyItem(at: rawDownload, to: finalDLL)
            }

            let verified = try FSR4PEVerifier.verifyPE64(
                at: finalDLL.path,
                requiredExports: ["UpdateFfxApiProvider"],
                probeMarkers: ["4.1.2", "4.1.1", "4.1.0", "FSR4-i8-2", "FSR4-i8"]
            )
            let targetDir = providerLayerRoot(supportDir: supportDir).appendingPathComponent("amdxcffx64-\(verLabel)", isDirectory: true)
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let dest = targetDir.appendingPathComponent("amdxcffx64.dll")
            try? fm.removeItem(at: dest)
            try fm.copyItem(at: finalDLL, to: dest)

            try writeMeta(FSR4ManagedLayerMetadata(
                kind: "fsr4-provider-amdxcffx64",
                version: verLabel,
                path: targetDir.path,
                sha256: verified.sha256,
                sourceURL: dlURL,
                installedAt: Int(Date().timeIntervalSince1970),
                markers: verified.matchedMarkers
            ), at: providerLayerRoot(supportDir: supportDir), fileName: "amdxcffx64.json")
        }

        return status(supportDir: supportDir, accelVKDir: accelVKDir)
    }

    private static func resolveEffectiveProxy(explicit: String?) -> String? {
        if let explicit, !explicit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicit
        }
        let env = ProcessInfo.processInfo.environment
        for key in ["https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY"] {
            if let v = env[key], !v.isEmpty { return v }
        }
        return nil
    }

    private static func downloadFile(url: String, to destination: URL, proxy: String?) throws {
        var args = ["-fSL", "--retry", "2", "--connect-timeout", "15", "-o", destination.path]
        if let proxy, !proxy.isEmpty {
            args.append(contentsOf: ["--proxy", proxy])
        }
        args.append(url)
        try runCommand("/usr/bin/curl", args: args)
    }

    private static func runCommand(_ executable: String, args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        let errPipe = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errPipe
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "VulmetFSR4Runtime", code: Int(p.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "\(executable) failed (exit \(p.terminationStatus)): \(errText.trimmingCharacters(in: .whitespacesAndNewlines))"
            ])
        }
    }
}

// MARK: - Reversible OptiScaler Deployment & Byte-Exact Restore

public struct OptiScalerBackupRecord: Codable, Equatable, Sendable {
    public let fileName: String
    public let backupFileName: String
    public let originalSHA256: String
    public let originalSize: UInt64

    public init(fileName: String, backupFileName: String, originalSHA256: String, originalSize: UInt64) {
        self.fileName = fileName
        self.backupFileName = backupFileName
        self.originalSHA256 = originalSHA256
        self.originalSize = originalSize
    }
}

public struct OptiScalerDeploymentManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let deployedAt: Int
    public let gameRootDir: String
    public let binaryDir: String
    public let proxyDLL: String
    public let effectiveModel: String
    public let watermarkEnabled: Bool
    public let inputMode: String
    public let addedFiles: [String]
    public let backedUpFiles: [OptiScalerBackupRecord]

    public init(
        schemaVersion: Int = 1,
        deployedAt: Int,
        gameRootDir: String,
        binaryDir: String,
        proxyDLL: String,
        effectiveModel: String,
        watermarkEnabled: Bool,
        inputMode: String,
        addedFiles: [String],
        backedUpFiles: [OptiScalerBackupRecord]
    ) {
        self.schemaVersion = schemaVersion
        self.deployedAt = deployedAt
        self.gameRootDir = gameRootDir
        self.binaryDir = binaryDir
        self.proxyDLL = proxyDLL
        self.effectiveModel = effectiveModel
        self.watermarkEnabled = watermarkEnabled
        self.inputMode = inputMode
        self.addedFiles = addedFiles
        self.backedUpFiles = backedUpFiles
    }
}

public struct OptiScalerRestoreReport: Codable, Equatable, Sendable {
    public let binaryDir: String
    public let wasDeployed: Bool
    public let removedFiles: [String]
    public let restoredFiles: [String]
    public let sha256Verified: Bool

    public init(binaryDir: String, wasDeployed: Bool, removedFiles: [String], restoredFiles: [String], sha256Verified: Bool) {
        self.binaryDir = binaryDir
        self.wasDeployed = wasDeployed
        self.removedFiles = removedFiles
        self.restoredFiles = restoredFiles
        self.sha256Verified = sha256Verified
    }
}

public enum OptiScalerDeploymentManager {
    public static let manifestFileName = ".vulmet-optiscaler-manifest.json"
    public static let backupDirName = ".vulmet-optiscaler-backup"

    public static func isDeployed(gameDir: String, exePath: String? = nil) -> OptiScalerDeploymentManifest? {
        let rootURL = URL(fileURLWithPath: gameDir, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let binDir = GameUpscalerScanner.resolveBinaryDirectory(gameRoot: rootURL, exePath: exePath)
        let manifestURL = binDir.appendingPathComponent(manifestFileName)
        guard let mData = try? Data(contentsOf: manifestURL) else { return nil }
        return try? JSONDecoder().decode(OptiScalerDeploymentManifest.self, from: mData)
    }

    public static func generateOptiScalerINI(
        model: FSR4Model,
        watermark: Bool,
        inputMode: OptiScalerInputMode,
        overlayMenu: Bool = false,
        dxgiSpoof: OptiScalerDxgiSpoofMode = .auto
    ) -> String {
        let enableDLSSInputs: String
        let enableXeSSInputs: String
        let enableFfxInputs: String
        switch inputMode {
        case .auto:
            enableDLSSInputs = "auto"
            enableXeSSInputs = "true"
            enableFfxInputs = "true"
        case .dlss:
            enableDLSSInputs = "true"
            enableXeSSInputs = "false"
            enableFfxInputs = "false"
        case .xess:
            enableDLSSInputs = "false"
            enableXeSSInputs = "true"
            enableFfxInputs = "false"
        case .fsr:
            enableDLSSInputs = "false"
            enableXeSSInputs = "false"
            enableFfxInputs = "true"
        }

        let dxgiValue: String
        switch dxgiSpoof {
        case .on: dxgiValue = "true"
        case .off: dxgiValue = "false"
        case .auto: dxgiValue = (inputMode == .dlss ? "true" : "auto")
        }

        let forceInt8 = model.optiScalerForceInt8Value
        return """
        ; Generated by Vulmet FSR 4.1.2 Capability-Driven Manager (reversible)
        [Upscalers]
        Dx11Upscaler=auto
        Dx12Upscaler=fsr31
        VulkanUpscaler=auto

        [FSR]
        Fsr4Update=true
        Fsr4ForceEnableInt8=\(forceInt8)
        Fsr4EnableWatermark=\(watermark ? "true" : "false")
        Fsr4EnableDebugView=false
        Fsr4DoNotLoadAmdxc64=false
        EnableWatermark=false

        [Inputs]
        DlssInputs=\(enableDLSSInputs)
        XeSSInputs=\(enableXeSSInputs)
        EnableFfxInputs=\(enableFfxInputs)
        UseFfxInputs=\(enableFfxInputs)

        [Spoofing]
        Dxgi=\(dxgiValue)

        [Menu]
        OverlayMenu=\(overlayMenu ? "true" : "false")
        FpsOverlay=false

        [Log]
        LogLevel=2
        LogToFile=true
        LogToConsole=false
        LogFileName=OptiScaler.log
        """
    }

    public static func apply(
        gameDir: String,
        exePath: String? = nil,
        supportDir: URL,
        config: FSR4Config,
        probe: FSR4ProbeDecision
    ) throws -> OptiScalerDeploymentManifest {
        guard probe.tier.isSupported else {
            throw NSError(domain: "VulmetOptiScaler", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Refusing to apply OptiScaler FSR 4 on unsupported Tier 0 GPU: \(probe.reason)"
            ])
        }
        guard let optiDir = FSR4RuntimeManager.resolvedOptiScalerDir(supportDir: supportDir) else {
            throw NSError(domain: "VulmetOptiScaler", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "OptiScaler layer is not installed. Run `vulmet-cli fsr4 prepare` first."
            ])
        }

        let profile = GameUpscalerScanner.scan(gameDir: gameDir, exePath: exePath)
        let binDir = URL(fileURLWithPath: profile.binaryDir, isDirectory: true)
        let fm = FileManager.default

        // If previously deployed, restore cleanly first so backup always reflects true original game state!
        if fm.fileExists(atPath: binDir.appendingPathComponent(manifestFileName).path) {
            _ = try restore(gameDir: gameDir, exePath: exePath)
        }

        let backupDir = binDir.appendingPathComponent(backupDirName, isDirectory: true)
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)

        let optiURL = URL(fileURLWithPath: optiDir, isDirectory: true)
        let ffxDirURL = FSR4RuntimeManager.resolvedFFX412Dir(supportDir: supportDir).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? optiURL
        let model = (config.model == .auto) ? (probe.recommendedModel ?? .int8Rdna2) : config.model

        var filesToStage: [(destName: String, srcURL: URL)] = [
            (config.optiScalerProxy.rawValue, optiURL.appendingPathComponent("OptiScaler.dll")),
            ("amd_fidelityfx_dx12.dll", ffxDirURL.appendingPathComponent("amd_fidelityfx_dx12.dll")),
            ("amd_fidelityfx_upscaler_dx12.dll", ffxDirURL.appendingPathComponent("amd_fidelityfx_upscaler_dx12.dll")),
            ("amd_fidelityfx_framegeneration_dx12.dll", ffxDirURL.appendingPathComponent("amd_fidelityfx_framegeneration_dx12.dll")),
        ]
        for extra in ["fakenvapi.dll", "fakenvapi.ini"] {
            let src = optiURL.appendingPathComponent(extra)
            if fm.fileExists(atPath: src.path) {
                filesToStage.append((extra, src))
            }
        }
        if let shimPath = FSR4RuntimeManager.resolvedShimDLLPath(supportDir: supportDir) {
            filesToStage.append(("amdxc64.dll", URL(fileURLWithPath: shimPath)))
        }
        if let custom = config.customAmdxcffx64Path, !custom.isEmpty, fm.fileExists(atPath: custom) {
            filesToStage.append(("amdxcffx64.dll", URL(fileURLWithPath: custom)))
        } else if let prov = FSR4RuntimeManager.resolvedAmdxcffx64Path(supportDir: supportDir) {
            // Only stage managed amdxcffx64.dll alongside FFX 2.4.0 (4.1.2) if it is itself 4.1.2+
            // (has "4.1.2" or "FSR4-i8-2" marker); otherwise an older 4.1.1 amdxcffx64.dll would
            // downgrade OptiScaler's bundled official FFX 2.4.0 4.1.2 upscaler on RDNA 2.
            let provInfo = try? FSR4PEVerifier.verifyPE64(
                at: prov,
                requiredExports: [],
                probeMarkers: ["4.1.2", "FSR4-i8-2"]
            )
            let markers = provInfo?.matchedMarkers ?? []
            if markers.contains("4.1.2") || markers.contains("FSR4-i8-2") {
                filesToStage.append(("amdxcffx64.dll", URL(fileURLWithPath: prov)))
            }
        }

        var addedFiles: [String] = []
        var backedUpFiles: [OptiScalerBackupRecord] = []

        func backupIfExists(_ destName: String) throws {
            let dst = binDir.appendingPathComponent(destName)
            guard fm.fileExists(atPath: dst.path) else { return }
            let origData = try Data(contentsOf: dst, options: [.mappedIfSafe])
            let sha = SHA256.hash(data: origData).map { String(format: "%02x", $0) }.joined()
            let backupName = "\(destName).orig"
            let backupDst = backupDir.appendingPathComponent(backupName)
            try? fm.removeItem(at: backupDst)
            try fm.copyItem(at: dst, to: backupDst)
            backedUpFiles.append(OptiScalerBackupRecord(
                fileName: destName,
                backupFileName: backupName,
                originalSHA256: sha,
                originalSize: UInt64(origData.count)
            ))
        }

        for item in filesToStage {
            guard fm.fileExists(atPath: item.srcURL.path) else { continue }
            let dst = binDir.appendingPathComponent(item.destName)
            let existed = fm.fileExists(atPath: dst.path)
            if existed {
                try backupIfExists(item.destName)
                try fm.removeItem(at: dst)
            } else {
                addedFiles.append(item.destName)
            }
            try fm.copyItem(at: item.srcURL, to: dst)
        }

        // Write OptiScaler.ini
        let iniName = "OptiScaler.ini"
        let iniDst = binDir.appendingPathComponent(iniName)
        if fm.fileExists(atPath: iniDst.path) {
            try backupIfExists(iniName)
        } else {
            addedFiles.append(iniName)
        }
        let iniText = generateOptiScalerINI(
            model: model,
            watermark: config.watermark,
            inputMode: config.optiScalerInput,
            overlayMenu: config.optiScalerOverlayMenu,
            dxgiSpoof: config.optiScalerDxgiSpoof
        )
        try iniText.write(to: iniDst, atomically: true, encoding: .utf8)
        // Also track runtime logs generated by OptiScaler & fakenvapi for clean zero-residual restore
        addedFiles.append("OptiScaler.log")
        addedFiles.append("fakenvapi.log")

        let manifest = OptiScalerDeploymentManifest(
            deployedAt: Int(Date().timeIntervalSince1970),
            gameRootDir: profile.gameRootDir,
            binaryDir: binDir.path,
            proxyDLL: config.optiScalerProxy.rawValue,
            effectiveModel: model.rawValue,
            watermarkEnabled: config.watermark,
            inputMode: config.optiScalerInput.rawValue,
            addedFiles: addedFiles,
            backedUpFiles: backedUpFiles
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(manifest).write(to: binDir.appendingPathComponent(manifestFileName), options: .atomic)
        return manifest
    }

    public static func restore(gameDir: String, exePath: String? = nil) throws -> OptiScalerRestoreReport {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: gameDir, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let binDir = GameUpscalerScanner.resolveBinaryDirectory(gameRoot: rootURL, exePath: exePath)
        let manifestURL = binDir.appendingPathComponent(manifestFileName)
        let backupDir = binDir.appendingPathComponent(backupDirName, isDirectory: true)

        guard let mData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(OptiScalerDeploymentManifest.self, from: mData) else {
            return OptiScalerRestoreReport(
                binaryDir: binDir.path,
                wasDeployed: false,
                removedFiles: [],
                restoredFiles: [],
                sha256Verified: true
            )
        }

        var removed: [String] = []
        for name in manifest.addedFiles {
            let target = binDir.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
                removed.append(name)
            }
        }

        var restored: [String] = []
        var allVerified = true
        for rec in manifest.backedUpFiles {
            let src = backupDir.appendingPathComponent(rec.backupFileName)
            let dst = binDir.appendingPathComponent(rec.fileName)
            guard fm.fileExists(atPath: src.path) else {
                allVerified = false
                continue
            }
            try? fm.removeItem(at: dst)
            try fm.copyItem(at: src, to: dst)
            let data = try Data(contentsOf: dst, options: [.mappedIfSafe])
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if sha != rec.originalSHA256 {
                allVerified = false
                throw NSError(domain: "VulmetOptiScaler", code: 10, userInfo: [
                    NSLocalizedDescriptionKey: "Restore SHA-256 mismatch for \(rec.fileName): expected \(rec.originalSHA256), got \(sha)"
                ])
            }
            restored.append(rec.fileName)
        }

        try? fm.removeItem(at: backupDir)
        try? fm.removeItem(at: manifestURL)

        return OptiScalerRestoreReport(
            binaryDir: binDir.path,
            wasDeployed: true,
            removedFiles: removed,
            restoredFiles: restored,
            sha256Verified: allVerified
        )
    }
}
