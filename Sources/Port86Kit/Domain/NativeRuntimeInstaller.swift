import Foundation

public struct NativeRuntimeArtifact: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let architecture: String
    public let downloadURL: URL
    public let cacheFilename: String
    public let expectedSizeBytes: Int64
    public let minValidBytes: Int64
    public let silentArguments: [String]
    public let verifyRelativePaths: [String]

    public init(
        id: String,
        displayName: String,
        architecture: String,
        downloadURL: URL,
        cacheFilename: String,
        expectedSizeBytes: Int64,
        minValidBytes: Int64,
        silentArguments: [String],
        verifyRelativePaths: [String]
    ) {
        self.id = id
        self.displayName = displayName
        self.architecture = architecture
        self.downloadURL = downloadURL
        self.cacheFilename = cacheFilename
        self.expectedSizeBytes = expectedSizeBytes
        self.minValidBytes = minValidBytes
        self.silentArguments = silentArguments
        self.verifyRelativePaths = verifyRelativePaths
    }
}

public struct NativeRuntimePackage: Equatable, Sendable {
    public let verb: String
    public let displayName: String
    public let preferDirectFirst: Bool
    public let acceptedExitCodes: Set<Int32>
    public let artifacts: [NativeRuntimeArtifact]

    public init(
        verb: String,
        displayName: String,
        preferDirectFirst: Bool,
        acceptedExitCodes: Set<Int32>,
        artifacts: [NativeRuntimeArtifact]
    ) {
        self.verb = verb
        self.displayName = displayName
        self.preferDirectFirst = preferDirectFirst
        self.acceptedExitCodes = acceptedExitCodes
        self.artifacts = artifacts
    }
}

public enum PEValidationResult: Equatable, Sendable {
    case valid(sizeBytes: Int64)
    case invalid(reason: String)

    public var isValid: Bool {
        if case .valid = self { return true }
        return false
    }
}

public struct RuntimeVerbPartition: Equatable, Sendable {
    public let native: [String]
    public let winetricks: [String]

    public init(native: [String], winetricks: [String]) {
        self.native = native
        self.winetricks = winetricks
    }
}

/// Native high-speed runtime installer definitions, cache paths, PE header validation,
/// and `winetricks.log` bookkeeping for high-frequency runtimes (such as `vcrun2022`).
public enum NativeRuntimeInstaller {
    public static let vcRedistX64URL = URL(
        string: "https://aka.ms/vs/17/release/vc_redist.x64.exe"
    )!
    public static let vcRedistX86URL = URL(
        string: "https://aka.ms/vs/17/release/vc_redist.x86.exe"
    )!

