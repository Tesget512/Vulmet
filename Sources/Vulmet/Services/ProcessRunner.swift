import CFNetwork
import CryptoKit
import Darwin
import Foundation
import VulmetKit

enum URLSessionProxyMode: Equatable, Sendable {
    /// Uses macOS CFNetwork system proxy settings & `ExceptionsList` natively.
    case system
    /// Explicitly bypasses system proxies for a direct connection attempt.
    case direct
    /// Applies a specific `SystemProxyConfiguration` (or bypasses when disabled).
    case explicit(SystemProxyConfiguration)
}

/// Wraps errors raised by a local `postDownloadValidator` so download retry logic
/// distinguishes local file/format validation failures from network or proxy transport errors.
struct DownloadPostValidationError: LocalizedError, Sendable {
    let underlyingDescription: String

    init(_ error: Error) {
        self.underlyingDescription = error.localizedDescription
    }

    var errorDescription: String? { underlyingDescription }
}

func isLocalDownloadValidationError(_ error: Error) -> Bool {
    if error is DownloadPostValidationError || error is DownloadChecksumError {
        return true
    }
    let ns = error as NSError
    return ns.domain == "VulmetFonts"
}

private func readAllPipeSafely(_ handle: FileHandle) -> Data {
    let fd = handle.fileDescriptor
    guard fd >= 0 else { return Data() }
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
        let n = Darwin.read(fd, &buffer, buffer.count)
        if n > 0 {
            result.append(contentsOf: buffer[0..<n])
        } else if n == 0 {
            break
        } else {
            if errno == EINTR { continue }
            break
        }
    }
    return result
}

private func makeSafePipeReadSource(
    handle: FileHandle,
    isErr: Bool,
    queue: DispatchQueue,
    ioGroup: DispatchGroup,
    onChunk: @escaping @Sendable (Data, Bool) -> Void
) -> DispatchSourceRead? {
    let fd = handle.fileDescriptor
    guard fd >= 0 else {
        try? handle.close()
        return nil
    }
    let flags = Darwin.fcntl(fd, F_GETFL, 0)
    if flags >= 0 {
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    ioGroup.enter()

    source.setEventHandler {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var reads = 0
        while reads < 64 {
            if source.isCancelled { break }
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                reads += 1
                onChunk(Data(buffer[0..<n]), isErr)
            } else if n == 0 {
                source.cancel()
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { break }
                source.cancel()
                break
            }
        }
    }

    source.setCancelHandler {
        // Keep `handle` alive until cancelled; closing exclusively inside cancelHandler
        // guarantees the FD is never closed concurrently with an active read.
        try? handle.close()
        ioGroup.leave()
    }

    source.resume()
    return source
}

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

final class StreamCaptureState: @unchecked Sendable {
    private let lock = NSLock()
    var outBuf = Data()
    var errBuf = Data()
    var didResume = false

    func appendOut(_ data: Data) {
        lock.lock()
        outBuf.append(data)
        lock.unlock()
    }

    func appendErr(_ data: Data) {
        lock.lock()
        errBuf.append(data)
        lock.unlock()
    }

    func claimResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if didResume { return false }
        didResume = true
        return true
    }

    func finish(remOut: Data, remErr: Data) -> (shouldResume: Bool, outStr: String, errStr: String) {
        lock.lock()
        defer { lock.unlock() }
        if !remOut.isEmpty { outBuf.append(remOut) }
        if !remErr.isEmpty { errBuf.append(remErr) }
        let outStr = String(data: outBuf, encoding: .utf8) ?? ""
        let errStr = String(data: errBuf, encoding: .utf8) ?? ""
        let shouldResume = !didResume
        didResume = true
        return (shouldResume, outStr, errStr)
    }
}

final class StreamingLineState: @unchecked Sendable {
    private let lock = NSLock()
    var decoder = StreamingLineDecoder()

    func append(_ text: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return decoder.append(text)
    }

    func finish() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return decoder.finish()
    }
}

final class DownloadSpeedTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let startedAt = Date()
    private var lastSampleDate = Date()
    private var lastSampleBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    func record(totalBytesWritten: Int64) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let dt = now.timeIntervalSince(lastSampleDate)
        if dt >= 0.35 {
            let delta = max(0, totalBytesWritten - lastSampleBytes)
            let instant = Double(delta) / dt
            smoothedSpeed = smoothedSpeed <= 0 ? instant : (smoothedSpeed * 0.65 + instant * 0.35)
            lastSampleDate = now
            lastSampleBytes = totalBytesWritten
            return smoothedSpeed
        }
        if smoothedSpeed > 0 {
            return smoothedSpeed
        }
        let totalElapsed = now.timeIntervalSince(startedAt)
        guard totalElapsed > 0.1, totalBytesWritten > 0 else { return nil }
        return Double(totalBytesWritten) / totalElapsed
    }
}

