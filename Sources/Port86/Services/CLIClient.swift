import CFNetwork
import CryptoKit
import Darwin
import Foundation
import Port86Kit

struct CLIResult: Sendable {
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


// MARK: - CLIClient Domain Service

@MainActor
extension BackendService {
    func isLocalPortReachable(host: String, port: UInt16, timeoutMs: Int32 = 150) -> Bool {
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

    func resolvePreferredProxy() -> (url: String, host: String, port: Int)? {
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
                        if isLocalPortReachable(host: "127.0.0.1", port: UInt16(port)) {
                            return ("http://\(host):\(port)", host, port)
                        }
                    } else {
                        return ("http://\(host):\(port)", host, port)
                    }
                }
            }
        }
        if isLocalPortReachable(host: "127.0.0.1", port: 7890) {
            return ("http://127.0.0.1:7890", "127.0.0.1", 7890)
        }
        return nil
    }

    func buildCLIEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let basePath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !basePath.contains("/usr/bin") {
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + basePath
        }
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        if env["DEVELOPER_DIR"] == nil,
           FileManager.default.fileExists(atPath: "/Library/Developer/CommandLineTools/usr/bin/python3") {
            env["DEVELOPER_DIR"] = "/Library/Developer/CommandLineTools"
        }
        if !resolvedRuntimePath.isEmpty {
            env["GPTK_X86_RUNTIME_DIR"] = resolvedRuntimePath
        }
        if env["https_proxy"] == nil && env["HTTPS_PROXY"] == nil, let proxy = resolvePreferredProxy() {
            env["http_proxy"] = proxy.url
            env["https_proxy"] = proxy.url
            env["HTTP_PROXY"] = proxy.url
            env["HTTPS_PROXY"] = proxy.url
        }
        SteamCompat.ensureLoopbackNoProxy(in: &env)
        return env
    }

    nonisolated static func resolvedPython3URL() -> URL {
        let fm = FileManager.default
        let candidates = [
            "/Library/Developer/CommandLineTools/usr/bin/python3",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
            "/usr/bin/python3",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return URL(fileURLWithPath: "/usr/bin/python3")
    }

    func runCLI(arguments: [String], extraEnv: [String: String] = [:]) async -> CLIResult {
        guard !cliScriptPath.isEmpty else {
            return CLIResult(exitCode: 127, stdout: "", stderr: "gptk-x86 helper script not found.")
        }

        let script = cliScriptPath
        var env = buildCLIEnvironment()
        for (k, v) in extraEnv { env[k] = v }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = BackendService.resolvedPython3URL()
                proc.arguments = [script] + arguments
                proc.environment = env
                proc.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: CLIResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
                    return
                }

                var outData = Data()
                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global().async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                proc.waitUntilExit()
                group.wait()

                let outStr = String(data: outData, encoding: .utf8) ?? ""
                let errStr = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(returning: CLIResult(exitCode: proc.terminationStatus, stdout: outStr, stderr: errStr))
            }
        }
    }


    func runCLIStreaming(
        arguments: [String],
        extraEnv: [String: String] = [:],
        operation: OperationRequest? = nil,
        existingOperationID: UUID? = nil
    ) async -> CLIResult {
        guard !cliScriptPath.isEmpty else {
            return CLIResult(exitCode: 127, stdout: "", stderr: "gptk-x86 helper script not found.")
        }

        let ownsOperation = existingOperationID == nil
        let operationID: UUID
        if let existingOperationID {
            operationID = existingOperationID
        } else {
            let request = operation ?? OperationCatalog.infer(arguments: arguments)
            operationID = operations.start(
                kind: request.kind,
                title: request.title,
                phase: "准备中",
                cancellable: request.cancellable
            )
        }
        operations.appendLog(
            id: operationID,
            text: "$ gptk-x86 \(arguments.map(shellQuoteForLog).joined(separator: " "))"
        )

        let script = cliScriptPath
        var env = buildCLIEnvironment()
        for (k, v) in extraEnv { env[k] = v }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = BackendService.resolvedPython3URL()
                proc.arguments = [script] + arguments
                proc.environment = env
                proc.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                let capture = StreamCaptureState()
                let lineState = StreamingLineState()

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let d = handle.availableData
                    if d.isEmpty { handle.readabilityHandler = nil; return }
                    capture.appendOut(d)
                }
                errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                    let d = handle.availableData
                    if d.isEmpty { handle.readabilityHandler = nil; return }
                    capture.appendErr(d)
                    if let t = String(data: d, encoding: .utf8) {
                        let lines = lineState.append(t)
                        DispatchQueue.main.async {
                            guard let self else { return }
                            let visibleLines = lines.filter {
                                !LogNoiseFilter.shouldSuppress(line: $0)
                            }
                            for line in visibleLines {
                                self.handleStreamingProgressLine(line, operationID: operationID)
                                self.operations.appendLog(id: operationID, text: line)
                            }
                        }
                    }
                }

                do {
                    try proc.run()
                } catch {
                    if ownsOperation {
                        DispatchQueue.main.async {
                            self.operations.fail(
                                id: operationID,
                                error: error.localizedDescription
                            )
                        }
                    }
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: CLIResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
                    return
                }

                DispatchQueue.main.async {
                    self.operationProcesses[operationID] = proc
                }

                proc.waitUntilExit()
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                // A launcher such as Wine's start.exe can exit while its UI child
                // keeps inherited pipe descriptors open. Do not wait for EOF.
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                let done = capture.finish(remOut: Data(), remErr: Data())
                let remainingLines = lineState.finish()

                DispatchQueue.main.async {
                    for line in remainingLines where !LogNoiseFilter.shouldSuppress(line: line) {
                        self.handleStreamingProgressLine(line, operationID: operationID)
                        self.operations.appendLog(id: operationID, text: line)
                    }
                    self.operationProcesses.removeValue(forKey: operationID)
                    if ownsOperation {
                        if self.cancelledOperationIDs.remove(operationID) != nil {
                            self.operations.cancel(id: operationID)
                        } else if proc.terminationStatus == 0 {
                            self.completeOperationWithAutoDismiss(id: operationID)
                        } else {
                            let message = LogNoiseFilter.errorSummary(done.errStr)
                            self.operations.fail(
                                id: operationID,
                                error: message.isEmpty ? "命令执行失败。" : message
                            )
                        }
                    }
                }
                continuation.resume(returning: CLIResult(
                    exitCode: proc.terminationStatus,
                    stdout: done.outStr,
                    stderr: done.errStr
                ))
            }
        }
    }


    func runExecutableDirect(path: String, arguments: [String], extraEnv: [String: String] = [:]) async -> CLIResult {
        var env = buildCLIEnvironment()
        for (k, v) in extraEnv { env[k] = v }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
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
                    continuation.resume(returning: CLIResult(exitCode: 1, stdout: "", stderr: error.localizedDescription))
                    return
                }

                var outData = Data()
                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global().async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                proc.waitUntilExit()
                group.wait()

                continuation.resume(returning: CLIResult(
                    exitCode: proc.terminationStatus,
                    stdout: String(data: outData, encoding: .utf8) ?? "",
                    stderr: String(data: errData, encoding: .utf8) ?? ""
                ))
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
        let progressHandler: @Sendable (Int64, Int64) -> Void = { [weak self] written, total in
            DispatchQueue.main.async {
                guard let self else { return }
                self.downloadedBytes = written
                self.expectedBytes = total
                let localFraction = total > 0 ? min(1.0, max(0.0, Double(written) / Double(total))) : 0.0
                let combined = min(1.0, max(0.0, progressBase + localFraction * progressSpan))
                self.downloadProgress = combined
                let pct = Int(combined * 100.0)
                let wStr = formatByteCount(UInt64(max(0, written)))
                let tStr = total > 0 ? formatByteCount(UInt64(total)) : "?"
                self.downloadStatusText = "\(label) · \(pct)% · \(wStr) / \(tStr)"
                self.operations.update(
                    id: operationID,
                    phase: "下载",
                    detail: self.downloadStatusText,
                    progress: combined
                )
            }
        }
        do {
            try await downloadFileWithProgress(
                url: url,
                to: destURL,
                expectedHint: expectedHint,
                proxy: preferredProxy.map { ($0.host, $0.port) },
                onProgress: progressHandler
            )
        } catch {
            if preferredProxy != nil {
                downloadStatusText = "\(label) · 代理失败，尝试直连…"
                try await downloadFileWithProgress(
                    url: url,
                    to: destURL,
                    expectedHint: expectedHint,
                    proxy: nil,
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
            let progressCallback: @Sendable (Int64, Int64) -> Void = onProgress ?? { [weak self] written, total in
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
