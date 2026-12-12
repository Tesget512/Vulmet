import CFNetwork
import CryptoKit
import XCTest
@testable import VulmetKit

final class SystemProxyAndDownloadCDNTests: XCTestCase {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-proxy-cdn-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. SystemProxyConfiguration parsing (CFNetwork single source of truth)

    func testSystemProxyDisabledReturnsDisabledAndNeverSniffs7890() {
        let settings: [String: Any] = [
            "HTTPEnable": 0,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
            "HTTPSEnable": 0,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7890,
            "SOCKSEnable": 0,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 7890,
            "ExceptionsList": ["127.0.0.1", "localhost"],
        ]
        let parsed = SystemProxyConfiguration.parse(cfSettings: settings)
        XCTAssertFalse(parsed.isEnabled)
        XCTAssertNil(parsed.httpProxy)
        XCTAssertNil(parsed.httpsProxy)
        XCTAssertNil(parsed.socksProxy)
        XCTAssertNil(parsed.preferredEndpoint)
        XCTAssertNil(parsed.urlSessionProxyDictionary())
    }

    func testSystemProxyEnabledParsesHTTPHTTPSSOCKSAndExceptions() {
        let settings: [String: Any] = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 6152,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 6152,
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 6153,
            "ExceptionsList": ["192.168.0.0/16", "10.0.0.0/8", "localhost", "*.local"],
        ]
        let parsed = SystemProxyConfiguration.parse(cfSettings: settings)
        XCTAssertTrue(parsed.isEnabled)
        XCTAssertEqual(parsed.httpProxy, ProxyEndpoint(scheme: "http", host: "127.0.0.1", port: 6152))
        XCTAssertEqual(parsed.httpsProxy, ProxyEndpoint(scheme: "http", host: "127.0.0.1", port: 6152))
        XCTAssertEqual(parsed.socksProxy, ProxyEndpoint(scheme: "socks5", host: "127.0.0.1", port: 6153))
        XCTAssertEqual(parsed.windowsProxyServerValue(), "127.0.0.1:6152")

        let noProxy = parsed.posixNoProxyValue()
        XCTAssertTrue(noProxy.hasPrefix("localhost,127.0.0.1,[::1],*.local,<local>"))
        XCTAssertTrue(noProxy.contains("192.168.0.0/16"))
        XCTAssertTrue(noProxy.contains("10.0.0.0/8"))

