import CFNetwork
import Foundation

public struct ProxyEndpoint: Equatable, Hashable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int

    public init(scheme: String, host: String, port: Int) {
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    public var hostPort: String {
        "\(host):\(port)"
    }

    public var urlString: String {
        "\(scheme)://\(host):\(port)"
    }
}

/// CrossOver-aligned macOS system proxy configuration backed solely by
/// `CFNetworkCopySystemProxySettings()`. Never sniffs hardcoded ports such as `127.0.0.1:7890`.
public struct SystemProxyConfiguration: Equatable, Sendable {
    public static let mandatoryLoopbackEntries: [String] = [
        "localhost",
        "127.0.0.1",
        "[::1]",
        "*.local",
        "<local>",
    ]

    public static let disabled = SystemProxyConfiguration(
        httpProxy: nil,
        httpsProxy: nil,
        socksProxy: nil,
        exceptionsList: []
    )

    public let httpProxy: ProxyEndpoint?
    public let httpsProxy: ProxyEndpoint?
    public let socksProxy: ProxyEndpoint?
    public let exceptionsList: [String]

    public init(
        httpProxy: ProxyEndpoint? = nil,
        httpsProxy: ProxyEndpoint? = nil,
        socksProxy: ProxyEndpoint? = nil,
        exceptionsList: [String] = []
    ) {
        self.httpProxy = httpProxy
        self.httpsProxy = httpsProxy
        self.socksProxy = socksProxy
        self.exceptionsList = Self.normalizeExceptions(exceptionsList)
    }

    public var isEnabled: Bool {
        httpProxy != nil || httpsProxy != nil || socksProxy != nil
    }

    public var preferredEndpoint: ProxyEndpoint? {
        httpsProxy ?? httpProxy ?? socksProxy
    }

    public var preferredURLString: String? {
        preferredEndpoint?.urlString
    }

