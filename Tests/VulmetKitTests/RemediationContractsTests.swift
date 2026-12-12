import Foundation
import XCTest
@testable import VulmetKit

final class RemediationContractsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-remediation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - P0-1: Single Source of Truth SteamWebViewPolicy & Live Wineserver Guard

    func testSteamWebViewPolicyResolvesEmpiricalWinnerAcrossAllBackends() {
        for hwBackend in [GraphicsBackendKind.accelvk, .dxvk, .d3dmetal, .dxmt] {
            let safe = SteamWebViewPolicy.resolve(backend: hwBackend, antiFlickerEnabled: true)
            XCTAssertEqual(safe.mode, .hardwareAcceleratedSafeVideo)
            XCTAssertFalse(safe.disableGPUAccelWebViews)
            XCTAssertTrue(safe.disableHardwareVideoDecode)
            XCTAssertTrue(safe.clearStaleBuiltinWebHelperOverrides)
            XCTAssertEqual(safe.cefExtraArgs, ["-cef-disable-hevc"])
            XCTAssertEqual(safe.registryDwordPairs, [
                .init(name: "GPUAccelWebViews", value: 1),
                .init(name: "GPUAccelWebViewsV3", value: 1),
                .init(name: "H264HWAccel", value: 0),
            ])

            let full = SteamWebViewPolicy.resolve(backend: hwBackend, antiFlickerEnabled: false)
            XCTAssertEqual(full.mode, .hardwareAcceleratedFull)
            XCTAssertFalse(full.disableGPUAccelWebViews)
            XCTAssertFalse(full.disableHardwareVideoDecode)
            XCTAssertTrue(full.clearStaleBuiltinWebHelperOverrides)
            XCTAssertEqual(full.cefExtraArgs, [])
            XCTAssertEqual(full.registryDwordPairs, [
                .init(name: "GPUAccelWebViews", value: 1),
                .init(name: "GPUAccelWebViewsV3", value: 1),
                .init(name: "H264HWAccel", value: 1),
            ])
        }

        let wineSafe = SteamWebViewPolicy.resolve(backend: .wine, antiFlickerEnabled: true)
        XCTAssertEqual(wineSafe.mode, .softwareFallback)
        XCTAssertTrue(wineSafe.disableGPUAccelWebViews)
        XCTAssertTrue(wineSafe.disableHardwareVideoDecode)
        XCTAssertEqual(wineSafe.cefExtraArgs, ["-cef-disable-hevc"])
        XCTAssertEqual(wineSafe.registryDwordPairs, [
            .init(name: "GPUAccelWebViews", value: 0),
            .init(name: "GPUAccelWebViewsV3", value: 0),
            .init(name: "H264HWAccel", value: 0),
        ])
    }

    func testSteamWebViewPolicyApplierRefusesOfflineWriteWhenWineserverOnlineWithoutEngine() throws {
        let prefix = tempRoot.appendingPathComponent("LiveSteamPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let userRegURL = prefix.appendingPathComponent("user.reg")
        let original = "WINE REGISTRY Version 2\n\n[Software\\\\Valve\\\\Steam] 1\n\"GPUAccelWebViews\"=dword:00000000\n"
        try original.write(to: userRegURL, atomically: true, encoding: .utf8)

        let policy = SteamWebViewPolicy.resolve(backend: .accelvk, antiFlickerEnabled: true)
        XCTAssertThrowsError(
            try SteamWebViewPolicyApplier.apply(
                policy,
                prefixPath: prefix.path,
                wineBinaryPath: nil,
                wineserverPath: nil,
                isPrefixOnline: { _ in true }
            )
        ) { error in
            guard case WineRegistryError.activeWineserverRequiresEngine = error else {
                XCTFail("Expected activeWineserverRequiresEngine, got \(error)")
                return
            }
        }
        // user.reg on disk must remain untouched when wineserver is live without engine
        XCTAssertEqual(try String(contentsOf: userRegURL, encoding: .utf8), original)
    }

    func testSteamWebViewPolicyApplierUsesRegExeWithoutBlockingWineserverWhenOnline() throws {
        let binDir = tempRoot.appendingPathComponent("mock-wine/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let logFile = tempRoot.appendingPathComponent("online-policy-reg.log")
        let mockWine = binDir.appendingPathComponent("wine")
        let mockWS = binDir.appendingPathComponent("wineserver")
        try "#!/bin/sh\nprintf 'WINE|%s\\n' \"$*\" >> \"\(logFile.path)\"\nexit 0\n"
            .write(to: mockWine, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nprintf 'WINESERVER|%s\\n' \"$*\" >> \"\(logFile.path)\"\nexit 0\n"
            .write(to: mockWS, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockWine.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockWS.path)

        let prefix = tempRoot.appendingPathComponent("OnlinePolicyPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        try """
        WINE REGISTRY Version 2

        [Software\\\\Wine\\\\AppDefaults\\\\steamwebhelper.exe\\\\DllOverrides] 1
        "d3d11"="builtin"
        "dxgi"="builtin"
        """.write(to: prefix.appendingPathComponent("user.reg"), atomically: true, encoding: .utf8)

        let policy = SteamWebViewPolicy.resolve(backend: .accelvk, antiFlickerEnabled: true)
        let result = try SteamWebViewPolicyApplier.apply(
            policy,
            prefixPath: prefix.path,
            wineBinaryPath: mockWine.path,
            wineserverPath: mockWS.path,
            isPrefixOnline: { _ in true }
        )
        XCTAssertTrue(result.usedWineRegistryCommand)
        XCTAssertTrue(result.didModifyRegistry)
        XCTAssertEqual(Set(result.clearedStaleBuiltinOverrides), Set(["d3d11", "dxgi"]))

        let lines = try String(contentsOf: logFile, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        XCTAssertTrue(lines.contains(#"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViews /t REG_DWORD /d 1 /f"#))
        XCTAssertTrue(lines.contains(#"WINE|reg add HKCU\Software\Valve\Steam /v GPUAccelWebViewsV3 /t REG_DWORD /d 1 /f"#))
        XCTAssertTrue(lines.contains(#"WINE|reg add HKCU\Software\Valve\Steam /v H264HWAccel /t REG_DWORD /d 0 /f"#))
        XCTAssertTrue(lines.contains(#"WINE|reg delete HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides /v d3d11 /f"#))
        XCTAssertTrue(lines.contains(#"WINE|reg delete HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides /v dxgi /f"#))
        // Must not invoke blocking `wineserver -w` while prefix is online
        XCTAssertFalse(lines.contains("WINESERVER|-w"))
    }

    func testSingleSourceOfTruthNoDirectGPUAccelWebViewsWritesOutsideApplier() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let servicesDir = repoRoot.appendingPathComponent("Sources/Vulmet/Services", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: servicesDir, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                text.contains("applyGPUAccelWebViewsPolicy("),
                "\(file.lastPathComponent) must use SteamWebViewPolicyApplier instead of legacy applyGPUAccelWebViewsPolicy"
            )
            XCTAssertFalse(
                text.contains("shouldDisableGPUAccelWebViews("),
                "\(file.lastPathComponent) must use SteamWebViewPolicy.resolve instead of legacy shouldDisableGPUAccelWebViews"
            )
        }
    }

    // MARK: - P0-2: 4-Domain Proxy Boundary & steam_osx Conflict Detection

    func testFourDomainProxyBoundaryBypassSteamCDNDirectAndInheritSystem() {
        let hostProxy = SystemProxyConfiguration(
            httpProxy: ProxyEndpoint(scheme: "http", host: "127.0.0.1", port: 7890),
            httpsProxy: ProxyEndpoint(scheme: "http", host: "127.0.0.1", port: 7890),
            socksProxy: ProxyEndpoint(scheme: "socks5", host: "127.0.0.1", port: 7890),
            exceptionsList: ["192.168.0.0/16"]
        )
        let hostsWithS302 = SteamCompat.inspectHostsText("""
        127.0.0.1 store.steampowered.com #S302
        127.0.0.1 steamcommunity.com #S302
        """)
        XCTAssertTrue(hostsWithS302.detected)

        // Domain 3: default `.bypassSteamCDN` preserves proxy + loopback + bypasses Steam CDNs & #S302 hosts
        let bypassed = hostProxy.resolvedForContainer(mode: .bypassSteamCDN, hostsStatus: hostsWithS302)
        XCTAssertTrue(bypassed.isEnabled)
        XCTAssertEqual(bypassed.windowsProxyServerValue(), "127.0.0.1:7890")
        let overrideStr = bypassed.windowsProxyOverrideValue()
        XCTAssertTrue(overrideStr.hasPrefix("localhost;127.0.0.1;[::1];*.local;<local>;"))
        for domain in SystemProxyConfiguration.steamCDNBypassDomains {
            XCTAssertTrue(overrideStr.contains(domain), "Missing Steam CDN bypass: \(domain)")
        }
        XCTAssertTrue(overrideStr.contains("store.steampowered.com"))
        XCTAssertTrue(overrideStr.contains("steamcommunity.com"))

        // `.direct` disables proxy completely (ProxyEnable=0)
        let direct = hostProxy.resolvedForContainer(mode: .direct, hostsStatus: hostsWithS302)
        XCTAssertFalse(direct.isEnabled)
        XCTAssertNil(direct.windowsProxyServerValue())

        // `.inheritSystem` keeps host proxy + loopback without Steam CDN exclusions
        let inherited = hostProxy.resolvedForContainer(mode: .inheritSystem, hostsStatus: hostsWithS302)
        XCTAssertTrue(inherited.isEnabled)
        XCTAssertTrue(inherited.windowsProxyOverrideValue().hasPrefix("localhost;127.0.0.1;[::1];*.local;<local>"))
        XCTAssertFalse(inherited.windowsProxyOverrideValue().contains("*.steamcontent.com"))
    }

    func testContainerProxyPolicyDefaultsLosslesslyForLegacyPrefixes() {
        XCTAssertEqual(ContainerProxyPolicy.resolve(metadata: [:]), .bypassSteamCDN)
        XCTAssertEqual(ContainerProxyPolicy.resolve(metadata: ["network_proxy_mode": "direct"]), .direct)
        XCTAssertEqual(ContainerProxyPolicy.resolve(metadata: ["network_proxy_mode": "inherit_system"]), .inheritSystem)
        XCTAssertEqual(
            ContainerProxyPolicy.effectiveMode(itemOverride: nil, containerMode: .direct),
            .direct
        )
        XCTAssertEqual(
            ContainerProxyPolicy.effectiveMode(itemOverride: .inheritSystem, containerMode: .bypassSteamCDN),
            .inheritSystem
        )
    }

    func testSteamClientConfigLosslessDecodingWithoutNetworkProxyMode() throws {
        let legacyJSON = #"{"arguments":"","locale":"zh_CN.UTF-8","steamAntiFlicker":true}"#
        let decoded = try JSONDecoder().decode(SteamClientConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.networkProxyMode)
        XCTAssertTrue(decoded.steamAntiFlicker)
    }

    func testNativeMacOSSteamDetection() {
        let listing = """
        72268 /Users/test/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steam_osx
        """
        XCTAssertTrue(SteamCompat.isNativeMacOSSteamRunning(inProcessListing: listing))
        XCTAssertFalse(SteamCompat.isNativeMacOSSteamRunning(inProcessListing: "1234 /usr/bin/zsh\n5678 /Applications/Vulmet.app"))
    }

    // MARK: - P1-1: Zero Legacy Bundle ID Residual

    func testZeroLegacyBundleIDReferencesInSourcesAndResources() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for subdir in ["Sources", "Resources"] {
            let root = repoRoot.appendingPathComponent(subdir, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in enumerator {
                guard ["swift", "plist", "json", "sh", "md"].contains(url.pathExtension.lowercased()) else { continue }
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                XCTAssertFalse(
                    text.contains("com.tesget512.vulmet"),
                    "Legacy bundle ID com.tesget512.vulmet found in \(url.path)"
                )
            }
        }
    }

    // MARK: - P2-1: SOTTR Display Class, DEVICEMAP\VIDEO, and PCI HardwareID

    func testSyncDisplayDriverMetadataSupplementsDeviceMapVideoAndPCIHardwareID() throws {
        let prefix = tempRoot.appendingPathComponent("SOTTRGpuPfx", isDirectory: true)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let sysRegURL = prefix.appendingPathComponent("system.reg")
        try """
        WINE REGISTRY Version 2

        [System\\\\ControlSet001\\\\Control\\\\Class\\\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\\\0000] 1797064304
        "DriverDesc"="AMD Radeon RX 6700 XT"
        "DriverVersion"="35.0.21025.1024"

        [System\\\\ControlSet001\\\\Enum\\\\PCI\\\\VEN_1002&DEV_73DF&SUBSYS_00002415&REV_E5\\\\00000000] 1797064377
        "Class"="Display"
        "ClassGUID"="{4d36e968-e325-11ce-bfc1-08002be10318}"
        "DeviceDesc"="AMD Radeon RX 6700 XT"
        "Driver"="{4D36E968-E325-11CE-BFC1-08002BE10318}\\\\0000"
        "HardwareID"=str(7):"PCI\\\\VEN_1002&DEV_73DF&SUBSYS_00002415&REV_E5\\0"
        """.write(to: sysRegURL, atomically: true, encoding: .utf8)

        let supplemented = try WineRegistryEditor.syncDisplayDriverMetadata(
            prefixPath: prefix.path,
            isAccelVK: true
        )
        XCTAssertTrue(supplemented.contains("HardwareInformation.AdapterString"))
        XCTAssertTrue(supplemented.contains("ProviderName"))
        XCTAssertTrue(supplemented.contains("DriverDate"))
        XCTAssertTrue(supplemented.contains("\\Device\\Video0"))
        XCTAssertTrue(supplemented.contains("HardwareID"))

        let updated = try String(contentsOf: sysRegURL, encoding: .utf8)
        let classVals = WineRegistryEditor.readSectionValues(
            in: updated,
            section: WineRegistryEditor.displayClass0000Section
        )
        XCTAssertEqual(classVals["HardwareInformation.AdapterString"], "AMD Radeon RX 6700 XT")
        XCTAssertEqual(classVals["ProviderName"], "Advanced Micro Devices, Inc.")
        XCTAssertEqual(classVals["DriverDate"], "12-12-2026")

        let videoMap = WineRegistryEditor.readSectionValues(
            in: updated,
            section: WineRegistryEditor.hardwareDeviceMapVideoSection
        )
        XCTAssertEqual(
            videoMap["\\Device\\Video0"],
            "\\Registry\\Machine\\System\\CurrentControlSet\\Control\\Class\\{4D36E968-E325-11CE-BFC1-08002BE10318}\\0000"
        )

        XCTAssertTrue(updated.contains("PCI\\\\VEN_1002&DEV_73DF&SUBSYS_00000000&REV_00"))
        XCTAssertTrue(updated.contains("PCI\\\\VEN_1002&DEV_73DF\\0"))
        XCTAssertTrue(updated.contains("[System\\\\ControlSet001\\\\Enum\\\\PCI\\\\VEN_1002&DEV_73DF&SUBSYS_00000000&REV_00\\\\00000000]"))
        XCTAssertTrue(updated.contains("Control\\\\DeviceClasses\\\\{5B45201D-F2F2-4F3B-85BB-30FF1F953599}"))

        // Second run must be a strict no-op
        let secondRun = try WineRegistryEditor.syncDisplayDriverMetadata(
            prefixPath: prefix.path,
            isAccelVK: true
        )
        XCTAssertTrue(secondRun.isEmpty)
    }

    // MARK: - P2-2: Japanese FontLink\SystemLink Completeness & Self-Healing

    func testJapaneseFontLinkTargetsAndStaleHealing() throws {
        for required in ["MS Gothic", "MS PGothic", "MS Mincho", "Meiryo", "Meiryo Bold", "Meiryo UI", "Meiryo UI Bold", "Yu Gothic UI", "Yu Gothic UI Bold"] {
            XCTAssertTrue(
                WineFontManager.fontLinkTargets.contains(required),
                "Missing Japanese FontLink target: \(required)"
            )
        }

        let prefix = tempRoot.appendingPathComponent("JPFontLinkPfx", isDirectory: true)
        let fontsDir = prefix.appendingPathComponent("drive_c/windows/Fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: fontsDir, withIntermediateDirectories: true)
        try Data("fake-font".utf8).write(to: fontsDir.appendingPathComponent("SourceHanSansCN-Regular.ttc"))
        try Data("fake-serif".utf8).write(to: fontsDir.appendingPathComponent("SourceHanSerifCN-Regular.ttc"))
        WineFontManager.updatePrefixMetadata(root: prefix, fields: [
            "font_mode": "noto",
            "cjk_fonts_files": ["SourceHanSansCN-Regular.ttc", "SourceHanSerifCN-Regular.ttc"],
        ])

        let sysRegURL = prefix.appendingPathComponent("system.reg")
        try """
        WINE REGISTRY Version 2

        [Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontLink\\\\SystemLink] 1797064396
        "Meiryo"=str(7):"SEGOEUI.TTF,Segoe UI\\0YUGOTHM.TTC,Yu Gothic UI\\0MSGOTHIC.TTC,MS UI Gothic\\0"
        "MS Gothic"=str(7):"MINGLIU.TTC,MingLiU\\0SIMSUN.TTC,SimSun\\0YUGOTHM.TTC,Yu Gothic UI\\0"
        "Yu Gothic UI"=str(7):"SEGOEUI.TTF,Segoe UI\\0MEIRYO.TTC,Meiryo\\0"
        """.write(to: sysRegURL, atomically: true, encoding: .utf8)

        XCTAssertTrue(WineFontManager.hasStaleFontLinks(in: try String(contentsOf: sysRegURL, encoding: .utf8)))
        let healedCount = try WineFontManager.healStaleFontLinksIfNeeded(
            prefixPath: prefix.path,
            isPrefixOnline: { _ in false }
        )
        XCTAssertGreaterThan(healedCount, 20)

        let updated = try String(contentsOf: sysRegURL, encoding: .utf8)
        XCTAssertFalse(WineFontManager.hasStaleFontLinks(in: updated))
        XCTAssertFalse(updated.contains("MSGOTHIC.TTC"))
        XCTAssertFalse(updated.contains("MEIRYO.TTC"))
        XCTAssertFalse(updated.contains("YUGOTHM.TTC"))
        XCTAssertTrue(updated.contains("\"MS Gothic\"=str(7):\"SourceHanSansCN-Regular.ttc\\0\""))
        XCTAssertTrue(updated.contains("\"Meiryo\"=str(7):\"SourceHanSansCN-Regular.ttc\\0\""))
        XCTAssertTrue(updated.contains("\"Yu Gothic UI\"=str(7):\"SourceHanSansCN-Regular.ttc\\0\""))

        // Second run must be a no-op
        XCTAssertEqual(
            try WineFontManager.healStaleFontLinksIfNeeded(prefixPath: prefix.path, isPrefixOnline: { _ in false }),
            0
        )
    }
}
