import CryptoKit
import Foundation
import XCTest
@testable import VulmetKit

final class FSR4SupportTests: XCTestCase {

    // MARK: - 1. Multi-GPU Capability Tiering Matrix (Zero device_id Hardcoding)

    func testTier4RDNA4NativeFP8Classification() {
        let rdna4 = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceID: 0x0000, // Deliberately zero to prove zero device_id dependence
            deviceType: 2,
            deviceName: "AMD Radeon RX 9070 XT (RADV GFX1201)",
            minSubgroupSize: 32,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: true,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true,
            dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: true,
            hasShaderFloat8: true,
            hasShaderFloat8CooperativeMatrix: true
        )
        let d = VulkanFSR4CapabilityProbe.classify(rdna4)
        XCTAssertEqual(d.tier, .tier4FP8)
        XCTAssertEqual(d.recommendedModel, .fp8)
        XCTAssertTrue(d.mlfgSupported)
        XCTAssertTrue(d.shouldInjectByDefault)
    }

    func testTier3RDNA3DiscreteAndIntegratedClassification() {
        let rdna3Discrete = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceType: 2,
            deviceName: "AMD Radeon RX 7900 XTX (RADV NAVI31)",
            minSubgroupSize: 32,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: true,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true,
            dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: true,
            hasShaderFloat8: false,
            hasShaderFloat8CooperativeMatrix: false
        )
        let d1 = VulkanFSR4CapabilityProbe.classify(rdna3Discrete)
        XCTAssertEqual(d1.tier, .tier3INT8)
        XCTAssertEqual(d1.recommendedModel, .int8)
        XCTAssertFalse(d1.mlfgSupported)
        XCTAssertTrue(d1.shouldInjectByDefault)

        let rdna35IGPU = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceType: 1,
            deviceName: "AMD Radeon 890M (RADV GFX1150)",
            minSubgroupSize: 32,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: true,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true,
            dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: true,
            hasShaderFloat8: false,
            hasShaderFloat8CooperativeMatrix: false
        )
        let d2 = VulkanFSR4CapabilityProbe.classify(rdna35IGPU, allowIGPU: false)
        XCTAssertEqual(d2.tier, .tier3INT8)
        XCTAssertEqual(d2.recommendedModel, .int8Lite)
        XCTAssertFalse(d2.shouldInjectByDefault)
        XCTAssertTrue(VulkanFSR4CapabilityProbe.classify(rdna35IGPU, allowIGPU: true).shouldInjectByDefault)
    }

    func testTier2RDNA2Classification() {
        let rdna2 = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceID: 0x9999, // Deliberately arbitrary deviceID
            deviceType: 2,
            deviceName: "AMD Radeon RX 6750 GRE (RADV NAVI22)",
            minSubgroupSize: 32,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: true,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true,
            dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: false,
            hasShaderFloat8: false,
            hasShaderFloat8CooperativeMatrix: false
        )
        let d = VulkanFSR4CapabilityProbe.classify(rdna2)
        XCTAssertEqual(d.tier, .tier2INT8RDNA2)
        XCTAssertEqual(d.recommendedModel, .int8Rdna2)
        XCTAssertFalse(d.mlfgSupported)
        XCTAssertTrue(d.shouldInjectByDefault)
    }

    func testTier0AntiMisclassificationForVega20AndRDNA1AndPolaris() {
        // Vega 20 (GFX9): has hardware DP4A + FP16 + INT8, but Wave64-only and NO VRS -> MUST be Tier 0!
        let vega20 = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceType: 2,
            deviceName: "AMD Radeon VII (RADV VEGA20)",
            minSubgroupSize: 64,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: false,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true,
            dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: false,
            hasShaderFloat8: false,
            hasShaderFloat8CooperativeMatrix: false
        )
        XCTAssertEqual(VulkanFSR4CapabilityProbe.classify(vega20).tier, .tier0Unsupported)

        // RDNA 1 Navi 12/14 (GFX10.1): has hardware DP4A + FP16 + INT8 + Wave32, but NO VRS -> MUST be Tier 0!
        let navi14 = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceType: 2,
            deviceName: "AMD Radeon RX 5500 XT (RADV NAVI14)",
            minSubgroupSize: 32,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: false,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true,
            dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: false,
            hasShaderFloat8: false,
            hasShaderFloat8CooperativeMatrix: false
        )
        XCTAssertEqual(VulkanFSR4CapabilityProbe.classify(navi14).tier, .tier0Unsupported)

        // RDNA 1 Navi 10 (GFX10.1): no DP4A, no VRS -> Tier 0
        let navi10 = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceType: 2,
            deviceName: "AMD Radeon RX 5700 XT (RADV NAVI10)",
            minSubgroupSize: 32,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: false,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: false,
            dot4x8UnsignedAccelerated: false,
            hasShaderFloat16: true,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: false,
            hasShaderFloat8: false,
            hasShaderFloat8CooperativeMatrix: false
        )
        XCTAssertEqual(VulkanFSR4CapabilityProbe.classify(navi10).tier, .tier0Unsupported)

        // Polaris (GFX8): no FP16, no DP4A, Wave64 -> Tier 0
        let polaris = VulkanFSR4Capabilities(
            vendorID: 0x1002,
            deviceType: 2,
            deviceName: "AMD Radeon RX 580 (RADV POLARIS10)",
            minSubgroupSize: 64,
            maxSubgroupSize: 64,
            hasFragmentShadingRate: false,
            hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: false,
            dot4x8UnsignedAccelerated: false,
            hasShaderFloat16: false,
            hasShaderInt8: true,
            has8BitStorage: true,
            has16BitStorage: true,
            hasCooperativeMatrix: false,
            hasShaderFloat8: false,
            hasShaderFloat8CooperativeMatrix: false
        )
        XCTAssertEqual(VulkanFSR4CapabilityProbe.classify(polaris).tier, .tier0Unsupported)
    }

    // MARK: - 2. Game Directory FSR Sniffer & Dual-Mode Resolution

    func testGameScannerDetectsModularFSR31VsStaticUEGame() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-fsr4-scan-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // Case A: Modular FSR 3.1 game
        let fsr31Dir = tmp.appendingPathComponent("CyberGame", isDirectory: true)
        try fm.createDirectory(at: fsr31Dir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: fsr31Dir.appendingPathComponent("amd_fidelityfx_dx12.dll"))

        let pA = GameUpscalerScanner.scan(gameDir: fsr31Dir.path)
        XCTAssertEqual(pA.kind, .modularFSR31)
        XCTAssertEqual(pA.detectedModularFFXDLLs, ["amd_fidelityfx_dx12.dll"])

        // Case B: UE5 static FSR 3.0 + DLSS/XeSS game (Wukong layout)
        let ueDir = tmp.appendingPathComponent("WukongMock", isDirectory: true)
        let win64 = ueDir.appendingPathComponent("b1/Binaries/Win64", isDirectory: true)
        let dlssDir = ueDir.appendingPathComponent("Engine/Plugins/DLSS", isDirectory: true)
        try fm.createDirectory(at: win64, withIntermediateDirectories: true)
        try fm.createDirectory(at: dlssDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: dlssDir.appendingPathComponent("nvngx_dlss.dll"))

        let pB = GameUpscalerScanner.scan(gameDir: ueDir.path)
        XCTAssertEqual(pB.kind, .dlssOrXeSSOrStaticFSR)
        XCTAssertTrue(pB.isUnrealEngineLayout)
        XCTAssertEqual(
            URL(fileURLWithPath: pB.binaryDir).resolvingSymlinksInPath().path,
            win64.resolvingSymlinksInPath().path
        )

        let rdna2Probe = VulkanFSR4CapabilityProbe.classify(VulkanFSR4Capabilities(
            vendorID: 0x1002, deviceType: 2, deviceName: "RDNA2",
            minSubgroupSize: 32, maxSubgroupSize: 64,
            hasFragmentShadingRate: true, hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true, dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true, hasShaderInt8: true, has8BitStorage: true, has16BitStorage: true,
            hasCooperativeMatrix: false, hasShaderFloat8: false, hasShaderFloat8CooperativeMatrix: false
        ))
        XCTAssertEqual(GameUpscalerScanner.resolveEffectiveMode(config: .defaultEnabled, gameProfile: pA, probe: rdna2Probe), .native)
        XCTAssertEqual(GameUpscalerScanner.resolveEffectiveMode(config: .defaultEnabled, gameProfile: pB, probe: rdna2Probe), .optiscaler)
        XCTAssertEqual(GameUpscalerScanner.resolveEffectiveMode(config: .disabled, gameProfile: pA, probe: rdna2Probe), .disabled)
    }

    // MARK: - 3. Environment Generation & Tier 0 Safe Skip

    func testFSR4EnvironmentBuilderTier2AndTier0() {
        let rdna2 = VulkanFSR4CapabilityProbe.classify(VulkanFSR4Capabilities(
            vendorID: 0x1002, deviceType: 2, deviceName: "RDNA2",
            minSubgroupSize: 32, maxSubgroupSize: 64,
            hasFragmentShadingRate: true, hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true, dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true, hasShaderInt8: true, has8BitStorage: true, has16BitStorage: true,
            hasCooperativeMatrix: false, hasShaderFloat8: false, hasShaderFloat8CooperativeMatrix: false
        ))
        let cfg = FSR4Config(mode: .optiscaler, model: .auto, mlfg: .auto, watermark: true, optiScalerProxy: .winmm)
        let inj = FSR4EnvironmentBuilder.build(config: cfg, probe: rdna2, effectiveMode: .optiscaler, providerAmdxcffx64Path: "/tmp/amdxcffx64.dll")
        XCTAssertEqual(inj.env["FSR4_UPGRADE"], "1")
        XCTAssertEqual(inj.env["FSR4_MODEL"], "int8_rdna2")
        XCTAssertEqual(inj.env["MLFG_UPGRADE"], "0")
        XCTAssertEqual(inj.env["PROTON_FSR4_INDICATOR"], "1")
        XCTAssertEqual(inj.env["MLSR-WATERMARK"], "1")
        XCTAssertEqual(inj.dllOverrides["amdxc64"], "n,b")
        XCTAssertEqual(inj.dllOverrides["winmm"], "n,b")

        let polaris = VulkanFSR4CapabilityProbe.classify(VulkanFSR4Capabilities(
            vendorID: 0x1002, deviceType: 2, deviceName: "Polaris",
            minSubgroupSize: 64, maxSubgroupSize: 64,
            hasFragmentShadingRate: false, hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: false, dot4x8UnsignedAccelerated: false,
            hasShaderFloat16: false, hasShaderInt8: true, has8BitStorage: true, has16BitStorage: true,
            hasCooperativeMatrix: false, hasShaderFloat8: false, hasShaderFloat8CooperativeMatrix: false
        ))
        let skipped = FSR4EnvironmentBuilder.build(config: cfg, probe: polaris, effectiveMode: .optiscaler)
        XCTAssertEqual(skipped.effectiveMode, .disabled)
        XCTAssertTrue(skipped.env.isEmpty)
        XCTAssertTrue(skipped.dllOverrides.isEmpty)
    }

    // MARK: - 4. Reversible OptiScaler Apply & Byte-Exact SHA-256 Restore

    func testOptiScalerReversibleApplyAndByteExactRestore() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-opti-rev-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // Mock supportDir with OptiScaler & FSR4Shim layers
        let supportDir = tmp.appendingPathComponent("Support", isDirectory: true)
        let optiLayer = supportDir.appendingPathComponent("Layers/OptiScaler/v0.9.5", isDirectory: true)
        try fm.createDirectory(at: optiLayer, withIntermediateDirectories: true)
        for name in ["OptiScaler.dll", "amd_fidelityfx_dx12.dll", "amd_fidelityfx_upscaler_dx12.dll", "amd_fidelityfx_framegeneration_dx12.dll", "fakenvapi.dll"] {
            try Data("mock-\(name)".utf8).write(to: optiLayer.appendingPathComponent(name))
        }
        let optiMeta = """
        {"kind":"optiscaler","version":"v0.9.5","path":"\(optiLayer.path)","installed_at":1}
        """
        try optiMeta.write(to: supportDir.appendingPathComponent("Layers/OptiScaler/current.json"), atomically: true, encoding: .utf8)

        // Mock game directory with one pre-existing DLL that gets overwritten (must be restored byte-for-byte!)
        let gameDir = tmp.appendingPathComponent("MockGame", isDirectory: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        let origBytes = Data("ORIGINAL-GAME-FFX-BYTES-1234567890".utf8)
        let origFFX = gameDir.appendingPathComponent("amd_fidelityfx_dx12.dll")
        try origBytes.write(to: origFFX)
        let untouchedGameExe = gameDir.appendingPathComponent("Game.exe")
        try Data("GAME-EXE".utf8).write(to: untouchedGameExe)

        let rdna2 = VulkanFSR4CapabilityProbe.classify(VulkanFSR4Capabilities(
            vendorID: 0x1002, deviceType: 2, deviceName: "RDNA2",
            minSubgroupSize: 32, maxSubgroupSize: 64,
            hasFragmentShadingRate: true, hasShaderIntegerDotProduct: true,
            dot4x8SignedAccelerated: true, dot4x8UnsignedAccelerated: true,
            hasShaderFloat16: true, hasShaderInt8: true, has8BitStorage: true, has16BitStorage: true,
            hasCooperativeMatrix: false, hasShaderFloat8: false, hasShaderFloat8CooperativeMatrix: false
        ))

        let cfg = FSR4Config(mode: .optiscaler, model: .int8Rdna2, mlfg: .off, watermark: true, optiScalerInput: .xess, optiScalerProxy: .dxgi)
        let manifest = try OptiScalerDeploymentManager.apply(gameDir: gameDir.path, supportDir: supportDir, config: cfg, probe: rdna2)

        XCTAssertEqual(manifest.proxyDLL, "dxgi.dll")
        XCTAssertEqual(manifest.effectiveModel, "int8_rdna2")
        XCTAssertEqual(manifest.backedUpFiles.map(\.fileName), ["amd_fidelityfx_dx12.dll"])
        XCTAssertTrue(fm.fileExists(atPath: gameDir.appendingPathComponent("dxgi.dll").path))
        XCTAssertTrue(fm.fileExists(atPath: gameDir.appendingPathComponent("OptiScaler.ini").path))
        let ini = try String(contentsOf: gameDir.appendingPathComponent("OptiScaler.ini"))
        XCTAssertTrue(ini.contains("Fsr4ForceEnableInt8=2"))
        XCTAssertTrue(ini.contains("Fsr4EnableWatermark=true"))

        // Simulate runtime OptiScaler.log generated during gameplay
        try Data("log".utf8).write(to: gameDir.appendingPathComponent("OptiScaler.log"))

        // Restore and assert zero residuals + byte-exact restoration
        let report = try OptiScalerDeploymentManager.restore(gameDir: gameDir.path)
        XCTAssertTrue(report.wasDeployed)
        XCTAssertTrue(report.sha256Verified)
        XCTAssertEqual(report.restoredFiles, ["amd_fidelityfx_dx12.dll"])
        XCTAssertEqual(try Data(contentsOf: origFFX), origBytes)

        let remaining = try fm.contentsOfDirectory(atPath: gameDir.path).sorted()
        XCTAssertEqual(remaining, ["Game.exe", "amd_fidelityfx_dx12.dll"])
    }

    // MARK: - 5. CLI Parsing Coverage for FSR 4 Commands

    func testCLICommandParsingForFSR4() throws {
        let p = try VulmetCLICommand.parse(["probe-fsr4", "--allow-igpu", "--json"])
        XCTAssertEqual(p, .probeFSR4(accelvkDir: nil, allowIGPU: true, json: true))

        let st = try VulmetCLICommand.parse(["fsr4", "status", "--json"])
        XCTAssertEqual(st, .fsr4Status(accelvkDir: nil, json: true))

        let prep = try VulmetCLICommand.parse(["fsr4", "prepare", "--proxy", "http://127.0.0.1:7890", "--force", "--json"])
        XCTAssertEqual(prep, .fsr4Prepare(accelvkDir: nil, proxyURL: "http://127.0.0.1:7890", customAmdxcffxURL: nil, customAmdxcffxPath: nil, force: true, json: true))

        let app = try VulmetCLICommand.parse(["fsr4", "apply", "/tmp/game", "--fsr4-model", "int8_rdna2", "--fsr4-watermark", "--optiscaler-proxy", "winmm", "--json"])
        if case let .fsr4Apply(target, cfg, _, json) = app {
            XCTAssertEqual(target, "/tmp/game")
            XCTAssertEqual(cfg.model, .int8Rdna2)
            XCTAssertTrue(cfg.watermark)
            XCTAssertEqual(cfg.optiScalerProxy, .winmm)
            XCTAssertTrue(json)
        } else {
            XCTFail("Expected fsr4Apply")
        }

        let ex = try VulmetCLICommand.parse([
            "exec", "--prefix", "DailyApps", "--exe", "/tmp/g.exe",
            "--fsr4-mode", "optiscaler", "--fsr4-model", "int8_rdna2", "--fsr4-watermark"
        ])
        if case let .exec(opts, _) = ex {
            XCTAssertEqual(opts.fsr4?.mode, .optiscaler)
            XCTAssertEqual(opts.fsr4?.model, .int8Rdna2)
            XCTAssertEqual(opts.fsr4?.watermark, true)
        } else {
            XCTFail("Expected exec")
        }
    }
}