    /// Reads the live macOS SystemConfiguration proxy settings via `CFNetworkCopySystemProxySettings()`.
    public static func current() -> SystemProxyConfiguration {
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return .disabled
        }
        return parse(cfSettings: raw)
    }

    /// Pure parser for a `CFNetworkCopySystemProxySettings()` dictionary (injectable for unit tests).
    public static func parse(cfSettings: [String: Any]) -> SystemProxyConfiguration {
        let http = parseEndpoint(
            in: cfSettings,
            enableKey: kCFNetworkProxiesHTTPEnable as String,
            fallbackEnableKey: "HTTPEnable",
            hostKey: kCFNetworkProxiesHTTPProxy as String,
            fallbackHostKey: "HTTPProxy",
            portKey: kCFNetworkProxiesHTTPPort as String,
            fallbackPortKey: "HTTPPort",
            scheme: "http"
        )
        let https = parseEndpoint(
            in: cfSettings,
            enableKey: kCFNetworkProxiesHTTPSEnable as String,
            fallbackEnableKey: "HTTPSEnable",
            hostKey: kCFNetworkProxiesHTTPSProxy as String,
            fallbackHostKey: "HTTPSProxy",
            portKey: kCFNetworkProxiesHTTPSPort as String,
            fallbackPortKey: "HTTPSPort",
            scheme: "http"
        )
        let socks = parseEndpoint(
            in: cfSettings,
            enableKey: kCFNetworkProxiesSOCKSEnable as String,
            fallbackEnableKey: "SOCKSEnable",
            hostKey: kCFNetworkProxiesSOCKSProxy as String,
            fallbackHostKey: "SOCKSProxy",
            portKey: kCFNetworkProxiesSOCKSPort as String,
            fallbackPortKey: "SOCKSPort",
            scheme: "socks5"
        )
        let rawExceptions = (cfSettings[kCFNetworkProxiesExceptionsList as String] as? [String])
            ?? (cfSettings["ExceptionsList"] as? [String])
            ?? []
        return SystemProxyConfiguration(
            httpProxy: http,
            httpsProxy: https,
            socksProxy: socks,
            exceptionsList: rawExceptions
        )
    }

    /// Returns a POSIX comma-separated `NO_PROXY` / `no_proxy` string that always guarantees
    /// `localhost,127.0.0.1,[::1],*.local,<local>` plus any system `ExceptionsList` and existing entries.
    public func posixNoProxyValue(existing: String = "") -> String {
        Self.mergeBypassEntries(
            mandatoryFirst: Self.mandatoryLoopbackEntries,
            additional: Self.splitBypassEntries(existing) + exceptionsList,
            separator: ","
        )
    }

    /// Returns a Windows WinINet semicolon-separated `ProxyOverride` string that always guarantees
    /// `localhost;127.0.0.1;[::1];*.local;<local>` plus any system `ExceptionsList`.
    public func windowsProxyOverrideValue() -> String {
        Self.mergeBypassEntries(
            mandatoryFirst: Self.mandatoryLoopbackEntries,
            additional: exceptionsList,
            separator: ";"
        )
    }

    /// Formats the Windows `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ProxyServer` string.
    public func windowsProxyServerValue() -> String? {
        guard isEnabled else { return nil }
        if let httpProxy, let httpsProxy, httpProxy.hostPort == httpsProxy.hostPort {
            return httpProxy.hostPort
        }
        var parts: [String] = []
        if let httpProxy {
            parts.append("http=\(httpProxy.hostPort)")
        }
        if let httpsProxy {
            parts.append("https=\(httpsProxy.hostPort)")
        }
        if parts.isEmpty, let socksProxy {
            parts.append("socks=\(socksProxy.hostPort)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ";")
    }

    /// Formats the WinHTTP proxy string (`WinHttpSettings` does not support `socks=` endpoints).
    public func winHttpProxyServerValue() -> String? {
        if let httpProxy, let httpsProxy, httpProxy.hostPort == httpsProxy.hostPort {
            return httpProxy.hostPort
        }
        var parts: [String] = []
        if let httpProxy {
            parts.append("http=\(httpProxy.hostPort)")
        }
        if let httpsProxy {
            parts.append("https=\(httpsProxy.hostPort)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ";")
    }

    /// Encodes the `REG_BINARY` blob for
    /// `HKLM\Software\[Wow6432Node\]Microsoft\Windows\CurrentVersion\Internet Settings\Connections\WinHttpSettings`
    /// matching Wine's `winhttp.dll` (`WinHttpGetDefaultProxyConfiguration` / `WinHttpSetDefaultProxyConfiguration`).
    public func winHttpSettingsBinaryData() -> Data {
        var data = Data()
        func appendUInt32LE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        appendUInt32LE(0x18)
        appendUInt32LE(0x00)
        if let server = winHttpProxyServerValue(), !server.isEmpty {
            let proxyBytes = Data(server.utf8)
            let bypassBytes = Data(windowsProxyOverrideValue().utf8)
            appendUInt32LE(0x03) // PROXY_TYPE_DIRECT | PROXY_TYPE_PROXY
            appendUInt32LE(UInt32(proxyBytes.count))
            data.append(proxyBytes)
            appendUInt32LE(UInt32(bypassBytes.count))
            data.append(bypassBytes)
        } else {
            appendUInt32LE(0x01) // PROXY_TYPE_DIRECT (no proxy)
            appendUInt32LE(0x00)
            appendUInt32LE(0x00)
        }
        return data
    }

    /// Encodes the `REG_BINARY` blob for
    /// `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Connections\DefaultConnectionSettings`
    /// used by WinINet, WinHTTP (`WinHttpGetIEProxyConfigForCurrentUser`), Chromium/Electron, and .NET.
    public func defaultConnectionSettingsBinaryData() -> Data {
        var data = Data()
        func appendUInt32LE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        appendUInt32LE(0x46) // Windows/IE DefaultConnectionSettings header version
        appendUInt32LE(0x01) // change counter
        if isEnabled, let server = windowsProxyServerValue(), !server.isEmpty {
            let proxyBytes = Data(server.utf8)
            let bypassBytes = Data(windowsProxyOverrideValue().utf8)
            appendUInt32LE(0x03) // PROXY_TYPE_DIRECT | PROXY_TYPE_PROXY
            appendUInt32LE(UInt32(proxyBytes.count))
            data.append(proxyBytes)
            appendUInt32LE(UInt32(bypassBytes.count))
            data.append(bypassBytes)
        } else {
            appendUInt32LE(0x01) // PROXY_TYPE_DIRECT
            appendUInt32LE(0x00)
            appendUInt32LE(0x00)
        }
        appendUInt32LE(0x00) // AutoConfigURL length = 0
        // Match upstream Wine `dlls/wininet/internet.c` (`save_connection_settings`: `sizeof(DWORD) * 10`).
        data.append(contentsOf: [UInt8](repeating: 0, count: 40))
        return data
    }

    /// Formats binary data as continuous uppercase hex suitable for `reg add /t REG_BINARY /d <HEX>`.
    public static func regAddHexString(from data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    /// Formats binary data as a Wine `.reg` value (`hex:18,00,...`).
    public static func wineRegHexValue(from data: Data) -> String {
        "hex:" + data.map { String(format: "%02x", $0) }.joined(separator: ",")
    }

    /// Builds a `URLSessionConfiguration.connectionProxyDictionary` matching the active macOS system proxy,
    /// including `ExceptionsList` with mandatory loopback protection. Returns `nil` when disabled.
    public func urlSessionProxyDictionary() -> [AnyHashable: Any]? {
        guard isEnabled else { return nil }
        var dict: [AnyHashable: Any] = [:]
        if let httpProxy {
            dict[kCFNetworkProxiesHTTPEnable as String] = 1
            dict[kCFNetworkProxiesHTTPProxy as String] = httpProxy.host
            dict[kCFNetworkProxiesHTTPPort as String] = httpProxy.port
        }
        if let httpsProxy {
            dict[kCFNetworkProxiesHTTPSEnable as String] = 1
            dict[kCFNetworkProxiesHTTPSProxy as String] = httpsProxy.host
            dict[kCFNetworkProxiesHTTPSPort as String] = httpsProxy.port
        }
        if let socksProxy {
            dict[kCFNetworkProxiesSOCKSEnable as String] = 1
            dict[kCFNetworkProxiesSOCKSProxy as String] = socksProxy.host
            dict[kCFNetworkProxiesSOCKSPort as String] = socksProxy.port
        }
        dict[kCFNetworkProxiesExceptionsList as String] = Self.mergeBypassList(
            mandatoryFirst: Self.mandatoryLoopbackEntries,
            additional: exceptionsList
        )
        return dict
    }

    /// Applies the active macOS system proxy to a child process environment (Wine, curl, winetricks),
    /// or cleanly strips all 6 proxy variables when the system proxy is disabled.
    public func applyProxyEnvironment(to env: inout [String: String]) {
        SteamCompat.stripInheritedProxyEnvironment(from: &env)
        guard isEnabled else { return }

        if let httpProxy {
            env["http_proxy"] = httpProxy.urlString
            env["HTTP_PROXY"] = httpProxy.urlString
        }
        if let httpsProxy {
            env["https_proxy"] = httpsProxy.urlString
            env["HTTPS_PROXY"] = httpsProxy.urlString
        }
        if let socksProxy {
            env["all_proxy"] = socksProxy.urlString
            env["ALL_PROXY"] = socksProxy.urlString
        }

        let merged = posixNoProxyValue(existing: env["NO_PROXY"] ?? env["no_proxy"] ?? "")
        env["NO_PROXY"] = merged
        env["no_proxy"] = merged
    }

    /// Computes the effective proxy configuration for a single app after applying highest-priority `userEnv`
    /// overrides (e.g. an app explicitly setting `HTTP_PROXY=""` disables proxy for that app, or setting a
    /// custom URL overrides the system proxy).
    public func effective(forUserEnv userEnv: [String: String]) -> SystemProxyConfiguration {
        let proxyKeys = Set(SteamCompat.proxyEnvironmentKeys)
        let explicitProxyEntries = userEnv.filter { proxyKeys.contains($0.key) }
        guard !explicitProxyEntries.isEmpty else {
            return self
        }

        func resolveOverride(keys: [String], defaultScheme: String, fallback: ProxyEndpoint?) -> ProxyEndpoint? {
            for key in keys {
                if let raw = userEnv[key] {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        return nil
                    }
                    return Self.parseProxyURL(trimmed, defaultScheme: defaultScheme)
                }
            }
            return fallback
        }

        let explicitAll = resolveOverride(keys: ["ALL_PROXY", "all_proxy"], defaultScheme: "socks5", fallback: nil)
        let resolvedHTTP = resolveOverride(keys: ["HTTP_PROXY", "http_proxy"], defaultScheme: "http", fallback: httpProxy)
        let resolvedHTTPS = resolveOverride(keys: ["HTTPS_PROXY", "https_proxy"], defaultScheme: "http", fallback: httpsProxy)
        let resolvedSOCKS: ProxyEndpoint?
        if userEnv.keys.contains("ALL_PROXY") || userEnv.keys.contains("all_proxy") {
            resolvedSOCKS = explicitAll
        } else {
            resolvedSOCKS = socksProxy
        }

        let extraNoProxy = Self.splitBypassEntries(userEnv["NO_PROXY"] ?? userEnv["no_proxy"] ?? "")
        return SystemProxyConfiguration(
            httpProxy: resolvedHTTP,
            httpsProxy: resolvedHTTPS,
            socksProxy: resolvedSOCKS,
            exceptionsList: exceptionsList + extraNoProxy
        )
    }

    public static func parseProxyURL(_ raw: String, defaultScheme: String = "http") -> ProxyEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.contains("://") ? trimmed : "\(defaultScheme)://\(trimmed)"
        guard let parsed = URL(string: normalized),
              let host = parsed.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              let port = parsed.port,
              port > 0, port <= 65_535 else {
            return nil
        }
        let scheme = (parsed.scheme?.lowercased().isEmpty == false) ? parsed.scheme!.lowercased() : defaultScheme
        return ProxyEndpoint(scheme: scheme, host: host, port: port)
    }

    private static func parseEndpoint(
        in settings: [String: Any],
        enableKey: String,
        fallbackEnableKey: String,
        hostKey: String,
        fallbackHostKey: String,
        portKey: String,
        fallbackPortKey: String,
        scheme: String
    ) -> ProxyEndpoint? {
        let enabledVal = settings[enableKey] ?? settings[fallbackEnableKey]
        let isEnabled: Bool
        if let intVal = enabledVal as? Int {
            isEnabled = intVal != 0
        } else if let numVal = enabledVal as? NSNumber {
            isEnabled = numVal.intValue != 0
        } else if let boolVal = enabledVal as? Bool {
            isEnabled = boolVal
        } else {
            isEnabled = false
        }
        guard isEnabled else { return nil }

        let rawHost = (settings[hostKey] as? String) ?? (settings[fallbackHostKey] as? String) ?? ""
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }

        let rawPort = settings[portKey] ?? settings[fallbackPortKey]
        let port: Int
        if let intPort = rawPort as? Int {
            port = intPort
        } else if let numPort = rawPort as? NSNumber {
            port = numPort.intValue
        } else if let strPort = rawPort as? String, let parsed = Int(strPort.trimmingCharacters(in: .whitespacesAndNewlines)) {
            port = parsed
        } else {
            return nil
        }
        guard port > 0, port <= 65_535 else { return nil }
        return ProxyEndpoint(scheme: scheme, host: host, port: port)
    }

    private static func normalizeExceptions(_ entries: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in entries {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func splitBypassEntries(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func mergeBypassList(mandatoryFirst: [String], additional: [String]) -> [String] {
        var merged: [String] = []
        var seen = Set<String>()
        for entry in mandatoryFirst + additional {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                merged.append(trimmed)
            }
        }
        return merged
    }

    private static func mergeBypassEntries(
        mandatoryFirst: [String],
        additional: [String],
        separator: String
    ) -> String {
        mergeBypassList(mandatoryFirst: mandatoryFirst, additional: additional)
            .joined(separator: separator)
    }
}