final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let interval: TimeInterval
    private var lastEmit: CFAbsoluteTime = 0

    init(interval: TimeInterval = 0.1) {
        self.interval = interval
    }

    func shouldEmit(force: Bool = false) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        defer { lock.unlock() }
        if force || lastEmit == 0 || (now - lastEmit) >= interval {
            lastEmit = now
            return true
        }
        return false
    }
}

final class EngineDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let expectedTotalHint: Int64
    private let expectedSha256: String?
    private let computeSha256: Bool
    private let postDownloadValidator: (@Sendable (URL) throws -> Void)?
    private let onProgress: @Sendable (Int64, Int64) -> Void
    var continuation: CheckedContinuation<String?, Error>?
    private let lock = NSLock()
    var finished = false

    init(
        destinationURL: URL,
        expectedTotalHint: Int64,
        expectedSha256: String? = nil,
        computeSha256: Bool = false,
        postDownloadValidator: (@Sendable (URL) throws -> Void)? = nil,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        continuation: CheckedContinuation<String?, Error>
    ) {
        self.destinationURL = destinationURL
        self.expectedTotalHint = expectedTotalHint
        self.expectedSha256 = expectedSha256
        self.computeSha256 = computeSha256
        self.postDownloadValidator = postDownloadValidator
        self.onProgress = onProgress
        self.continuation = continuation
    }

    func complete(_ result: Result<String?, Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        lock.unlock()
        switch result {
        case .success(let sha):
            cont.resume(returning: sha)
        case .failure(let err):
            cont.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotalHint
        onProgress(totalBytesWritten, total)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            complete(.failure(NSError(domain: "VulmetDownload", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])))
            return
        }
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        let stagedURL = parentDir.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).download-\(UUID().uuidString).tmp"
        )
        var promoted = false
        defer {
            if !promoted {
                try? fm.removeItem(at: stagedURL)
            }
        }
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            // Stage into a unique temporary file on the same volume as destinationURL
            // so validation and atomic replacement never destroy an existing valid cache file.
            try fm.moveItem(at: location, to: stagedURL)

            var computedSha: String? = nil
            if let expectedSha256, !expectedSha256.isEmpty {
                computedSha = try DownloadSourceResolver.verifyFileSHA256(
                    at: stagedURL,
                    expectedHex: expectedSha256,
                    removeOnMismatch: true
                )
            } else if computeSha256 {
                computedSha = try DownloadSourceResolver.computeFileSHA256(at: stagedURL)
            }

            if let postDownloadValidator {
                do {
                    try postDownloadValidator(stagedURL)
                } catch {
                    throw DownloadPostValidationError(error)
                }
            }

            try DownloadSourceResolver.atomicReplaceFile(at: destinationURL, with: stagedURL)
            promoted = true
            complete(.success(computedSha))
        } catch {
            complete(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            complete(.failure(error))
        } else {
            complete(.failure(NSError(domain: "VulmetDownload", code: -1, userInfo: [NSLocalizedDescriptionKey: "Download incomplete"])))
        }
    }
}

// MARK: - Pure Swift Process, Proxy & Download Runner

@MainActor
extension BackendService {
    /// Reads the live macOS `SystemConfiguration` proxy settings via `CFNetworkCopySystemProxySettings()`.
    /// Never sniffs hardcoded local ports (e.g. `127.0.0.1:7890`).
    nonisolated static func resolveSystemProxySync() -> SystemProxyConfiguration {
        SystemProxyConfiguration.current()
    }

    func resolveSystemProxy() -> SystemProxyConfiguration {
        Self.resolveSystemProxySync()
    }

    func resolveSystemProxyAsync() async -> SystemProxyConfiguration {
        await Task.detached(priority: .utility) {
            Self.resolveSystemProxySync()
        }.value
    }

    nonisolated static func resolvePreferredProxySync() -> (url: String, host: String, port: Int)? {
        guard let endpoint = Self.resolveSystemProxySync().preferredEndpoint else {
            return nil
        }
        return (endpoint.urlString, endpoint.host, endpoint.port)
    }

