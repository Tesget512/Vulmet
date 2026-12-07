import CFNetwork
import CryptoKit
import Darwin
import Foundation
import Port86Kit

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
    private let onProgress: @Sendable (Int64, Int64) -> Void
    var continuation: CheckedContinuation<Void, Error>?
    private let lock = NSLock()
    var finished = false

    init(
        destinationURL: URL,
        expectedTotalHint: Int64,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        continuation: CheckedContinuation<Void, Error>
    ) {
        self.destinationURL = destinationURL
        self.expectedTotalHint = expectedTotalHint
        self.onProgress = onProgress
        self.continuation = continuation
    }

    func complete(_ result: Result<Void, Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        lock.unlock()
        switch result {
        case .success:
            cont.resume()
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
            complete(.failure(NSError(domain: "Port86Download", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])))
            return
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            complete(.success(()))
        } catch {
            complete(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            complete(.failure(error))
        } else {
            complete(.failure(NSError(domain: "Port86Download", code: -1, userInfo: [NSLocalizedDescriptionKey: "Download incomplete"])))
        }
    }
}

// MARK: - Pure Swift Process, Proxy & Download Runner

@MainActor
extension BackendService {
    nonisolated static func isLocalPortReachableSync(host: String, port: UInt16, timeoutMs: Int32 = 150) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
            return false
        }

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollRes = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRes > 0 else { return false }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else {
            return false
        }
        return soError == 0
    }

    func isLocalPortReachable(host: String, port: UInt16, timeoutMs: Int32 = 150) -> Bool {
        Self.isLocalPortReachableSync(host: host, port: port, timeoutMs: timeoutMs)
    }

    nonisolated static func resolvePreferredProxySync() -> (url: String, host: String, port: Int)? {
        let env = ProcessInfo.processInfo.environment
        for key in ["https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY", "ALL_PROXY", "all_proxy"] {
            if let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
               let parsed = URL(string: raw.contains("://") ? raw : "http://\(raw)"),
               let host = parsed.host, !host.isEmpty {
                let port = parsed.port ?? 7890
                return (raw, host, port)
            }
        }
        if let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] {
            for (enableKey, hostKey, portKey) in [
                ("HTTPSEnable", "HTTPSProxy", "HTTPSPort"),
                ("HTTPEnable", "HTTPProxy", "HTTPPort"),
            ] {
                if let enabled = settings[enableKey] as? Int, enabled == 1,
                   let host = settings[hostKey] as? String, !host.isEmpty,
                   let port = settings[portKey] as? Int, port > 0 {
                    if host == "127.0.0.1" || host == "localhost" {
                        if isLocalPortReachableSync(host: "127.0.0.1", port: UInt16(port)) {
                            return ("http://\(host):\(port)", host, port)
                        }
                    } else {
                        return ("http://\(host):\(port)", host, port)
                    }
                }
            }
        }
        if isLocalPortReachableSync(host: "127.0.0.1", port: 7890) {
            return ("http://127.0.0.1:7890", "127.0.0.1", 7890)
        }
        return nil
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
        if env["https_proxy"] == nil && env["HTTPS_PROXY"] == nil, let proxy = resolvePreferredProxySync() {
            env["http_proxy"] = proxy.url
            env["https_proxy"] = proxy.url
            env["HTTP_PROXY"] = proxy.url
            env["HTTPS_PROXY"] = proxy.url
        }
        SteamCompat.ensureLoopbackNoProxy(in: &env)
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
                label: "com.tesget512.port86.process.io.\(spawned.handle.pid)",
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

    func downloadArchiveWithFallback(
        url: URL,
        to destURL: URL,
        expectedHint: Int64,
        preferredProxy: (url: String, host: String, port: Int)?,
        progressBase: Double,
        progressSpan: Double,
        label: String,
        operationID: UUID
    ) async throws {
        try await downloadFileWithProxyFallback(
            url: url,
            to: destURL,
            expectedHint: expectedHint,
            preferredProxy: preferredProxy,
            progressBase: progressBase,
            progressSpan: progressSpan,
            label: label,
            operationID: operationID
        )
    }

    func downloadFileWithProxyFallback(
        url: URL,
        to destURL: URL,
        expectedHint: Int64,
        preferredProxy: (url: String, host: String, port: Int)?,
        progressBase: Double,
        progressSpan: Double,
        label: String,
        operationID: UUID,
        preferDirectFirst: Bool = false
    ) async throws {
        let previousDownloadOp = activeDownloadOperationID
        activeDownloadOperationID = operationID
        defer {
            if activeDownloadOperationID == operationID {
                activeDownloadOperationID = previousDownloadOp
            }
        }

        let speedTracker = DownloadSpeedTracker()
        let throttle = ProgressThrottle(interval: 0.1)
        let progressHandler: @Sendable (Int64, Int64) -> Void = { [weak self] written, total in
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
                self.downloadedBytes = written
                self.expectedBytes = total
                let localFraction = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                let combined = min(1.0, max(0.0, progressBase + localFraction * progressSpan))
                self.downloadProgress = combined
                self.downloadStatusText = formatted
                self.operations.update(
                    id: operationID,
                    phase: "下载 \(label)",
                    detail: formatted,
                    progress: combined
                )
            }
        }

        let firstProxy: (host: String, port: Int)? = preferDirectFirst
            ? nil
            : preferredProxy.map { ($0.host, $0.port) }
        let secondProxy: (host: String, port: Int)? = preferDirectFirst
            ? preferredProxy.map { ($0.host, $0.port) }
            : nil
        let canRetry = preferredProxy != nil

        do {
            try await downloadFileWithProgress(
                url: url,
                to: destURL,
                expectedHint: expectedHint,
                proxy: firstProxy,
                onProgress: progressHandler
            )
        } catch {
            if cancelledOperationIDs.contains(operationID) {
                throw error
            }
            if canRetry {
                let fallbackMsg = preferDirectFirst
                    ? "\(label) · 直连失败，正在通过代理重试…"
                    : "\(label) · 代理失败，尝试直连…"
                downloadStatusText = fallbackMsg
                operations.update(id: operationID, phase: "下载 \(label)", detail: fallbackMsg)
                try await downloadFileWithProgress(
                    url: url,
                    to: destURL,
                    expectedHint: expectedHint,
                    proxy: secondProxy,
                    onProgress: progressHandler
                )
            } else {
                throw error
            }
        }
    }

    func downloadFileWithProgress(
        url: URL,
        to destURL: URL,
        expectedHint: Int64,
        proxy: (host: String, port: Int)?,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 1200
        if let proxy {
            cfg.connectionProxyDictionary = [
                "HTTPEnable": 1,
                "HTTPProxy": proxy.host,
                "HTTPPort": proxy.port,
                "HTTPSEnable": 1,
                "HTTPSProxy": proxy.host,
                "HTTPSPort": proxy.port,
            ]
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let defaultThrottle = ProgressThrottle(interval: 0.1)
            let progressCallback: @Sendable (Int64, Int64) -> Void = onProgress ?? { [weak self] written, total in
                let isComplete = total > 0 && written >= total
                guard defaultThrottle.shouldEmit(force: isComplete) else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.downloadedBytes = written
                    self.expectedBytes = total
                    self.downloadProgress = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                    let pct = Int(self.downloadProgress * 100.0)
                    let wStr = formatByteCount(UInt64(max(0, written)))
                    let tStr = total > 0 ? formatByteCount(UInt64(total)) : "?"
                    self.downloadStatusText = "\(pct)% · \(wStr) / \(tStr)"
                    if let activeDownloadOperationID = self.activeDownloadOperationID {
                        self.operations.update(
                            id: activeDownloadOperationID,
                            phase: "下载",
                            detail: self.downloadStatusText,
                            progress: self.downloadProgress
                        )
                    }
                }
            }
            let delegate = EngineDownloadDelegate(
                destinationURL: destURL,
                expectedTotalHint: expectedHint,
                onProgress: progressCallback,
                continuation: cont
            )
            let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: url)
            self.activeDownloadTask = task
            self.activeDownloadSession = session
            task.resume()
            session.finishTasksAndInvalidate()
        }
        activeDownloadTask = nil
        activeDownloadSession = nil
    }

    func stripQuarantineAttribute(at url: URL) async {
        _ = await runExecutableDirect(path: "/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", url.path])
    }
}
