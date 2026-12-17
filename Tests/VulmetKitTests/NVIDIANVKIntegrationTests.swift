import XCTest
@testable import VulmetKit

final class NVIDIANVKIntegrationTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-nvk-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Helpers

    private func makeMockProvider(
        name: String = "provider",
        includeD3D12: Bool = true,
        includeDLSS: Bool = true,
        wineChildOptions: Int = 1,
        versionFile: String? = "v3.4.1-nvk",
        omitFile: String? = nil,
        brokenMoltenAlias: Bool = false,
        runtimeID: String = "nvk-wine-provider-abc123def456"
    ) throws -> URL {
        let fm = FileManager.default
        let root = tempRoot.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("dxvk/x64"), withIntermediateDirectories: true)

        func write(_ rel: String, _ content: String) throws {
            guard rel != omitFile else { return }
            let url = root.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }

        try write("lib/libnvk_wine.dylib", "MOCK_NVK_WINE_DYLIB")
        try write("lib/libnvk_renderer.dylib", "MOCK_NVK_RENDERER_DYLIB")
        try write("bin/nvk-runtime", "#!/bin/sh\necho PASS\n")
        try write("dxvk/x64/d3d11.dll", "MOCK_NVK_DXVK_D3D11_X64")
        try write("dxvk/x64/dxgi.dll", "MOCK_NVK_DXVK_DXGI_X64")

        if omitFile != "lib/libMoltenVK.dylib" {
            let alias = root.appendingPathComponent("lib/libMoltenVK.dylib")
            if brokenMoltenAlias {
                try Data("WRONG_MOLTENVK".utf8).write(to: alias)
            } else {
                try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: "libnvk_wine.dylib")
            }
        }

        if includeD3D12 {
            try write("vkd3d/x64/d3d12.dll", "MOCK_NVK_VKD3D_D3D12_X64")
            try write("vkd3d/x64/d3d12core.dll", "MOCK_NVK_VKD3D_D3D12CORE_X64")
        }
        if includeDLSS {
            try write("dlss/x64/nvapi64.dll", "MOCK_NVK_NVAPI64_X64")
            try write("dlss/x64/nvngx.dll", "MOCK_NVK_NVNGX_X64")
            try write("dlss/x64/_nvngx.dll", "MOCK_NVK_UNDERSCORE_NVNGX_X64")
        }

        var manifest: [String: Any] = [
            "schema_version": 1,
            "kind": "provider",
            "runtime_id": runtimeID,
            "platform": ["os": "macos", "arch": "x86_64", "minimum_macos": "15.5"],
            "entry": ["path": "lib/libnvk_wine.dylib", "sha256": "deadbeef"],
            "renderer": ["path": "lib/libnvk_renderer.dylib", "sha256": "cafebabe"],
            "dxvk": ["version": "3.2+nvk-hud", "modified": true],
            "presentation": ["wine_child_options": wineChildOptions, "hdr": false],
            "launch_defaults": [
                "DXVK_CONFIG": "dxvk.enableDescriptorBuffer = False",
                "DXVK_HUD": "devinfo,fps,frametimes,scale=1.25",
                "WINEDLLOVERRIDES": "d3d11,dxgi=n",
            ],
        ]
        if includeD3D12 {
            manifest["vkd3d"] = ["version": "3.1", "fork_version": "3.1-nvk.2"]
        }
        if includeDLSS {
            manifest["dlss"] = ["nvapi_version": "0.9.2", "ngx_version": "610.57.04"]
        }
        if omitFile != "nvk-wine-runtime.json" {
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: root.appendingPathComponent("nvk-wine-runtime.json"))
        }
        if let versionFile {
            try Data((versionFile + "\n").utf8).write(to: root.appendingPathComponent("VERSION"))
        }
        return root
    }

    private func makeMockGPU(
        name: String,
        vendorIDHex: String,
        isDefault: Bool,
        isAMDRDNA: Bool = false
    ) -> NativeGPUProbeInfo {
        NativeGPUProbeInfo(
            name: name,
            vendorIDHex: vendorIDHex,
            deviceIDHex: "0x1f08",
            registryID: 1,
            isDefault: isDefault,
            hasUnifiedMemory: false,
            recommendedMaxWorkingSetSize: 8 * 1024 * 1024 * 1024,
            currentAllocatedSize: 0,
            maxBufferLength: 1024 * 1024 * 1024,
            apple7: false,
            apple8: false,
            apple9: false,
            common3: true,
            mac2: true,
            metal3: true,
            metal4: false,
            argumentBuffersTier: 2,
            readWriteTextureTier: 2,
            supportsResidencySet: false,
            supportsPlacementSparse: false,
            supportsRaytracing: false,
            supportsRaytracingFromRender: false,
            supportsDynamicLibraries: true,
            supportsFunctionPointers: true,
            supportsBarycentricCoordinates: false,
            atDrawBoundary: false,
            atDispatchBoundary: false,
            atBlitBoundary: false,
            atStageBoundary: false,
            spatialScaler: false,
            temporalScaler: false,
            binaryArchiveSupported: true,
            binaryArchiveError: "",
            isAMDRDNA: isAMDRDNA
        )
    }

    // MARK: - 1. Provider Directory Inspection & Dual-Layer Readiness

    func testProviderInspectionCoversMissingIncompleteLegacyD3D11FullAndDriverGate() throws {
        let driverLoaded = NVIDIADriverDetection(
            hasNVIDIAGPU: true,
            nvAccelLoaded: true,
            nvrmLoaded: true,
            acceleratorClass: "NVAccel",
            metalPluginName: "NVMTLDriver",
            gpuName: "NVIDIA GeForce RTX 4070"
        )
        let driverAbsent = NVIDIADriverDetection(
            hasNVIDIAGPU: true,
            nvAccelLoaded: false,
            nvrmLoaded: false,
            gpuName: "NVIDIA GeForce RTX 4070"
        )

        // Case A: Missing provider
        let missing = NVIDIANVKProviderInspector.inspect(
            systemRoot: tempRoot.appendingPathComponent("does-not-exist").path,
            managedLayerRoot: nil,
            driverDetection: driverLoaded
        )
        XCTAssertEqual(missing.readiness, .providerMissing)
        XCTAssertFalse(missing.isDiskProviderValid)
        XCTAssertFalse(missing.isUsableForLaunch)

        // Case B: Incomplete provider (missing libnvk_renderer.dylib)
        let incompleteDir = try makeMockProvider(name: "incomplete", omitFile: "lib/libnvk_renderer.dylib")
        let incomplete = NVIDIANVKProviderInspector.inspect(
            systemRoot: incompleteDir.path,
            driverDetection: driverLoaded
        )
        if case let .providerIncomplete(missingFiles) = incomplete.readiness {
            XCTAssertTrue(missingFiles.contains("lib/libnvk_renderer.dylib"))
        } else {
            XCTFail("Expected .providerIncomplete, got \(incomplete.readiness)")
        }
        XCTAssertFalse(incomplete.isUsableForLaunch)

        // Case C: Broken libMoltenVK.dylib alias (must resolve to libnvk_wine.dylib)
        let badAliasDir = try makeMockProvider(name: "bad-alias", brokenMoltenAlias: true)
        let badAlias = NVIDIANVKProviderInspector.inspect(
            systemRoot: badAliasDir.path,
            driverDetection: driverLoaded
        )
        if case let .providerIncomplete(missingFiles) = badAlias.readiness {
            XCTAssertTrue(missingFiles.contains(where: { $0.contains("libMoltenVK.dylib") }))
        } else {
            XCTFail("Expected broken alias to fail validation")
        }

        // Case D: Older D3D11-only provider (no vkd3d / no dlss)
        let d3d11Dir = try makeMockProvider(
            name: "old-d3d11",
            includeD3D12: false,
            includeDLSS: false,
            versionFile: "v2.5-nvk"
        )
        let d3d11 = NVIDIANVKProviderInspector.inspect(
            systemRoot: d3d11Dir.path,
            driverDetection: driverLoaded,
            latestUpstreamTag: "v3.4.1-nvk"
        )
        XCTAssertEqual(d3d11.readiness, .ready)
        XCTAssertTrue(d3d11.supportsDXVK)
        XCTAssertFalse(d3d11.supportsD3D12)
        XCTAssertFalse(d3d11.supportsDLSS)
        XCTAssertFalse(d3d11.has32BitDXVK)
        XCTAssertTrue(d3d11.hasUpstreamUpdate)

        // Case E: Provider with DLSS files but missing wine_child_options=1 gate -> DLSS must stay disabled
        let noChildOptsDir = try makeMockProvider(name: "no-child-opts", includeD3D12: true, includeDLSS: true, wineChildOptions: 0)
        let noChildOpts = NVIDIANVKProviderInspector.inspect(
            systemRoot: noChildOptsDir.path,
            driverDetection: driverLoaded
        )
        XCTAssertTrue(noChildOpts.supportsD3D12)
        XCTAssertFalse(noChildOpts.supportsDLSS)

        // Case F: Complete provider + loaded kernel driver -> READY
        let fullDir = try makeMockProvider(name: "full-341", includeD3D12: true, includeDLSS: true, wineChildOptions: 1)
        let fullReady = NVIDIANVKProviderInspector.inspect(
            systemRoot: fullDir.path,
            driverDetection: driverLoaded,
            latestUpstreamTag: "v3.4.1-nvk"
        )
        XCTAssertEqual(fullReady.readiness, .ready)
        XCTAssertTrue(fullReady.isUsableForLaunch)
        XCTAssertTrue(fullReady.supportsDXVK)
        XCTAssertTrue(fullReady.supportsD3D12)
        XCTAssertTrue(fullReady.supportsDLSS)
        XCTAssertEqual(fullReady.dxvkVersion, "3.2+nvk-hud")
        XCTAssertEqual(fullReady.vkd3dVersion, "3.1-nvk.2")
        XCTAssertEqual(fullReady.nvapiVersion, "0.9.2")
        XCTAssertEqual(fullReady.ngxVersion, "610.57.04")
        XCTAssertFalse(fullReady.hasUpstreamUpdate)

        // Case G: Dual-layer anti-false-ready gate: files exist on disk, but NVAccel/NVRM NOT loaded -> .driverNotLoaded
        let falseReadyGuard = NVIDIANVKProviderInspector.inspect(
            systemRoot: fullDir.path,
            driverDetection: driverAbsent
        )
        XCTAssertEqual(falseReadyGuard.readiness, .driverNotLoaded)
        XCTAssertTrue(falseReadyGuard.isDiskProviderValid)
        XCTAssertFalse(falseReadyGuard.isUsableForLaunch)
    }

    func testUpstreamAssetMatchingStrictlyAcceptsUserSpaceProviderAndRejectsKextPackages() {
        XCTAssertTrue(LayerCatalog.matchesArchiveAsset(kind: .nvidiaNVK, assetName: "wine-nvk-provider-3.4.1-nvk-dxvk-3.2.tar.gz"))
        XCTAssertTrue(LayerCatalog.matchesArchiveAsset(kind: .nvidiaNVK, assetName: "wine-nvk-provider-3.0-nvk.tar.gz"))
        // Never match full kernel driver packages or ARM scripts
        XCTAssertFalse(LayerCatalog.matchesArchiveAsset(kind: .nvidiaNVK, assetName: "nvidia-macos-driver-3.4.1-nvk.tar.gz"))
        XCTAssertFalse(LayerCatalog.matchesArchiveAsset(kind: .nvidiaNVK, assetName: "nvidia-arm-scripts-3.4.1.tar.gz"))
        XCTAssertFalse(LayerCatalog.matchesArchiveAsset(kind: .nvidiaNVK, assetName: "SHA256SUMS"))

        let shaText = """
        b40956b826e8cd3f4d40f028aa57a1ef48026c08ecab8fa8469a78c702ec4183  nvidia-macos-driver-3.4.1-nvk.tar.gz
        c2c4be236cfb3a3810f1ba6685b5a62ce29ca25d0409a39e35915105546ffd71  wine-nvk-provider-3.4.1-nvk-dxvk-3.2.tar.gz
        """
        XCTAssertEqual(
            LayerCatalog.parseSha256(from: shaText, expectedFilename: "wine-nvk-provider-3.4.1-nvk-dxvk-3.2.tar.gz"),
            "c2c4be236cfb3a3810f1ba6685b5a62ce29ca25d0409a39e35915105546ffd71"
        )
    }

    // MARK: - 2. Multi-GPU Backend Auto-Selection & Zero AccelVK Coupling

    func testBackendAutoSelectionAcrossAMDOnlyNVIDIAOnlyAndMultiGPUConfigurations() {
        let amdGPU = makeMockGPU(name: "AMD Radeon RX 6900 XT", vendorIDHex: "0x1002", isDefault: true, isAMDRDNA: true)
        let nvGPU = makeMockGPU(name: "NVIDIA GeForce RTX 4060", vendorIDHex: "0x10de", isDefault: true)
        let intelIGPU = makeMockGPU(name: "Intel UHD Graphics 630", vendorIDHex: "0x8086", isDefault: false)

        let rdnaYes = AMDRDNADetection(isAMDRDNA: true, acceleratorClass: "AMDRadeonX6000_AMDNavyFlounderGraphicsAccelerator")
        let rdnaNo = AMDRDNADetection(isAMDRDNA: false)
        let nvLoaded = HardwareProbe.detectNVIDIADriver(
            classNames: ["NVAccel"],
            pluginNames: ["NVMTLDriver"],
            serviceNames: ["NVAccel", "NVRM"],
            gpus: [nvGPU]
        )
        XCTAssertTrue(nvLoaded.hasNVIDIAGPU)
        XCTAssertTrue(nvLoaded.driverLoaded)

        // AMD-only host: always selects AccelVK when installed
        let amdVendor = HardwareProbe.preferredDiscreteGPUVendor(gpus: [amdGPU], rdna: rdnaYes, nvidia: NVIDIADriverDetection())
        XCTAssertEqual(amdVendor, "0x1002")
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: true,
                accelVKInstalled: true,
                d3dMetalAvailable: false,
                hasNVIDIAGPU: false,
                nvidiaNVKReady: false,
                preferredDiscreteVendor: amdVendor
            ),
            .accelvk
        )

        // Pure NVIDIA host (NO AccelVK installed!): auto-selects nvidiaNVK without requiring AccelVK
        let nvVendor = HardwareProbe.preferredDiscreteGPUVendor(gpus: [intelIGPU, nvGPU], rdna: rdnaNo, nvidia: nvLoaded)
        XCTAssertEqual(nvVendor, "0x10de")
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: false,
                accelVKInstalled: false,
                d3dMetalAvailable: false,
                hasNVIDIAGPU: true,
                nvidiaNVKReady: true,
                preferredDiscreteVendor: nvVendor
            ),
            .nvidiaNVK
        )
        let pureNVCompat = BackendCompatibility.resolve(
            containerKind: .wine,
            requested: GraphicsBackendKind.nvidiaNVK.rawValue,
            installedLayers: [GraphicsBackendKind.nvidiaNVK.rawValue],
            d3dMetalAvailable: false
        )
        XCTAssertEqual(pureNVCompat.effective, .nvidiaNVK)
        XCTAssertEqual(pureNVCompat.allowed, [.nvidiaNVK, .wine])
        XCTAssertNil(pureNVCompat.warning)

        // NVIDIA GPU present, but NVK not ready (driver not loaded): must NOT auto-select NVK
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: false,
                accelVKInstalled: false,
                d3dMetalAvailable: false,
                hasNVIDIAGPU: true,
                nvidiaNVKReady: false,
                preferredDiscreteVendor: "0x10de"
            ),
            .wine
        )

        // Dual discrete GPU (AMD + NVIDIA): default active GPU breaks tie cleanly
        let amdSecondary = makeMockGPU(name: "AMD Radeon RX 6600", vendorIDHex: "0x1002", isDefault: false, isAMDRDNA: true)
        let dualPrefNV = HardwareProbe.preferredDiscreteGPUVendor(gpus: [amdSecondary, nvGPU], rdna: rdnaYes, nvidia: nvLoaded)
        XCTAssertEqual(dualPrefNV, "0x10de")
        XCTAssertEqual(
            LayerCatalog.defaultGraphicsBackend(
                hasAMDRDNA: true,
                accelVKInstalled: true,
                d3dMetalAvailable: false,
                hasNVIDIAGPU: true,
                nvidiaNVKReady: true,
                preferredDiscreteVendor: dualPrefNV
            ),
            .nvidiaNVK
        )
    }

    // MARK: - 3. Legacy Config JSON Backward Compatibility

    func testLegacyConfigsWithoutNVKFieldsDecodeCleanlyAndPreserveDefaults() throws {
        let legacyLibraryJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "title": "Legacy AccelVK Game",
          "category": "game",
          "exePath": "C:\\\\Game\\\\game.exe",
          "winePrefix": "/tmp/prefix",
          "graphicsBackend": "accelvk",
          "options": {
            "msync": true,
            "esync": false,
            "hud": false
          }
        }
        """
        let record = try JSONDecoder().decode(VulmetLibraryRecord.self, from: Data(legacyLibraryJSON.utf8))
        XCTAssertEqual(record.graphicsBackend, "accelvk")
        XCTAssertFalse(record.options.nvkNativeHUD)
        XCTAssertFalse(record.options.nvkDLSSEnabled)
        XCTAssertTrue(record.options.nvkMacDrvInputShimEnabled)

        let legacyPrefixMeta: [String: Any] = ["font_mode": "noto", "accelvk_emulate_tiled_resources": false]
        XCTAssertNil(ContainerNVKPolicy.resolvePreferredBackend(metadata: legacyPrefixMeta))
        XCTAssertFalse(ContainerNVKPolicy.resolveNativeHUD(metadata: legacyPrefixMeta))
        XCTAssertFalse(ContainerNVKPolicy.resolveDLSSEnabled(metadata: legacyPrefixMeta))
        XCTAssertTrue(ContainerNVKPolicy.resolveMacDrvInputShimEnabled(metadata: legacyPrefixMeta))
    }

    // MARK: - 4. NVK Environment Matrix, Isolation & Zero Contamination

    func testNVKEnvironmentMatrixBlocksAMDShimMangoHudMoltenVKAndIsolatesHostMesaCache() throws {
        let nvkRoot = try makeMockProvider(name: "nvk-env-provider", includeD3D12: true, includeDLSS: true)
        let amdShimDir = tempRoot.appendingPathComponent("AMDShim", isDirectory: true)
        try FileManager.default.createDirectory(
            at: amdShimDir.appendingPathComponent("x86_64-windows"),
            withIntermediateDirectories: true
        )
        try Data("MOCK_AGS".utf8).write(to: amdShimDir.appendingPathComponent("x86_64-windows/amd_ags_x64.dll"))

        let nvkMesaCache = tempRoot.appendingPathComponent("mesa-shader-cache-nvk", isDirectory: true)
        let nvkVKD3DCache = tempRoot.appendingPathComponent("vkd3d-proton-nvk", isDirectory: true)
        let shimDylib = "/tmp/libvulmet_macdrv_input.dylib"

        // Simulate dirty host environment leaking NVMTLDriver Mesa cache, MangoHud, and MoltenVK paths
        let dirtyHostBaseEnv: [String: String] = [
            "MESA_SHADER_CACHE_DIR": "/tmp/host-nvmtl-leaked-cache",
            "MESA_SHADER_CACHE_DISABLE": "1",
            "MESA_GLSL_CACHE_DIR": "/tmp/host-glsl-leaked",
            "MANGOHUD": "1",
            "MANGOHUD_CONFIG": "fps,gpu_temp",
            "VK_INSTANCE_LAYERS": "VK_LAYER_MANGOHUD_overlay_x86_64:VK_LAYER_MESA_overlay",
            "VK_ADD_LAYER_PATH": "/tmp/mangohud-layer",
            "RADV_DEBUG": "all",
            "DYLD_FALLBACK_LIBRARY_PATH": "/usr/local/lib/moltenvk:/opt/custom/lib",
            "DYLD_LIBRARY_PATH": "/opt/bad/moltenvk:/opt/keep/lib",
        ]

        // Case 1: Full NVK with D3D12 + DLSS ON + Native HUD ON + MacDrvInputShim ON
        let envFull = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .nvidiaNVK,
            wineRoot: "/opt/wine",
            frameworksDir: "/opt/wine-frameworks",
            prefixPath: "/tmp/nvk-prefix",
            accelVKDir: "/tmp/should-be-ignored-accelvk",
            vkd3dCacheDir: nvkVKD3DCache.path,
            mesaShaderCacheDir: nvkMesaCache.path,
            baseEnv: dirtyHostBaseEnv,
            hudSettings: HUDLaunchSettings(backend: .mangohud, mode: .detailed),
            amdShimDir: amdShimDir.path,
            macDrvInputShimPath: shimDylib,
            nvkProviderDir: nvkRoot.path,
            nvkSupportsD3D12: true,
            nvkSupportsDLSS: true,
            nvkNativeHUDEnabled: true,
            nvkDLSSEnabled: true,
            nvkMacDrvInputShimEnabled: true
        ))

        // Verify scoped DYLD_LIBRARY_PATH points to <nvkRoot>/lib first & strips MoltenVK
        let expectedNVKLib = nvkRoot.appendingPathComponent("lib").path
        XCTAssertTrue(envFull["DYLD_LIBRARY_PATH"]?.hasPrefix(expectedNVKLib) == true)
        XCTAssertFalse(envFull["DYLD_LIBRARY_PATH"]?.lowercased().contains("moltenvk") == true)
        XCTAssertFalse(envFull["DYLD_FALLBACK_LIBRARY_PATH"]?.lowercased().contains("moltenvk") == true)
        XCTAssertTrue(envFull["DYLD_FALLBACK_LIBRARY_PATH"]?.contains(expectedNVKLib) == true)

        // Verify WOW64-safe `n,b` overrides including D3D12 + DLSS, and ZERO AMDShim
        let overrides = envFull["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(overrides.contains("d3d11=n,b"))
        XCTAssertTrue(overrides.contains("dxgi=n,b"))
        XCTAssertTrue(overrides.contains("d3d12=n,b"))
        XCTAssertTrue(overrides.contains("d3d12core=n,b"))
        XCTAssertTrue(overrides.contains("nvapi64=n,b"))
        XCTAssertTrue(overrides.contains("nvngx=n,b"))
        XCTAssertTrue(overrides.contains("_nvngx=n,b"))
        XCTAssertFalse(overrides.contains("amd_ags_x64"))
        XCTAssertFalse(overrides.contains("atiadlxx"))
        XCTAssertFalse(overrides.contains("atiadlxy"))
        XCTAssertFalse((envFull["WINEDLLPATH"] ?? "").contains("AMDShim"))

        // Verify ZERO MangoHud / Mesa Overlay / RADV leakage
        XCTAssertNil(envFull["MANGOHUD"])
        XCTAssertNil(envFull["MANGOHUD_CONFIG"])
        XCTAssertNil(envFull["MANGOHUD_CONFIGFILE"])
        XCTAssertNil(envFull["VK_INSTANCE_LAYERS"])
        XCTAssertNil(envFull["VK_ADD_LAYER_PATH"])
        XCTAssertNil(envFull["VK_LAYER_MESA_OVERLAY_CONFIG"])
        XCTAssertNil(envFull["RADV_DEBUG"])

        // Verify upstream NVK protocol env vars
        XCTAssertEqual(envFull["DXVK_CONFIG"], "dxvk.enableDescriptorBuffer = False")
        XCTAssertEqual(envFull["VKD3D_CONFIG"], "nodxr")
        XCTAssertEqual(envFull["DXVK_ENABLE_NVAPI"], "1")
        XCTAssertEqual(envFull["WINE_NVK_EXPERIMENTAL"], "dlss")
        XCTAssertEqual(envFull["NVK_EXPERIMENTAL"], "dlss")
        XCTAssertEqual(envFull["WINE_NVK_HUD"], "fps,frametimes")
        XCTAssertEqual(envFull["NVK_HUD"], "fps,frametimes")
        XCTAssertEqual(envFull["DXVK_HUD"], "0")
        XCTAssertEqual(envFull["WINEMSYNC"], "1")

        // Verify shader cache isolation from host NVMTLDriver
        XCTAssertEqual(envFull["MESA_SHADER_CACHE_DIR"], nvkMesaCache.path)
        XCTAssertNil(envFull["MESA_SHADER_CACHE_DISABLE"])
        XCTAssertNil(envFull["MESA_GLSL_CACHE_DIR"])
        XCTAssertEqual(envFull["VKD3D_SHADER_CACHE_PATH"], nvkVKD3DCache.path)

        // Verify MacDrvInputShim injected when enabled
        XCTAssertEqual(envFull["DYLD_INSERT_LIBRARIES"], shimDylib)

        // Case 2: D3D11-only provider with DLSS requested (must stay gated off!), HUD OFF, MacDrvInputShim OFF
        let envGated = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .nvidiaNVK,
            wineRoot: "/opt/wine",
            prefixPath: "/tmp/nvk-prefix",
            mesaShaderCacheDir: nvkMesaCache.path,
            macDrvInputShimPath: shimDylib,
            nvkProviderDir: nvkRoot.path,
            nvkSupportsD3D12: false,
            nvkSupportsDLSS: false,
            nvkNativeHUDEnabled: false,
            nvkDLSSEnabled: true,
            nvkMacDrvInputShimEnabled: false
        ))
        let gatedOverrides = envGated["WINEDLLOVERRIDES"] ?? ""
        XCTAssertTrue(gatedOverrides.contains("d3d11=n,b"))
        XCTAssertTrue(gatedOverrides.contains("dxgi=n,b"))
        XCTAssertFalse(gatedOverrides.contains("d3d12"))
        XCTAssertFalse(gatedOverrides.contains("nvapi64"))
        XCTAssertFalse(gatedOverrides.contains("nvngx"))
        XCTAssertNil(envGated["VKD3D_CONFIG"])
        XCTAssertEqual(envGated["DXVK_ENABLE_NVAPI"], "0")
        XCTAssertNil(envGated["WINE_NVK_EXPERIMENTAL"])
        XCTAssertNil(envGated["NVK_EXPERIMENTAL"])
        XCTAssertEqual(envGated["WINE_NVK_HUD"], "0")
        XCTAssertEqual(envGated["NVK_HUD"], "0")
        XCTAssertEqual(envGated["DXVK_HUD"], "0")
        XCTAssertNil(envGated["DYLD_INSERT_LIBRARIES"])
    }

    func testIsolatedNVKRuntimeBuilderReplacesMoltenVKWithNVKSymlink() throws {
        let fm = FileManager.default
        let wineRoot = tempRoot.appendingPathComponent("WineMock", isDirectory: true)
        try fm.createDirectory(at: wineRoot.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createDirectory(at: wineRoot.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try fm.createDirectory(at: wineRoot.appendingPathComponent("lib64"), withIntermediateDirectories: true)
        let runner = wineRoot.appendingPathComponent("bin/wine")
        try Data("#!/bin/sh\n".utf8).write(to: runner)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runner.path)
        try Data("OLD_MOLTENVK".utf8).write(to: wineRoot.appendingPathComponent("lib/libMoltenVK.dylib"))

        let nvkRoot = try makeMockProvider(name: "nvk-iso-provider")
        let cacheBase = tempRoot.appendingPathComponent("RuntimeCache", isDirectory: true)
        let iso = try IsolatedAccelVKRuntimeBuilder.prepareForNVK(
            sourceWineRoot: wineRoot.path,
            sourceRunner: runner.path,
            sourceFrameworksDir: nil,
            nvkProviderDir: nvkRoot.path,
            cacheBaseDir: cacheBase
        )

        let expectedTarget = nvkRoot.appendingPathComponent("lib/libnvk_wine.dylib").path
        let libLink = try fm.destinationOfSymbolicLink(atPath: URL(fileURLWithPath: iso.wineRoot).appendingPathComponent("lib/libMoltenVK.dylib").path)
        let lib64Link = try fm.destinationOfSymbolicLink(atPath: URL(fileURLWithPath: iso.wineRoot).appendingPathComponent("lib64/libMoltenVK.dylib").path)
        XCTAssertEqual(libLink, expectedTarget)
        XCTAssertEqual(lib64Link, expectedTarget)
    }

    // MARK: - 5. Backend Switching DLL & NGX Registry Cleanup (AccelVK <-> NVK)

    func testSwitchingBetweenAccelVKAndNVKPreservesOriginalsAndCleansResidualDLLsAndNGXRegistry() throws {
        let fm = FileManager.default
        let prefix = tempRoot.appendingPathComponent("SwitchPrefix", isDirectory: true)
        let sys32 = prefix.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = prefix.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)
        try fm.createDirectory(at: syswow64, withIntermediateDirectories: true)

        // Seed original Wine builtin DLLs (both 64-bit and 32-bit)
        try Data("ORIG_WINE_D3D11_64".utf8).write(to: sys32.appendingPathComponent("d3d11.dll"))
        try Data("ORIG_WINE_DXGI_64".utf8).write(to: sys32.appendingPathComponent("dxgi.dll"))
        try Data("ORIG_WINE_D3D12_64".utf8).write(to: sys32.appendingPathComponent("d3d12.dll"))
        try Data("ORIG_WINE_D3D11_32".utf8).write(to: syswow64.appendingPathComponent("d3d11.dll"))
        try Data("ORIG_WINE_DXGI_32".utf8).write(to: syswow64.appendingPathComponent("dxgi.dll"))
        try Data("WINE REGISTRY Version 2\n\n".utf8).write(to: prefix.appendingPathComponent("system.reg"))
        try Data("WINE REGISTRY Version 2\n\n".utf8).write(to: prefix.appendingPathComponent("user.reg"))

        // Mock AccelVK vkd3d + dxvk layers
        let vkd3dDir = tempRoot.appendingPathComponent("vkd3d-accel", isDirectory: true)
        let dxvkDir = tempRoot.appendingPathComponent("dxvk-accel", isDirectory: true)
        try fm.createDirectory(at: vkd3dDir.appendingPathComponent("x64"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dxvkDir.appendingPathComponent("x64"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dxvkDir.appendingPathComponent("x32"), withIntermediateDirectories: true)
        try Data("ACCEL_VKD3D_D3D12".utf8).write(to: vkd3dDir.appendingPathComponent("x64/d3d12.dll"))
        try Data("ACCEL_VKD3D_CORE".utf8).write(to: vkd3dDir.appendingPathComponent("x64/d3d12core.dll"))
        try Data("ACCEL_DXVK_D3D11_64".utf8).write(to: dxvkDir.appendingPathComponent("x64/d3d11.dll"))
        try Data("ACCEL_DXVK_DXGI_64".utf8).write(to: dxvkDir.appendingPathComponent("x64/dxgi.dll"))
        try Data("ACCEL_DXVK_D3D11_32".utf8).write(to: dxvkDir.appendingPathComponent("x32/d3d11.dll"))
        try Data("ACCEL_DXVK_DXGI_32".utf8).write(to: dxvkDir.appendingPathComponent("x32/dxgi.dll"))

        let nvkRoot = try makeMockProvider(name: "nvk-switch-provider", includeD3D12: true, includeDLSS: true)

        // Step 1: Deploy AccelVK
        _ = try AccelVKPrefixDeployment.deploy(
            prefixPath: prefix.path,
            vkd3dDir: vkd3dDir.path,
            dxvkDir: dxvkDir.path,
            accelvkVersion: "v0.2.2",
            vkd3dVersion: "v3.0",
            dxvkVersion: "v2.6"
        )
        XCTAssertEqual(try String(contentsOf: sys32.appendingPathComponent("d3d11.dll")), "ACCEL_DXVK_D3D11_64")
        XCTAssertEqual(try String(contentsOf: syswow64.appendingPathComponent("d3d11.dll")), "ACCEL_DXVK_D3D11_32")

        // Step 2: Switch AccelVK -> NVIDIA NVK (with DLSS enabled)
        _ = try AccelVKPrefixDeployment.restorePrefix(at: prefix.path)
        let nvkDeploy = try NVIDIANVKPrefixDeployment.deploy(
            prefixPath: prefix.path,
            providerRoot: nvkRoot.path,
            enableD3D12: true,
            enableDLSS: true
        )
        XCTAssertEqual(nvkDeploy.deployedCount, 7)
        XCTAssertEqual(try String(contentsOf: sys32.appendingPathComponent("d3d11.dll")), "MOCK_NVK_DXVK_D3D11_X64")
        XCTAssertEqual(try String(contentsOf: sys32.appendingPathComponent("d3d12.dll")), "MOCK_NVK_VKD3D_D3D12_X64")
        XCTAssertEqual(try String(contentsOf: sys32.appendingPathComponent("nvngx.dll")), "MOCK_NVK_NVNGX_X64")
        // WOW64 safety: 32-bit syswow64 retains original Wine builtins (NOT overwritten by x64 NVK DLLs!)
        XCTAssertEqual(try String(contentsOf: syswow64.appendingPathComponent("d3d11.dll")), "ORIG_WINE_D3D11_32")
        XCTAssertEqual(try String(contentsOf: syswow64.appendingPathComponent("dxgi.dll")), "ORIG_WINE_DXGI_32")
        // NGX registry FullPath written
        let sysRegAfterDLSS = try String(contentsOf: prefix.appendingPathComponent("system.reg"))
        XCTAssertTrue(sysRegAfterDLSS.contains("NVIDIA Corporation"))
        XCTAssertTrue(sysRegAfterDLSS.contains(#""FullPath"="C:\\windows\\system32""#))

        // Step 3: Toggle DLSS OFF in place -> NGX DLLs & registry cleanly removed
        let nvkNoDLSS = try NVIDIANVKPrefixDeployment.deploy(
            prefixPath: prefix.path,
            providerRoot: nvkRoot.path,
            enableD3D12: true,
            enableDLSS: false
        )
        XCTAssertEqual(nvkNoDLSS.removedStaleCount, 3)
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("nvapi64.dll").path))
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("nvngx.dll").path))
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("_nvngx.dll").path))
        let sysRegAfterDLSSOff = try String(contentsOf: prefix.appendingPathComponent("system.reg"))
        XCTAssertFalse(sysRegAfterDLSSOff.contains(#""FullPath"="C:\\windows\\system32""#))

        // Step 4: Switch NVIDIA NVK -> AccelVK -> originals preserved, zero NVK residue
        let restoreRes = try NVIDIANVKPrefixDeployment.restorePrefix(at: prefix.path)
        XCTAssertTrue(restoreRes.didChange)
        XCTAssertTrue(restoreRes.removedManifest)
        XCTAssertFalse(NVIDIANVKPrefixDeployment.hasActiveDeployment(at: prefix.path))
        XCTAssertEqual(try String(contentsOf: sys32.appendingPathComponent("d3d11.dll")), "ORIG_WINE_D3D11_64")
        XCTAssertEqual(try String(contentsOf: sys32.appendingPathComponent("dxgi.dll")), "ORIG_WINE_DXGI_64")
        XCTAssertEqual(try String(contentsOf: sys32.appendingPathComponent("d3d12.dll")), "ORIG_WINE_D3D12_64")
        XCTAssertFalse(fm.fileExists(atPath: sys32.appendingPathComponent("d3d12core.dll").path))
    }

    // MARK: - 6. Strict v0.4.4 AccelVK Zero-Regression Contract

    func testAccelVKLaunchEnvironmentMatchesV044BaselineByteForByte() throws {
        let accelDir = tempRoot.appendingPathComponent("AccelVK", isDirectory: true)
        try FileManager.default.createDirectory(at: accelDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: accelDir.appendingPathComponent("accelvk_icd.json"))

        let amdShimDir = tempRoot.appendingPathComponent("AMDShim", isDirectory: true)
        try FileManager.default.createDirectory(at: amdShimDir.appendingPathComponent("x86_64-windows"), withIntermediateDirectories: true)
        try Data("MOCK_AGS".utf8).write(to: amdShimDir.appendingPathComponent("x86_64-windows/amd_ags_x64.dll"))

        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/wine",
            frameworksDir: "/opt/frameworks",
            prefixPath: "/tmp/amd-prefix",
            accelVKDir: accelDir.path,
            vkd3dCacheDir: "/tmp/vkd3d-cache",
            mesaShaderCacheDir: "/tmp/mesa-shader-cache",
            amdShimDir: amdShimDir.path,
            macDrvInputShimPath: "/tmp/libvulmet_macdrv_input.dylib",
            nvkProviderDir: "/Library/GPUBundles/nvmtl/wine",
            nvkSupportsD3D12: true,
            nvkSupportsDLSS: true,
            nvkNativeHUDEnabled: true,
            nvkDLSSEnabled: true,
            nvkMacDrvInputShimEnabled: false
        ))

        // AccelVK must completely ignore all NVK fields and preserve exact v0.4.4 output
        XCTAssertEqual(env["VK_ICD_FILENAMES"], accelDir.appendingPathComponent("accelvk_icd.json").path)
        XCTAssertEqual(env["VK_DRIVER_FILES"], accelDir.appendingPathComponent("accelvk_icd.json").path)
        XCTAssertEqual(env["VKD3D_CONFIG"], "allow_fl_without_sparse")
        XCTAssertEqual(env["MESA_SHADER_CACHE_DIR"], "/tmp/mesa-shader-cache")
        XCTAssertEqual(env["VKD3D_SHADER_CACHE_PATH"], "/tmp/vkd3d-cache")
        XCTAssertEqual(env["WINEMSYNC"], "1")
        XCTAssertTrue((env["WINEDLLOVERRIDES"] ?? "").contains("amd_ags_x64=b"))
        XCTAssertEqual(env["DYLD_INSERT_LIBRARIES"], "/tmp/libvulmet_macdrv_input.dylib")
        XCTAssertNil(env["DYLD_LIBRARY_PATH"])
        XCTAssertNil(env["WINE_NVK_HUD"])
        XCTAssertNil(env["NVK_HUD"])
        XCTAssertNil(env["WINE_NVK_EXPERIMENTAL"])
        XCTAssertNil(env["NVK_EXPERIMENTAL"])
        XCTAssertNil(env["DXVK_ENABLE_NVAPI"])
        XCTAssertNil(env["DXVK_CONFIG"])
    }

    // MARK: - 7. Steam, CLI & Preflight Diagnostic Coverage

    func testSteamPromotionWebViewPolicyIPCFingerprintCLIAndPreflightDiagnostics() throws {
        // Pure NVIDIA Steam promotion (no AccelVK installed)
        let steamDecision = SteamCompat.resolveEffectiveSteamBackend(
            requested: .wine,
            hasAMDRDNA: false,
            accelVKInstalled: false,
            dxvkUpstreamInstalled: false,
            d3dMetalAvailable: false,
            dxvkInstalled: false,
            dxmtInstalled: false,
            hasNVIDIAGPU: true,
            nvidiaNVKReady: true,
            preferredDiscreteVendor: "0x10de"
        )
        XCTAssertEqual(steamDecision.effective, .nvidiaNVK)
        XCTAssertNotNil(steamDecision.promotionReason)

        let webPolicy = SteamWebViewPolicy.resolve(backend: .nvidiaNVK, antiFlickerEnabled: true)
        XCTAssertEqual(webPolicy.mode, .hardwareAcceleratedSafeVideo)

        // Steam IPC fingerprint detects NVK HUD & DLSS & DYLD_LIBRARY_PATH changes
        let fpBase = SteamHostEnvironmentFingerprint.make(environment: [
            "DYLD_LIBRARY_PATH": "/Library/GPUBundles/nvmtl/wine/lib",
            "WINE_NVK_HUD": "0",
            "DXVK_ENABLE_NVAPI": "0",
        ])
        let fpHUD = SteamHostEnvironmentFingerprint.make(environment: [
            "DYLD_LIBRARY_PATH": "/Library/GPUBundles/nvmtl/wine/lib",
            "WINE_NVK_HUD": "fps,frametimes",
            "DXVK_ENABLE_NVAPI": "0",
        ])
        let fpDLSS = SteamHostEnvironmentFingerprint.make(environment: [
            "DYLD_LIBRARY_PATH": "/Library/GPUBundles/nvmtl/wine/lib",
            "WINE_NVK_HUD": "0",
            "DXVK_ENABLE_NVAPI": "1",
            "WINE_NVK_EXPERIMENTAL": "dlss",
        ])
        XCTAssertNotEqual(fpBase, fpHUD)
        XCTAssertNotEqual(fpBase, fpDLSS)

        // CLI parsing for NVK flags
        let parsed = try VulmetCLICommand.parse([
            "env",
            "MockNVKGame",
            "--prefix", "/tmp/p",
            "--exe", "C:\\game.exe",
            "--backend", "nvidia-nvk",
            "--nvk-dir", "/Library/GPUBundles/nvmtl/wine",
            "--nvk-hud",
            "--nvk-dlss",
            "--no-macdrv-input-shim",
        ])
        if case let .env(options, _) = parsed {
            XCTAssertEqual(options.backend, "nvidia-nvk")
            XCTAssertEqual(options.nvkDir, "/Library/GPUBundles/nvmtl/wine")
            XCTAssertEqual(options.nvkNativeHUD, true)
            XCTAssertEqual(options.nvkDLSS, true)
            XCTAssertEqual(options.nvkMacDrvInputShim, false)
        } else {
            XCTFail("Expected .env command")
        }

        // Structured NVK preflight diagnostic output
        let nvkDir = try makeMockProvider(name: "preflight-provider")
        let inspect = NVIDIANVKProviderInspector.inspect(
            systemRoot: nvkDir.path,
            driverDetection: NVIDIADriverDetection(hasNVIDIAGPU: true, nvAccelLoaded: true, nvrmLoaded: true, gpuName: "RTX 4070")
        )
        let diag = NVIDIANVKPreflightDiagnostic.format(
            inspection: inspect,
            prefixPath: "/tmp/p",
            wineSigning: NVIDIANVKWineSigningSummary(
                binaryPath: "/opt/wine/bin/wine",
                isSigned: false,
                hasHardenedRuntime: false,
                hasLibraryValidation: false,
                summary: "unsigned"
            ),
            dlssRequested: true,
            nativeHUDRequested: true,
            macDrvInputShimEnabled: false,
            environment: [
                "DYLD_LIBRARY_PATH": nvkDir.appendingPathComponent("lib").path,
                "WINEDLLOVERRIDES": "d3d11=n,b;dxgi=n,b;d3d12=n,b;d3d12core=n,b;nvapi64=n,b;nvngx=n,b;_nvngx=n,b",
                "WINE_NVK_HUD": "fps,frametimes",
                "WINE_NVK_EXPERIMENTAL": "dlss",
            ]
        )
        XCTAssertTrue(diag.contains("readiness=READY"))
        XCTAssertTrue(diag.contains("NVAccel=true NVRM=true"))
        XCTAssertTrue(diag.contains("override_mode=n,b (WOW64-safe)"))
        XCTAssertTrue(diag.contains("macdrv_input_shim=false"))
        XCTAssertTrue(diag.contains("env.WINE_NVK_HUD=fps,frametimes"))
        XCTAssertTrue(diag.contains("env.WINE_NVK_EXPERIMENTAL=dlss"))
    }
}