        let winOverride = parsed.windowsProxyOverrideValue()
        XCTAssertTrue(winOverride.hasPrefix("localhost;127.0.0.1;[::1];*.local;<local>"))
        XCTAssertTrue(winOverride.contains("192.168.0.0/16"))
        XCTAssertTrue(winOverride.contains("10.0.0.0/8"))
    }

    // MARK: - 2. Wine Launch Environment Proxy ON / OFF & userEnv Priority

    func testWineLaunchEnvWithSystemProxyEnabledAndDisabled() {
        let enabledProxy = SystemProxyConfiguration.parse(cfSettings: [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7897,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7897,
            "ExceptionsList": ["192.168.0.0/16"],
        ])

        let envOn = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            frameworksDir: "/opt/winecx/frameworks",
            prefixPath: "/tmp/test-prefix",
            baseEnv: ["http_proxy": "http://127.0.0.1:7890"],
            systemProxy: enabledProxy
        ))
        XCTAssertEqual(envOn["http_proxy"], "http://127.0.0.1:7897")
        XCTAssertEqual(envOn["https_proxy"], "http://127.0.0.1:7897")
        XCTAssertEqual(envOn["HTTP_PROXY"], "http://127.0.0.1:7897")
        XCTAssertEqual(envOn["HTTPS_PROXY"], "http://127.0.0.1:7897")
        XCTAssertNil(envOn["all_proxy"])
        XCTAssertNil(envOn["ALL_PROXY"])
        XCTAssertEqual(envOn["NO_PROXY"], "localhost,127.0.0.1,[::1],*.local,<local>,192.168.0.0/16")
        XCTAssertEqual(envOn["no_proxy"], "localhost,127.0.0.1,[::1],*.local,<local>,192.168.0.0/16")

        // SOCKS-only system proxy sets ALL_PROXY / all_proxy + full loopback NO_PROXY
        let socksOnly = SystemProxyConfiguration.parse(cfSettings: [
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 1080,
        ])
        let envSocks = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/test-prefix",
            systemProxy: socksOnly
        ))
        XCTAssertEqual(envSocks["ALL_PROXY"], "socks5://127.0.0.1:1080")
        XCTAssertEqual(envSocks["all_proxy"], "socks5://127.0.0.1:1080")
        XCTAssertNil(envSocks["HTTP_PROXY"])
        XCTAssertEqual(envSocks["NO_PROXY"], "localhost,127.0.0.1,[::1],*.local,<local>")
        XCTAssertEqual(envSocks["no_proxy"], "localhost,127.0.0.1,[::1],*.local,<local>")

        // Disabled system proxy strips all 6 proxy variables even when inherited baseEnv had 7890
        let envOff = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            frameworksDir: "/opt/winecx/frameworks",
            prefixPath: "/tmp/test-prefix",
            baseEnv: [
                "http_proxy": "http://127.0.0.1:7890",
                "https_proxy": "http://127.0.0.1:7890",
                "all_proxy": "socks5://127.0.0.1:7890",
                "HTTP_PROXY": "http://127.0.0.1:7890",
                "HTTPS_PROXY": "http://127.0.0.1:7890",
                "ALL_PROXY": "socks5://127.0.0.1:7890",
            ],
            systemProxy: .disabled
        ))
        for key in SteamCompat.proxyEnvironmentKeys {
            XCTAssertNil(envOff[key], "Disabled system proxy must strip \(key)")
        }
        XCTAssertNil(envOff["NO_PROXY"])
        XCTAssertNil(envOff["no_proxy"])
    }

    func testUserEnvRetainsHighestPriorityOverSystemProxy() {
        let enabledProxy = SystemProxyConfiguration.parse(cfSettings: [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7897,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7897,
        ])

        // Per-app userEnv explicitly disables all proxy keys with empty string
        let disabledByApp = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/test-prefix",
            userEnv: [
                "http_proxy": "",
                "https_proxy": "",
                "HTTP_PROXY": "",
                "HTTPS_PROXY": "",
            ],
            systemProxy: enabledProxy
        ))
        for key in SteamCompat.proxyEnvironmentKeys {
            XCTAssertNil(disabledByApp[key], "Per-app empty userEnv must disable \(key)")
        }
        XCTAssertNil(disabledByApp["NO_PROXY"])

        // Per-app userEnv overrides with custom proxy
        let overriddenByApp = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/test-prefix",
            userEnv: [
                "HTTP_PROXY": "http://10.0.0.5:8080",
                "HTTPS_PROXY": "http://10.0.0.5:8080",
            ],
            systemProxy: enabledProxy
        ))
        XCTAssertEqual(overriddenByApp["HTTP_PROXY"], "http://10.0.0.5:8080")
        XCTAssertEqual(overriddenByApp["HTTPS_PROXY"], "http://10.0.0.5:8080")
        XCTAssertTrue(overriddenByApp["NO_PROXY"]?.contains("localhost,127.0.0.1,[::1],*.local,<local>") == true)
    }

    // MARK: - 3. Wine Internet Settings Registry Sync

    func testWineInternetSettingsRegistryOnOffAndLoopbackOverride() throws {
        let prefixDir = try makeTempDir("reg-proxy")
        defer { try? FileManager.default.removeItem(at: prefixDir) }
        let userRegURL = prefixDir.appendingPathComponent("user.reg")
        try "WINE REGISTRY Version 2\n\n".write(to: userRegURL, atomically: true, encoding: .utf8)

        let enabledProxy = SystemProxyConfiguration.parse(cfSettings: [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7890,
            "ExceptionsList": ["192.168.0.0/16", "10.0.0.0/8"],
        ])

        let changedOn = try WineRegistryEditor.syncInternetSettingsProxy(
            prefixPath: prefixDir.path,
            proxy: enabledProxy
        )
        XCTAssertTrue(changedOn)

        let textOn = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: textOn,
                section: WineRegistryEditor.internetSettingsSection,
                key: "\"ProxyEnable\""
            ),
            "dword:00000001"
        )
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: textOn,
                section: WineRegistryEditor.internetSettingsSection,
                key: "\"ProxyServer\""
            ),
            "\"127.0.0.1:7890\""
        )
        let overrideVal = WineRegistryEditor.readRegValue(
            in: textOn,
            section: WineRegistryEditor.internetSettingsSection,
            key: "\"ProxyOverride\""
        ) ?? ""
        XCTAssertEqual(
            overrideVal,
            "\"localhost;127.0.0.1;[::1];*.local;<local>;192.168.0.0/16;10.0.0.0/8\""
        )

        // Second sync with identical state is a no-op
        XCTAssertFalse(try WineRegistryEditor.syncInternetSettingsProxy(
            prefixPath: prefixDir.path,
            proxy: enabledProxy
        ))

        // Turning system proxy off resets ProxyEnable=0 and clears ProxyServer
        let changedOff = try WineRegistryEditor.syncInternetSettingsProxy(
            prefixPath: prefixDir.path,
            proxy: .disabled
        )
        XCTAssertTrue(changedOff)

        let textOff = try String(contentsOf: userRegURL, encoding: .utf8)
        XCTAssertEqual(
            WineRegistryEditor.readRegValue(
                in: textOff,
                section: WineRegistryEditor.internetSettingsSection,
                key: "\"ProxyEnable\""
            ),
            "dword:00000000"
        )
        XCTAssertNil(
            WineRegistryEditor.readRegValue(
                in: textOff,
                section: WineRegistryEditor.internetSettingsSection,
                key: "\"ProxyServer\""
            )
        )
    }

    // MARK: - 4. Default Container Preset & Zero web.archive.org Dependencies

    func testDefaultContainerPresetIsNoneAndPresetsExcludeRiched20AndCorefonts() {
        XCTAssertEqual(WinetricksCatalog.defaultContainerCreationPresetID, "none")
        XCTAssertEqual(
            WinetricksRunner.expandRequestedVerbs(
                preset: WinetricksCatalog.defaultContainerCreationPresetID,
                verbs: []
            ),
            []
        )

        for preset in WinetricksCatalog.presets {
            let lowerVerbs = Set(preset.verbs.map { $0.lowercased() })
            XCTAssertFalse(
                lowerVerbs.contains("riched20"),
                "Preset \(preset.id) must not include web.archive.org-dependent riched20"
            )
            XCTAssertFalse(
                lowerVerbs.contains("corefonts"),
                "Preset \(preset.id) must not include unstable corefonts"
            )
        }

        // Verify individual opt-in components still exist in catalog for explicit user selection
        XCTAssertTrue(WinetricksCatalog.items.contains(where: { $0.verb == "riched20" && !$0.recommended }))
        XCTAssertTrue(WinetricksCatalog.items.contains(where: { $0.verb == "corefonts" && !$0.recommended }))

        // Verify zero web.archive.org URLs across built-in download catalogs
        var builtInURLs: [String] = [
            NativeRuntimeInstaller.vcRedistX64URL.absoluteString,
            NativeRuntimeInstaller.vcRedistX86URL.absoluteString,
            SteamIsolationManager.steamSetupURL.absoluteString,
            WinetricksRunner.upstreamDownloadURL.absoluteString,
            WineCXRebasedCatalog.releasesAPIURL,
        ]
        builtInURLs.append(contentsOf: SteamIsolationManager.steamSetupFallbackURLs.map(\.absoluteString))
        for release in WineEngineCatalog.curatedWineCX {
            builtInURLs.append(release.archiveUrl)
            if let fw = release.frameworksUrl {
                builtInURLs.append(fw)
            }
        }
        builtInURLs.append(contentsOf: FontCatalog.managedCJKAssets.map(\.downloadURLString))
        for urlStr in builtInURLs where !urlStr.isEmpty {
            XCTAssertFalse(
                urlStr.lowercased().contains("web.archive.org"),
                "Built-in download URL must never reference web.archive.org: \(urlStr)"
            )
        }
    }

    // MARK: - 5. CDN Candidates & Mandatory SHA-256 Verification

    func testDownloadSourceResolverGeneratesMirrorsAndSteamCDNFallbacks() {
        let ghRelease = URL(string: "https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/Libraries.tar.gz")!
        // Proactive non-caching acceleration (default / no proxy): verified passthrough mirrors come first, official GitHub last as fallback
        let ghProactive = DownloadSourceResolver.candidateURLs(for: ghRelease)
        XCTAssertEqual(ghProactive.count, DownloadSourceResolver.githubMirrorPrefixes.count + 1)
        XCTAssertEqual(ghProactive.first?.isMirror, true)
        XCTAssertEqual(ghProactive.first?.url.absoluteString, "https://gh-proxy.org/" + ghRelease.absoluteString)
        XCTAssertEqual(ghProactive.last?.url, ghRelease)
        XCTAssertEqual(ghProactive.last?.isMirror, false)
        XCTAssertFalse(ghProactive.contains(where: { $0.url.host?.contains("jsdelivr") == true }))

        // Proxy-enabled mode (preferMirrorsFirst: false): official first, CDN mirrors immediately after
        let ghOfficialFirst = DownloadSourceResolver.candidateURLs(for: ghRelease, preferMirrorsFirst: false)
        XCTAssertEqual(ghOfficialFirst.first?.url, ghRelease)
        XCTAssertEqual(ghOfficialFirst.first?.isMirror, false)
        XCTAssertTrue(ghOfficialFirst.dropFirst().allSatisfy { $0.isMirror && $0.url.absoluteString.contains(ghRelease.absoluteString) })

        // Raw GitHub URL uses only live non-caching passthrough nodes + official fallback (never cdn.jsdelivr.net)
        let rawURL = URL(string: "https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks")!
        let rawCandidates = DownloadSourceResolver.candidateURLs(for: rawURL)
        XCTAssertTrue(rawCandidates.first?.isMirror == true)
        XCTAssertFalse(rawCandidates.contains(where: { $0.url.absoluteString.contains("cdn.jsdelivr.net") }))
        XCTAssertEqual(rawCandidates.last?.url, rawURL)

        // release-assets.githubusercontent.com & LAVFilters GitHub release URLs are accelerated
        let releaseAsset = URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/12345/asset.tar.gz")!
        XCTAssertTrue(DownloadSourceResolver.isMirrorableGitHubURL(releaseAsset))
        let lavCandidates = DownloadSourceResolver.candidateURLs(for: NativeRuntimeInstaller.lavFiltersInstallerURL)
        XCTAssertEqual(lavCandidates.first?.isMirror, true)
        XCTAssertEqual(lavCandidates.last?.url, NativeRuntimeInstaller.lavFiltersInstallerURL)

        let steamCandidates = DownloadSourceResolver.candidateURLs(for: SteamIsolationManager.steamSetupURL)
        XCTAssertEqual(steamCandidates[0].url.absoluteString, "https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe")
        XCTAssertTrue(steamCandidates.contains(where: { $0.url.absoluteString == "https://steamcdn-a.akamaihd.net/client/installer/SteamSetup.exe" }))

        let vcCandidates = DownloadSourceResolver.candidateURLs(for: NativeRuntimeInstaller.vcRedistX64URL)
        XCTAssertEqual(vcCandidates.count, 1)
        XCTAssertEqual(vcCandidates[0].url.absoluteString, "https://aka.ms/vs/17/release/vc_redist.x64.exe")
    }

    func testSHA256VerificationDeletesFileImmediatelyOnMismatch() throws {
        let tmp = try makeTempDir("sha256")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("artifact.tar.gz")
        let payload = Data("vulmet-verified-payload".utf8)
        try payload.write(to: file)

        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let verified = try DownloadSourceResolver.verifyFileSHA256(at: file, expectedHex: expected)
        XCTAssertEqual(verified, expected)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        let wrongHash = String(repeating: "0", count: 64)
        XCTAssertThrowsError(
            try DownloadSourceResolver.verifyFileSHA256(at: file, expectedHex: wrongHash, removeOnMismatch: true)
        ) { error in
            guard case DownloadChecksumError.mismatch = error else {
                XCTFail("Expected mismatch error, got \(error)")
                return
            }
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: file.path),
            "Corrupted/tampered artifact must be deleted immediately on SHA-256 mismatch"
        )
    }

    @MainActor
    func testOperationCenterCompleteUpdatesPhaseAndStopsRunningImmediately() {
        let center = OperationCenter()
        let opID = center.start(
            kind: .engineInstall,
            title: "安装 WineCX 26.3",
            phase: "解压与部署",
            cancellable: true
        )
        XCTAssertEqual(center.active.count, 1)

        center.complete(id: opID, phase: "安装完成", detail: "WineCX 26.3")
        XCTAssertTrue(center.active.isEmpty, "Completed engine install operation must no longer be running")
        let finished = center.operations.first(where: { $0.id == opID })
        XCTAssertEqual(finished?.status, .completed)
        XCTAssertEqual(finished?.phase, "安装完成")
        XCTAssertEqual(finished?.progress, 1.0)
        XCTAssertEqual(finished?.isCancellable, false)
    }

    func testCombinedHTTPHTTPSSOCKSSetsAllProxyAndSyncsWinHttpAndDefaultConnectionSettings() throws {
        let combined = SystemProxyConfiguration.parse(cfSettings: [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7890,
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 7890,
            "ExceptionsList": ["192.168.0.0/16"],
        ])
        let env = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .accelvk,
            wineRoot: "/opt/winecx/engine",
            prefixPath: "/tmp/test-prefix",
            systemProxy: combined
        ))
        XCTAssertEqual(env["HTTP_PROXY"], "http://127.0.0.1:7890")
        XCTAssertEqual(env["HTTPS_PROXY"], "http://127.0.0.1:7890")
        XCTAssertEqual(env["ALL_PROXY"], "socks5://127.0.0.1:7890")
        XCTAssertEqual(env["all_proxy"], "socks5://127.0.0.1:7890")

        // Validate Wine WinHttpSettings binary layout: [0x18, 0x00, 0x03, proxyLen, proxyASCII, bypassLen, bypassASCII]
        let winHttpData = combined.winHttpSettingsBinaryData()
        XCTAssertGreaterThan(winHttpData.count, 20)
        let headerVer = winHttpData.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
        let flags = winHttpData.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self) }
        let proxyLen = winHttpData.withUnsafeBytes { $0.load(fromByteOffset: 12, as: UInt32.self) }
        XCTAssertEqual(UInt32(littleEndian: headerVer), 0x18)
        XCTAssertEqual(UInt32(littleEndian: flags), 0x03)
        XCTAssertEqual(Int(UInt32(littleEndian: proxyLen)), "127.0.0.1:7890".utf8.count)
        let proxySlice = String(data: winHttpData[16..<(16 + Int(UInt32(littleEndian: proxyLen)))], encoding: .utf8)
        XCTAssertEqual(proxySlice, "127.0.0.1:7890")

        // Sync into temp prefix and verify idempotency + both 64-bit & Wow6432Node WinHttpSettings + DefaultConnectionSettings
        let prefix = try makeTempDir("winhttp-sync")
        defer { try? FileManager.default.removeItem(at: prefix) }
        let firstSync = try WineRegistryEditor.syncInternetSettingsProxy(prefixPath: prefix.path, proxy: combined)
        XCTAssertTrue(firstSync)
        let secondSync = try WineRegistryEditor.syncInternetSettingsProxy(prefixPath: prefix.path, proxy: combined)
        XCTAssertFalse(secondSync, "Repeated sync with identical proxy config must be a no-op")

        let userReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        let sysReg = try String(contentsOf: prefix.appendingPathComponent("system.reg"), encoding: .utf8)
        XCTAssertNotNil(WineRegistryEditor.readRegValue(
            in: userReg,
            section: WineRegistryEditor.internetSettingsConnectionsSection,
            key: "\"DefaultConnectionSettings\""
        ))
        XCTAssertNotNil(WineRegistryEditor.readRegValue(
            in: sysReg,
            section: WineRegistryEditor.internetSettingsConnectionsSection,
            key: "\"WinHttpSettings\""
        ))
        XCTAssertNotNil(WineRegistryEditor.readRegValue(
            in: sysReg,
            section: WineRegistryEditor.winHttpConnectionsWow64Section,
            key: "\"WinHttpSettings\""
        ))

        // Disabling proxy resets WinHttpSettings to 20-byte DIRECT blob (flags=1)
        let disabledSync = try WineRegistryEditor.syncInternetSettingsProxy(prefixPath: prefix.path, proxy: .disabled)
        XCTAssertTrue(disabledSync)
        let disabledData = SystemProxyConfiguration.disabled.winHttpSettingsBinaryData()
        XCTAssertEqual(disabledData.count, 20)
        let disabledFlags = disabledData.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt32.self) }
        XCTAssertEqual(UInt32(littleEndian: disabledFlags), 0x01)
    }

    func testProxySyncDoesNotDisableSteamExeWinHTTPAndMatchesUpstreamDefaultConnectionSettingsLayout() throws {
        let proxy = SystemProxyConfiguration.parse(cfSettings: [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7890,
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 7890,
            "ExceptionsList": ["192.168.0.0/16"],
        ])

        // Proxy plan must never hardcode AppDefaults\steam.exe\DllOverrides or disable winhttp globally;
        // host proxy routing rules own direct vs proxied traffic decisions.
        let plan = WineRegistryCommandPlan.internetSettingsProxyPlan(proxy: proxy)
        XCTAssertFalse(
            plan.wineInvocations.contains(where: { $0.contains(WineRegistryCommandPlan.dllOverridesKey) }),
            "Proxy plan must never disable winhttp globally for non-Steam apps or child games"
        )
        XCTAssertFalse(
            plan.wineInvocations.contains(where: { $0.joined(separator: " ").localizedCaseInsensitiveContains("AppDefaults") }),
            "Proxy plan must not inject per-executable AppDefaults overrides (e.g., steam.exe winhttp=\"\")"
        )

        // Verify DefaultConnectionSettings binary layout matches upstream Wine `dlls/wininet/internet.c`
        // (`save_connection_settings`: header 0x46, counter, flags, proxy, bypass, autoconf=0, 40 zero bytes).
        let connData = proxy.defaultConnectionSettingsBinaryData()
        let expectedProxy = Data("127.0.0.1:7890".utf8)
        let expectedBypass = Data(proxy.windowsProxyOverrideValue().utf8)
        let expectedSize = 12 + 4 + expectedProxy.count + 4 + expectedBypass.count + 4 + 40
        XCTAssertEqual(connData.count, expectedSize)
        let version = connData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        let flags = connData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) }
        let proxyLen = Int(UInt32(littleEndian: connData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }))
        XCTAssertEqual(UInt32(littleEndian: version), 0x46)
        XCTAssertEqual(UInt32(littleEndian: flags), 0x03)
        XCTAssertEqual(connData[16..<(16 + proxyLen)], expectedProxy)
        let bypassLenOffset = 16 + proxyLen
        let bypassLen = Int(UInt32(littleEndian: connData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: bypassLenOffset, as: UInt32.self) }))
        XCTAssertEqual(connData[(bypassLenOffset + 4)..<(bypassLenOffset + 4 + bypassLen)], expectedBypass)
        let autoConfOffset = bypassLenOffset + 4 + bypassLen
        let autoConfLen = UInt32(littleEndian: connData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: autoConfOffset, as: UInt32.self) })
        XCTAssertEqual(autoConfLen, 0)
        XCTAssertEqual(connData[(autoConfOffset + 4)...], Data(repeating: 0, count: 40))

        let prefix = try makeTempDir("proxy-standard-sync")
        defer { try? FileManager.default.removeItem(at: prefix) }
        let synced = try WineRegistryEditor.syncInternetSettingsProxy(prefixPath: prefix.path, proxy: proxy)
        XCTAssertTrue(synced)
        let updatedUserReg = try String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)
        XCTAssertNil(
            WineRegistryEditor.readRegValue(
                in: updatedUserReg,
                section: "[Software\\\\Wine\\\\AppDefaults\\\\steam.exe\\\\DllOverrides]",
                key: "\"winhttp\""
            ),
            "Proxy sync must not write AppDefaults\\steam.exe\\DllOverrides winhttp override"
        )
        XCTAssertNil(
            WineRegistryEditor.readRegValue(
                in: updatedUserReg,
                section: "[Software\\\\Wine\\\\DllOverrides]",
                key: "\"winhttp\""
            ),
            "Global DllOverrides must not disable winhttp for non-Steam software"
        )
        XCTAssertFalse(
            try WineRegistryEditor.syncInternetSettingsProxy(prefixPath: prefix.path, proxy: proxy),
            "Subsequent proxy sync must remain idempotent"
        )
    }
}
