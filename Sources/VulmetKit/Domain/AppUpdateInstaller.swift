import Foundation

public enum AppUpdateInstallState: Equatable, Sendable {
    case idle
    case downloading(version: String)
    case verifying(version: String)
    case readyToInstall(
        version: String,
        stagedAppPath: String,
        stagingRootPath: String,
        sha256: String
    )
    case installing(version: String)
    case failed(version: String, message: String)

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .installing:
            return true
        case .idle, .readyToInstall, .failed:
            return false
        }
    }
}

public struct ValidatedAppBundleInfo: Equatable, Sendable {
    public let appURL: URL
    public let bundleIdentifier: String
    public let shortVersion: String
    public let executablePath: String

    public init(
        appURL: URL,
        bundleIdentifier: String,
        shortVersion: String,
        executablePath: String
    ) {
        self.appURL = appURL
        self.bundleIdentifier = bundleIdentifier
        self.shortVersion = shortVersion
        self.executablePath = executablePath
    }
}

public enum AppUpdateInstallError: LocalizedError, Equatable {
    case missingAppBundle(String)
    case ambiguousAppBundles([String])
    case missingInfoPlist(String)
    case bundleIdentifierMismatch(expected: String, actual: String?)
    case missingExecutable(String)
    case codeSignatureInvalid(String)
    case targetNotWritable(String)
    case atomicReplaceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingAppBundle(let dir):
            return "更新包解压后未找到有效的 .app 应用包：\(dir)"
        case .ambiguousAppBundles(let names):
            return "更新包包含多个 .app（\(names.joined(separator: ", "))），出于安全考虑已中止安装。"
        case .missingInfoPlist(let path):
            return "更新包缺少有效的 Info.plist：\(path)"
        case let .bundleIdentifierMismatch(expected, actual):
            return "更新包 Bundle ID 校验失败（期望 \(expected)，实际 \(actual ?? "缺失")）。"
        case .missingExecutable(let path):
            return "更新包缺少可执行文件：\(path)"
        case .codeSignatureInvalid(let detail):
            return "更新包代码签名校验未通过：\(detail)"
        case .targetNotWritable(let path):
            return "目标安装目录不可写：\(path)"
        case .atomicReplaceFailed(let reason):
            return "原子替换应用失败：\(reason)"
        }
    }
}

public enum AppUpdateInstaller {
    public static let expectedBundleIdentifier = "org.vulmet.app"
    public static let canonicalAppURL = URL(fileURLWithPath: "/Applications/Vulmet.app", isDirectory: true)