    public static let vcrun2022Package = NativeRuntimePackage(
        verb: "vcrun2022",
        displayName: "Visual C++ 2015-2022 Redistributable (x64 + x86)",
        preferDirectFirst: true,
        // 0 = success, 3010 = success (reboot required), 1638 = newer version already installed
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "vcrun2022-x64",
                displayName: "vc_redist.x64.exe",
                architecture: "x64",
                downloadURL: vcRedistX64URL,
                cacheFilename: "vc_redist.x64.exe",
                expectedSizeBytes: 25_500_000,
                minValidBytes: 5_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/system32/vcruntime140.dll",
                    "drive_c/windows/system32/msvcp140.dll",
                ]
            ),
            NativeRuntimeArtifact(
                id: "vcrun2022-x86",
                displayName: "vc_redist.x86.exe",
                architecture: "x86",
                downloadURL: vcRedistX86URL,
                cacheFilename: "vc_redist.x86.exe",
                expectedSizeBytes: 14_000_000,
                minValidBytes: 5_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/syswow64/vcruntime140.dll",
                    "drive_c/windows/syswow64/msvcp140.dll",
                ]
            ),
        ]
    )

    public static let supportedPackages: [String: NativeRuntimePackage] = [
        "vcrun2022": vcrun2022Package,
    ]

    public static func package(for verb: String) -> NativeRuntimePackage? {
        let key = verb.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return supportedPackages[key]
    }

    public static func supportsNativeInstall(verb: String) -> Bool {
        package(for: verb) != nil
    }

    /// Partitions requested verbs into native high-speed installers first,
    /// leaving long-tail verbs for managed Winetricks execution.
    public static func partitionVerbs(_ verbs: [String]) -> RuntimeVerbPartition {
        var native: [String] = []
        var winetricks: [String] = []
        var seen = Set<String>()
        for raw in verbs {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = clean.lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            if supportsNativeInstall(verb: key) {
                native.append(key)
            } else {
                winetricks.append(clean)
            }
        }
        return RuntimeVerbPartition(native: native, winetricks: winetricks)
    }

    public static func cacheDirectoryURL(supportDir: URL) -> URL {
        supportDir.appendingPathComponent("Cache/Runtimes", isDirectory: true)
    }

    public static func cachedArtifactURL(
        for artifact: NativeRuntimeArtifact,
        supportDir: URL
    ) -> URL {
        cacheDirectoryURL(supportDir: supportDir)
            .appendingPathComponent(artifact.architecture, isDirectory: true)
            .appendingPathComponent(artifact.cacheFilename)
    }

    /// Validates a downloaded Windows PE executable (`.exe` / `.dll`) by checking
    /// minimum byte size and DOS `MZ` header (plus optional `PE\0\0` signature when `e_lfanew` is present).
    public static func validatePEExecutable(
        at url: URL,
        minBytes: Int64 = 65_536
    ) -> PEValidationResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return .invalid(reason: "文件不存在：\(url.lastPathComponent)")
        }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let sizeNum = attrs[.size] as? NSNumber else {
            return .invalid(reason: "无法读取文件大小：\(url.lastPathComponent)")
        }
        let fileSize = sizeNum.int64Value
        guard fileSize >= minBytes else {
            return .invalid(
                reason: "安装包体积异常（\(fileSize) 字节，低于最小要求 \(minBytes) 字节），可能被网络重定向或下载中断"
            )
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .invalid(reason: "无法打开安装包文件：\(url.lastPathComponent)")
        }
        defer { try? handle.close() }

        let header = (try? handle.read(upToCount: 64)) ?? Data()
        guard header.count >= 2, header[0] == 0x4D, header[1] == 0x5A else {
            return .invalid(
                reason: "安装包缺少有效的 Windows PE (MZ) 文件头，可能下载到了错误页面或 HTML 重定向"
            )
        }
        if header.count >= 64 {
            let peOffset = UInt32(header[60])
                | (UInt32(header[61]) << 8)
                | (UInt32(header[62]) << 16)
                | (UInt32(header[63]) << 24)
            if peOffset >= 64, Int64(peOffset) + 4 <= fileSize {
                try? handle.seek(toOffset: UInt64(peOffset))
                let sig = (try? handle.read(upToCount: 4)) ?? Data()
                if sig.count == 4,
                   !(sig[0] == 0x50 && sig[1] == 0x45 && sig[2] == 0x00 && sig[3] == 0x00) {
                    return .invalid(
                        reason: "安装包 PE 签名校验失败（偏移 0x\(String(peOffset, radix: 16)) 处非 PE\\0\\0）"
                    )
                }
            }
        }
        return .valid(sizeBytes: fileSize)
    }

    /// Verifies that all expected DLLs for the package exist inside the target Wine prefix.
    public static func missingVerificationFiles(
        for package: NativeRuntimePackage,
        prefixPath: String
    ) -> [String] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        var missing: [String] = []
        for artifact in package.artifacts {
            for rel in artifact.verifyRelativePaths {
                let full = root.appendingPathComponent(rel).path
                if !fm.fileExists(atPath: full) {
                    missing.append(rel)
                }
            }
        }
        return missing
    }

    /// Idempotently appends an installed verb to `<prefix>/winetricks.log` so both
    /// Port86 and Winetricks recognize the runtime as installed.
    public static func recordInstalledVerb(
        _ verb: String,
        prefixPath: String
    ) throws {
        let clean = verb.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let logURL = root.appendingPathComponent("winetricks.log")
        var lines: [String] = []
        if let existing = try? String(contentsOf: logURL, encoding: .utf8) {
            lines = existing
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if !lines.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            lines.append(clean)
            let output = lines.joined(separator: "\n") + "\n"
            try output.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    /// Formats human-readable download progress including MB/MB and speed.
    public static func formatDownloadProgress(
        label: String,
        writtenBytes: Int64,
        totalBytes: Int64,
        bytesPerSecond: Double?
    ) -> String {
        let writtenMB = Double(max(0, writtenBytes)) / 1_048_576.0
        let totalStr: String
        if totalBytes > 0 {
            let totalMB = Double(totalBytes) / 1_048_576.0
            totalStr = String(format: "%.1f MB", totalMB)
        } else {
            totalStr = "?"
        }
        let sizePart = String(format: "%.1f MB / %@", writtenMB, totalStr)
        if let bps = bytesPerSecond, bps > 1_024 {
            let speedStr: String
            if bps >= 1_048_576 {
                speedStr = String(format: "%.1f MB/s", bps / 1_048_576.0)
            } else {
                speedStr = String(format: "%.0f KB/s", bps / 1_024.0)
            }
            return "正在下载 \(label) — \(sizePart) (\(speedStr))"
        }
        return "正在下载 \(label) — \(sizePart)"
    }

    /// Formats `MM:SS` elapsed duration for long-running task subtitles.
    public static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