    func resolvePreferredProxy() -> (url: String, host: String, port: Int)? {
        Self.resolvePreferredProxySync()
    }

    func resolvePreferredProxyAsync() async -> (url: String, host: String, port: Int)? {
        await Task.detached(priority: .utility) {
            Self.resolvePreferredProxySync()
        }.value
    }

    nonisolated static func buildHostEnvironmentSync() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !basePath.contains("/usr/bin") {
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + basePath
        }
        // Decouple subprocesses (Wine, wineboot, tools) from host proxy sniffing/inheritance.
        // App-level Swift URLSession downloads continue using `resolvePreferredProxyAsync()` directly.
        SteamCompat.stripInheritedProxyEnvironment(from: &env)
        return env
    }

    func buildHostEnvironment() -> [String: String] {
        Self.buildHostEnvironmentSync()
    }

    func buildHostEnvironmentAsync() async -> [String: String] {
        await Task.detached(priority: .utility) {
            Self.buildHostEnvironmentSync()
        }.value
    }

    func runExecutableDirect(path: String, arguments: [String], extraEnv: [String: String] = [:]) async -> ProcessResult {
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var env = Self.buildHostEnvironmentSync()
                for (k, v) in extraEnv { env[k] = v }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: path)
                proc.arguments = arguments
                proc.environment = env
                proc.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    try? outPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForReading.close()
                    continuation.resume(returning: ProcessResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
                    return
                }

                let capture = StreamCaptureState()
                let outReadHandle = outPipe.fileHandleForReading
                let errReadHandle = errPipe.fileHandleForReading
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = readAllPipeSafely(outReadHandle)
                    if !data.isEmpty { capture.appendOut(data) }
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let data = readAllPipeSafely(errReadHandle)
                    if !data.isEmpty { capture.appendErr(data) }
                    group.leave()
                }
                proc.waitUntilExit()
                group.wait()
                try? outReadHandle.close()
                try? errReadHandle.close()

                let done = capture.finish(remOut: Data(), remErr: Data())
                continuation.resume(returning: ProcessResult(
                    exitCode: proc.terminationStatus,
                    stdout: done.outStr,
                    stderr: done.errStr
                ))
            }
        }
    }

    func runExecutableStreaming(
        path: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String? = nil,
        operationID: UUID? = nil,
        onLine: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> ProcessResult {
        let capture = StreamCaptureState()
        let lineState = StreamingLineState()

        return await withCheckedContinuation { continuation in
            let spawned: SpawnedProcessGroup
            do {
                spawned = try ProcessGroupLauncher.spawn(
                    executable: path,
                    arguments: arguments,
                    environment: environment,
                    currentDirectory: currentDirectory
                )
            } catch {
                if capture.claimResume() {
                    continuation.resume(returning: ProcessResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
                }
                return
            }

            if let operationID {
                self.operationProcessGroups[operationID] = spawned.handle
                if self.cancelledOperationIDs.contains(operationID) {
                    spawned.handle.terminateProcessGroup()
                }
            }

            let outHandle = spawned.stdoutHandle
            let errHandle = spawned.stderrHandle

            let handleChunk: @Sendable (Data, Bool) -> Void = { [weak self] data, isErr in
                if isErr {
                    capture.appendErr(data)
                } else {
                    capture.appendOut(data)
                }
                guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return }
                let lines = lineState.append(text)
                guard !lines.isEmpty else { return }
                let visibleLines = lines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
                let visibleBatch = visibleLines.isEmpty ? "" : visibleLines.joined(separator: "\n") + "\n"
                guard !visibleBatch.isEmpty || onLine != nil else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !visibleBatch.isEmpty {
                        if let operationID {
                            self.operations.appendLog(id: operationID, text: visibleBatch)
                        }
                        self.appendLiveLog(visibleBatch)
                    }
                    if let onLine {
                        for line in lines {
                            onLine(line)
                        }
                    }
                }
            }

            let ioQueue = DispatchQueue(
                label: "org.vulmet.app.process.io.\(spawned.handle.pid)",
                qos: .userInitiated
            )
            let ioGroup = DispatchGroup()
            let outSource = makeSafePipeReadSource(
                handle: outHandle,
                isErr: false,
                queue: ioQueue,
                ioGroup: ioGroup,
                onChunk: handleChunk
            )
            let errSource = makeSafePipeReadSource(
                handle: errHandle,
                isErr: true,
                queue: ioQueue,
                ioGroup: ioGroup,
                onChunk: handleChunk
            )

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let exitCode = ProcessGroupLauncher.waitForExit(pid: spawned.handle.pid)
                spawned.handle.markExited(status: exitCode)
                // Wait briefly for stdout/stderr readers to drain naturally after process exit.
                _ = ioGroup.wait(timeout: .now() + 2.0)
                // Cancel any source still held open by descendants; FDs close in cancelHandler.
                outSource?.cancel()
                errSource?.cancel()
                ioGroup.wait()
                let finalLines = lineState.finish()
                let done = capture.finish(remOut: Data(), remErr: Data())
                let visibleFinal = finalLines.filter { !LogNoiseFilter.shouldSuppress(line: $0) }
                let finalBatch = visibleFinal.isEmpty ? "" : visibleFinal.joined(separator: "\n") + "\n"
                DispatchQueue.main.async {
                    if let self {
                        if let operationID {
                            self.operationProcessGroups.removeValue(forKey: operationID)
                            self.operationProcesses.removeValue(forKey: operationID)
                        }
                        if !finalBatch.isEmpty {
                            if let operationID {
                                self.operations.appendLog(id: operationID, text: finalBatch)
                            }
                            self.appendLiveLog(finalBatch)
                        }
                        if let onLine {
                            for line in finalLines {
                                onLine(line)
                            }
                        }
                    }
                    if done.shouldResume {
                        continuation.resume(returning: ProcessResult(
                            exitCode: exitCode,
                            stdout: done.outStr,
                            stderr: done.errStr
                        ))
                    }
                }
            }
        }
    }

    func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    func downloadArchiveWithFallback(
        url: URL,
        to destURL: URL,
        expectedHint: Int64,
        preferredProxy: (url: String, host: String, port: Int)?,
        progressBase: Double,
        progressSpan: Double,
        label: String,
        operationID: UUID,
        preferDirectFirst: Bool = false,
        expectedSha256: String? = nil,
        requireSha256: Bool = false,
        customProgress: (@Sendable (Int64, Int64) -> Void)? = nil,
        postDownloadValidator: (@Sendable (URL) throws -> Void)? = nil,
        onSourceChanged: (@Sendable (DownloadSourceCandidate) -> Void)? = nil
    ) async throws -> String {
        try await downloadFileWithProxyFallback(
            url: url,
            to: destURL,
            expectedHint: expectedHint,
            preferredProxy: preferredProxy,
            progressBase: progressBase,
            progressSpan: progressSpan,
            label: label,
            operationID: operationID,
            preferDirectFirst: preferDirectFirst,
            expectedSha256: expectedSha256,
            requireSha256: requireSha256,
            customProgress: customProgress,
            postDownloadValidator: postDownloadValidator,
            onSourceChanged: onSourceChanged
        )
    }

    @discardableResult
    func downloadFileWithProxyFallback(
        url: URL,
        to destURL: URL,
        expectedHint: Int64,
        preferredProxy: (url: String, host: String, port: Int)?,
        progressBase: Double,
        progressSpan: Double,
        label: String,
        operationID: UUID,
        preferDirectFirst: Bool = false,
        expectedSha256: String? = nil,
        requireSha256: Bool = false,
        customProgress: (@Sendable (Int64, Int64) -> Void)? = nil,
        postDownloadValidator: (@Sendable (URL) throws -> Void)? = nil,
        onSourceChanged: (@Sendable (DownloadSourceCandidate) -> Void)? = nil
    ) async throws -> String {
        let normalizedSha = try DownloadSourceResolver.validateExpectedSHA256(
            expectedSha256,
            filename: destURL.lastPathComponent,
            required: requireSha256
        )

        let previousDownloadOp = activeDownloadOperationID
        activeDownloadOperationID = operationID
        defer {
            if activeDownloadOperationID == operationID {
                activeDownloadOperationID = previousDownloadOp
            }
        }

        let speedTracker = DownloadSpeedTracker()
        let throttle = ProgressThrottle(interval: 0.1)
        let progressHandler: @Sendable (Int64, Int64) -> Void = customProgress ?? { [weak self] written, total in
            let isComplete = total > 0 && written >= total
            guard throttle.shouldEmit(force: isComplete) else { return }
            let speed = speedTracker.record(totalBytesWritten: written)
            let formatted = NativeRuntimeInstaller.formatDownloadProgress(
                label: label,
                writtenBytes: written,
                totalBytes: total,
                bytesPerSecond: speed
            )
            DispatchQueue.main.async {
                guard let self else { return }
                let localFraction = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                let combined = min(1.0, max(0.0, progressBase + localFraction * progressSpan))
                self.downloadProgressStore.updateEngineProgress(
                    progress: combined,
                    downloadedBytes: written,
                    expectedBytes: total,
                    statusText: formatted,
                    force: isComplete
                )
                self.operations.update(
                    id: operationID,
                    phase: "下载 \(label)",
                    detail: formatted,
                    progress: combined
                )
            }
        }

        let systemProxy = await resolveSystemProxyAsync()
        let hasSystemProxy = systemProxy.isEnabled || preferredProxy != nil
        let preferMirrorsFirst = !hasSystemProxy
        // Hard supply-chain rule: NEVER route through untrusted third-party proxy mirrors
        // without a trusted SHA-256 digest.
        let allowThirdPartyMirrors = (normalizedSha != nil)
        if !allowThirdPartyMirrors && DownloadSourceResolver.isMirrorableGitHubURL(url) {
            appendConsole("[download] no expected SHA-256 for \(destURL.lastPathComponent); restricting to official upstream HTTPS origin only")
        }
        let candidates = DownloadSourceResolver.candidateURLs(
            for: url,
            preferMirrorsFirst: preferMirrorsFirst,
            allowThirdPartyMirrors: allowThirdPartyMirrors
        )
        var lastErr: Error?

        for (idx, candidate) in candidates.enumerated() {
            if cancelledOperationIDs.contains(operationID) {
                throw CancellationError()
            }

            let isLastCandidate = idx == candidates.count - 1
            let requestTimeout: TimeInterval = (candidates.count > 1 && !isLastCandidate) ? 15 : 30

            let attempts: [(mode: URLSessionProxyMode, note: String?)]
            if candidate.isMirror {
                let mirrorNote: String? = idx == 0
                    ? "\(label) · 正在从 \(candidate.label) 下载…"
                    : "\(label) · 正在切换至 \(candidate.label)…"
                if hasSystemProxy {
                    attempts = [
                        (.direct, mirrorNote),
                        (.system, "\(label) · 正在通过系统代理尝试 \(candidate.label)…"),
                    ]
                } else {
                    attempts = [(.direct, mirrorNote)]
                }
            } else if idx == 0 {
                if hasSystemProxy {
                    if preferDirectFirst {
                        attempts = [
                            (.direct, nil),
                            (.system, "\(label) · 直连失败，正在通过系统代理重试…"),
                        ]
                    } else {
                        attempts = [
                            (.system, nil),
                            (.direct, "\(label) · 代理连接失败，正在尝试直连…"),
                        ]
                    }
                } else {
                    attempts = [(.direct, nil)]
                }
            } else {
                let fallbackNote = "\(label) · 正在切换至 \(candidate.label)…"
                if hasSystemProxy {
                    attempts = [
                        (.system, fallbackNote),
                        (.direct, "\(label) · 正在尝试直连 \(candidate.label)…"),
                    ]
                } else {
                    attempts = [(.direct, fallbackNote)]
                }
            }

            for attempt in attempts {
                if cancelledOperationIDs.contains(operationID) {
                    throw CancellationError()
                }
                onSourceChanged?(candidate)
                if let note = attempt.note {
                    if customProgress == nil {
                        downloadProgressStore.updateEngineProgress(statusText: note, force: true)
                    }
                    operations.update(id: operationID, phase: "下载 \(label)", detail: note)
                    appendConsole("[download] \(note)")
                }
                do {
                    let computedSha = try await downloadFileWithProgress(
                        url: candidate.url,
                        to: destURL,
                        expectedHint: expectedHint,
                        proxyMode: attempt.mode,
                        requestTimeout: requestTimeout,
                        expectedSha256: normalizedSha,
                        computeSha256: true,
                        postDownloadValidator: postDownloadValidator,
                        onProgress: progressHandler
                    ) ?? ""
                    appendConsole("[download] verified \(destURL.lastPathComponent) via \(candidate.label) (sha256: \(computedSha.prefix(16))…)")
                    return computedSha
                } catch {
                    lastErr = error
                    if cancelledOperationIDs.contains(operationID) {
                        throw error
                    }
                    appendConsole("[download] attempt failed (\(candidate.label), \(attempt.mode)): \(error.localizedDescription)")
                    if isLocalDownloadValidationError(error) {
                        // Local SHA-256 or format validation failed after a completed HTTP download;
                        // never misreport this as a proxy connection failure by retrying the same
                        // URL via another proxy mode.
                        if candidate.isMirror {
                            let verifyNote = "\(label) · 文件校验未通过，正在切换下载源…"
                            if customProgress == nil {
                                downloadProgressStore.updateEngineProgress(statusText: verifyNote, force: true)
                            }
                            operations.update(id: operationID, phase: "下载 \(label)", detail: verifyNote)
                            appendConsole("[download] \(verifyNote)")
                            break
                        } else {
                            throw error
                        }
                    }
                }
            }
        }

        throw lastErr ?? NSError(
            domain: "VulmetDownload",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "所有下载源均失败：\(url.lastPathComponent)"]
        )
    }

    func downloadFileWithProgress(
        url: URL,
        to destURL: URL,
        expectedHint: Int64,
        proxy: (host: String, port: Int)?,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        let mode: URLSessionProxyMode
        if let proxy {
            let ep = ProxyEndpoint(scheme: "http", host: proxy.host, port: proxy.port)
            mode = .explicit(SystemProxyConfiguration(httpProxy: ep, httpsProxy: ep))
        } else {
            mode = .direct
        }
        try await downloadFileWithProgress(
            url: url,
            to: destURL,
            expectedHint: expectedHint,
            proxyMode: mode,
            onProgress: onProgress
        )
    }

    @discardableResult
    func downloadFileWithProgress(
        url: URL,
        to destURL: URL,
        expectedHint: Int64,
        proxyMode: URLSessionProxyMode,
        requestTimeout: TimeInterval = 20,
        expectedSha256: String? = nil,
        computeSha256: Bool = false,
        postDownloadValidator: (@Sendable (URL) throws -> Void)? = nil,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> String? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = requestTimeout
        cfg.timeoutIntervalForResource = 1200
        DownloadSourceResolver.applyNoCachePolicy(to: cfg)
        switch proxyMode {
        case .system:
            // Default CFNetwork configuration natively follows macOS system proxy & ExceptionsList.
            break
        case .direct:
            cfg.connectionProxyDictionary = [:]
        case .explicit(let config):
            if let dict = config.urlSessionProxyDictionary() {
                cfg.connectionProxyDictionary = dict
            } else {
                cfg.connectionProxyDictionary = [:]
            }
        }

        var currentTask: URLSessionDownloadTask?
        var currentSession: URLSession?
        defer {
            if let currentTask, activeDownloadTask === currentTask {
                activeDownloadTask = nil
            }
            if let currentSession, activeDownloadSession === currentSession {
                activeDownloadSession = nil
            }
        }

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String?, Error>) in
            let defaultThrottle = ProgressThrottle(interval: 0.1)
            let progressCallback: @Sendable (Int64, Int64) -> Void = onProgress ?? { [weak self] written, total in
                let isComplete = total > 0 && written >= total
                guard defaultThrottle.shouldEmit(force: isComplete) else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    let progress = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                    let pct = Int(progress * 100.0)
                    let wStr = formatByteCount(UInt64(max(0, written)))
                    let tStr = total > 0 ? formatByteCount(UInt64(total)) : "?"
                    let statusText = "\(pct)% · \(wStr) / \(tStr)"
                    self.downloadProgressStore.updateEngineProgress(
                        progress: progress,
                        downloadedBytes: written,
                        expectedBytes: total,
                        statusText: statusText,
                        force: isComplete
                    )
                    if let activeDownloadOperationID = self.activeDownloadOperationID {
                        self.operations.update(
                            id: activeDownloadOperationID,
                            phase: "下载",
                            detail: statusText,
                            progress: progress
                        )
                    }
                }
            }
            let delegate = EngineDownloadDelegate(
                destinationURL: destURL,
                expectedTotalHint: expectedHint,
                expectedSha256: expectedSha256,
                computeSha256: computeSha256,
                postDownloadValidator: postDownloadValidator,
                onProgress: progressCallback,
                continuation: cont
            )
            let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            let request = DownloadSourceResolver.makeNoCacheURLRequest(
                url: url,
                timeout: requestTimeout,
                additionalHeaders: ["User-Agent": "Vulmet/0.5.5"]
            )
            let task = session.downloadTask(with: request)
            currentTask = task
            currentSession = session
            self.activeDownloadTask = task
            self.activeDownloadSession = session
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }

    func stripQuarantineAttribute(at url: URL) async {
        _ = await runExecutableDirect(path: "/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", url.path])
    }
}