    /// Locates the single `.app` bundle inside an extracted update directory.
    public static func findSingleAppBundle(in extractedDir: URL) throws -> URL {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: extractedDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw AppUpdateInstallError.missingAppBundle(extractedDir.path)
        }
        let appBundles = entries.filter { entry in
            entry.pathExtension.lowercased() == "app"
                && ((try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
        }
        if appBundles.isEmpty {
            throw AppUpdateInstallError.missingAppBundle(extractedDir.path)
        }
        if appBundles.count > 1 {
            throw AppUpdateInstallError.ambiguousAppBundles(appBundles.map(\.lastPathComponent).sorted())
        }
        return appBundles[0]
    }

    /// Validates an extracted `.app` bundle's `Info.plist`, `CFBundleIdentifier`, executable,
    /// and strict deep code signature (`codesign --verify --deep --strict`).
    public static func validateExtractedAppBundle(
        at appURL: URL,
        expectedBundleID: String = expectedBundleIdentifier,
        verifyCodeSignature: ((URL) throws -> Void)? = nil
    ) throws -> ValidatedAppBundleInfo {
        let fm = FileManager.default
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plistObj = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
              let info = plistObj as? [String: Any] else {
            throw AppUpdateInstallError.missingInfoPlist(plistURL.path)
        }

        let actualID = (info["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard actualID == expectedBundleID else {
            throw AppUpdateInstallError.bundleIdentifierMismatch(expected: expectedBundleID, actual: actualID)
        }

        let execName = (info["CFBundleExecutable"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !execName.isEmpty else {
            throw AppUpdateInstallError.missingExecutable(appURL.path)
        }
        let execURL = appURL
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(execName)
        guard fm.isExecutableFile(atPath: execURL.path) else {
            throw AppUpdateInstallError.missingExecutable(execURL.path)
        }

        if let verifyCodeSignature {
            try verifyCodeSignature(appURL)
        } else {
            try verifyCodeSignatureStrict(at: appURL)
        }

        let shortVersion = AppUpdateChecker.currentAppVersion(infoDictionary: info)
        return ValidatedAppBundleInfo(
            appURL: appURL,
            bundleIdentifier: expectedBundleID,
            shortVersion: shortVersion,
            executablePath: execURL.path
        )
    }

    /// Runs `/usr/bin/codesign --verify --deep --strict` on `appURL`.
    public static func verifyCodeSignatureStrict(at appURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["--verify", "--deep", "--strict", appURL.path]
        proc.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        proc.standardInput = FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            throw AppUpdateInstallError.codeSignatureInvalid(error.localizedDescription)
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let detail = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "codesign exit \(proc.terminationStatus)"
            throw AppUpdateInstallError.codeSignatureInvalid(detail.isEmpty ? "exit \(proc.terminationStatus)" : detail)
        }
    }

    /// Atomically replaces `destinationAppURL` with `stagedAppURL` using a hidden same-directory
    /// staging container so a second visible `.app` never remains on disk and failures roll back cleanly.
    public static func atomicReplaceAppBundle(
        at destinationAppURL: URL,
        with stagedAppURL: URL
    ) throws {
        let fm = FileManager.default
        let parentDir = destinationAppURL.deletingLastPathComponent()
        guard fm.fileExists(atPath: stagedAppURL.path) else {
            throw AppUpdateInstallError.missingAppBundle(stagedAppURL.path)
        }
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let stageContainer = parentDir.appendingPathComponent(
            ".Vulmet.update.\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: stageContainer, withIntermediateDirectories: true)
        let stagedCopy = stageContainer.appendingPathComponent(destinationAppURL.lastPathComponent, isDirectory: true)
        let backupURL = stageContainer.appendingPathComponent("previous.app", isDirectory: true)

        defer {
            try? fm.removeItem(at: stageContainer)
        }

        do {
            try fm.copyItem(at: stagedAppURL, to: stagedCopy)
        } catch {
            throw AppUpdateInstallError.atomicReplaceFailed("准备暂存副本失败：\(error.localizedDescription)")
        }

        let hadExisting = fm.fileExists(atPath: destinationAppURL.path)
        if hadExisting {
            do {
                try fm.moveItem(at: destinationAppURL, to: backupURL)
            } catch {
                throw AppUpdateInstallError.atomicReplaceFailed("备份旧应用失败：\(error.localizedDescription)")
            }
        }

        do {
            try fm.moveItem(at: stagedCopy, to: destinationAppURL)
        } catch {
            if hadExisting && fm.fileExists(atPath: backupURL.path) {
                try? fm.moveItem(at: backupURL, to: destinationAppURL)
            }
            throw AppUpdateInstallError.atomicReplaceFailed("原子替换目标失败：\(error.localizedDescription)")
        }
    }

    /// Generates a self-contained `/bin/sh` script that waits for the running Vulmet PID to exit,
    /// atomically replaces `targetAppURL` with `stagedAppURL` (zero leftover second `.app`),
    /// verifies `codesign`, refreshes Launch Services, cleans up `stagingRootURL`, and relaunches.
    public static func buildPostExitInstallScript(
        stagedAppURL: URL,
        targetAppURL: URL = canonicalAppURL,
        stagingRootURL: URL,
        waitForPID: Int32
    ) -> String {
        func shQuote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let targetDir = targetAppURL.deletingLastPathComponent().path
        let appName = targetAppURL.lastPathComponent
        return """
        #!/bin/sh
        set -eu
        PID=\(waitForPID)
        STAGED_APP=\(shQuote(stagedAppURL.path))
        TARGET_APP=\(shQuote(targetAppURL.path))
        TARGET_DIR=\(shQuote(targetDir))
        STAGING_ROOT=\(shQuote(stagingRootURL.path))
        LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

        i=0
        while [ "$i" -lt 100 ]; do
          if ! kill -0 "$PID" 2>/dev/null; then
            break
          fi
          sleep 0.1
          i=$((i + 1))
        done

        INSTALL_STAGE=$(mktemp -d "${TARGET_DIR}/.Vulmet.update.XXXXXX")
        cleanup() {
          rm -rf "$INSTALL_STAGE" "$STAGING_ROOT" 2>/dev/null || true
        }
        trap cleanup EXIT

        STAGED_TARGET="${INSTALL_STAGE}/\(appName)"
        PREV_BACKUP="${INSTALL_STAGE}/previous.app"
        /usr/bin/ditto "$STAGED_APP" "$STAGED_TARGET"
        /usr/bin/xattr -dr com.apple.quarantine "$STAGED_TARGET" >/dev/null 2>&1 || true
        /usr/bin/codesign --verify --deep --strict "$STAGED_TARGET"

        if [ -e "$TARGET_APP" ]; then
          mv "$TARGET_APP" "$PREV_BACKUP"
        fi
        if mv "$STAGED_TARGET" "$TARGET_APP"; then
          rm -rf "$PREV_BACKUP"
        else
          if [ -e "$PREV_BACKUP" ]; then
            mv "$PREV_BACKUP" "$TARGET_APP" || true
          fi
          exit 1
        fi

        if [ -x "$LSREGISTER" ]; then
          "$LSREGISTER" -u "$STAGED_APP" >/dev/null 2>&1 || true
          "$LSREGISTER" -gc >/dev/null 2>&1 || true
          "$LSREGISTER" -f "$TARGET_APP" >/dev/null 2>&1 || true
        fi

        rm -rf "$INSTALL_STAGE" "$STAGING_ROOT" 2>/dev/null || true
        /usr/bin/open "$TARGET_APP"
        """
    }
}
