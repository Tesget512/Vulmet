import AppKit
import Darwin
import Foundation
import VulmetKit

/// Concurrently drains a child `Process` pipe via non-blocking `O_NONBLOCK` + `DispatchSourceRead`
/// and allows a bounded post-exit drain window so detached grandchildren that inherit
/// stdout/stderr file descriptors can never deadlock completion handlers or continuations.
final class BoundedPipeStreamCollector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.vulmet.pipe.collector", qos: .userInitiated)
    private var data = Data()
    private var attached = false
    private var closed = false
    private var source: DispatchSourceRead?
    private let group: DispatchGroup
    private let onChunk: (@Sendable (String) -> Void)?

    init(group: DispatchGroup, onChunk: (@Sendable (String) -> Void)? = nil) {
        self.group = group
        self.onChunk = onChunk
    }

    func attach(to handle: FileHandle) {
        queue.sync {
            guard !attached && !closed else { return }
            let fd = handle.fileDescriptor
            guard fd >= 0 else { return }
            let flags = Darwin.fcntl(fd, F_GETFL)
            if flags >= 0 {
                _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            attached = true
            group.enter()
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in
                self?.drainNonBlockingOnQueue(fd: fd)
            }
            src.setCancelHandler {
                try? handle.close()
            }
            source = src
            src.resume()
        }
    }

    private func drainNonBlockingOnQueue(fd: Int32) {
        guard !closed else { return }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var batch = Data()
        var reachedEOF = false
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                batch.append(contentsOf: buffer[0..<n])
            } else if n == 0 {
                reachedEOF = true
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK {
                    break
                }
                reachedEOF = true
                break
            }
        }
        if !batch.isEmpty {
            data.append(batch)
            if let onChunk {
                let text = String(decoding: batch, as: UTF8.self)
                if !text.isEmpty {
                    onChunk(text)
                }
            }
        }
        if reachedEOF {
            finishOnQueue()
        }
    }

    private func finishOnQueue() {
        guard !closed else { return }
        closed = true
        let src = source
        source = nil
        src?.cancel()
        if attached {
            group.leave()
        }
    }

    func closeAndSnapshot(_ handle: FileHandle) -> Data {
        queue.sync {
            if attached && !closed {
                let fd = handle.fileDescriptor
                if fd >= 0 {
                    drainNonBlockingOnQueue(fd: fd)
                }
                finishOnQueue()
            } else if !attached && !closed {
                closed = true
                try? handle.close()
            }
            return data
        }
    }
}

/// Thread-safe holder capturing the most recent stdout/stderr line from background prefix operations.
final class LatestLineState: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    func set(_ line: String) {
        lock.lock()
        value = line
        lock.unlock()
    }

    func latest() -> String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// MARK: - Container & Prefix Domain Service

@MainActor
extension BackendService {
    func refreshEngines() async {
        let generation = refreshCoordinator.begin(.engines)
        let supportDir = vulmetSupportDir
        let runtimePath = resolvedRuntimePath
        let native = await Task.detached(priority: .utility) { () -> WineEnginesResponse in
            let engines = Self.scanWineEnginesNative(supportDir: supportDir)
            let rtOK = !runtimePath.isEmpty
            let rt = RuntimeSummary(ok: rtOK, runtimeDir: rtOK ? runtimePath : nil, error: nil, missing: nil, badArch: nil)
            return WineEnginesResponse(
                toolVersion: "Vulmet Native",
                airconvVersion: 137,
                wineEngines: engines,
                runtime: rt
            )
        }.value
        guard refreshCoordinator.isLatest(generation, for: .engines) else { return }
        enginesResponse = native
        enginesState = .ready(native)
        recomputeComponentUpdatesFromCache()
    }

    func refreshPrefixes(extraPrefixes: [String] = []) async {
        let generation = refreshCoordinator.begin(.prefixes)
        let supportDir = vulmetSupportDir
        let registryURL = ExternalPrefixRegistry.defaultRegistryURL(supportDir: supportDir)
        let prefixesRoot = defaultPrefixesRoot
        let (native, hasLocalOnDisk) = await Task.detached(priority: .utility) {
            let mountedExternal = ExternalPrefixRegistry.load(from: registryURL)
            let nonEmptyExtra = Array(Set(
                (extraPrefixes + mountedExternal)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            ))
            let scanned = Self.scanPrefixesNative(supportDir: supportDir, extraPrefixes: nonEmptyExtra)
            let hasLocal = !scanned.prefixes.isEmpty || Self.checkManagedContainersOnDisk(prefixesRoot: prefixesRoot)
            return (scanned, hasLocal)
        }.value
        guard refreshCoordinator.isLatest(generation, for: .prefixes) else { return }
        prefixesDir = native.prefixesDir
        prefixes = native.prefixes
        setHasLocalContainersOnDisk(hasLocalOnDisk)
        prefixesState = .ready(native.prefixes)
        if selectedPrefixPath.isEmpty || !native.prefixes.contains(where: { $0.path == selectedPrefixPath }) {
            selectedPrefixPath = native.prefixes.first?.path ?? ""
        }
    }

    var externalPrefixesRegistryURL: URL {
        ExternalPrefixRegistry.defaultRegistryURL(supportDir: vulmetSupportDir)
    }

    func isExternalPrefix(_ prefixPath: String) -> Bool {
        ExternalPrefixRegistry.isExternalPrefix(
            prefixPath,
            managedPrefixesRoot: defaultPrefixesRoot.path
        )
    }

    func renamePrefix(from oldPath: String, toNewName newName: String, store: LibraryStore) async -> Bool {
        lastError = nil

        let opID = operations.start(
            kind: .containerConfig,
            title: "重命名容器 → \(newName)",
            phase: "停止容器后台进程…",
            cancellable: false
        )
        let stopped = await stopPrefixNative(prefixPath: oldPath, wineRoot: nil)
        let remainingCount = await Task.detached(priority: .userInitiated) {
            ContainerProcessMonitor.runningProcesses(forPrefix: oldPath).count
        }.value
        guard stopped && remainingCount == 0 else {
            let msg = "无法重命名容器：仍有 \(max(1, remainingCount)) 个关联进程正在运行，请先停止该容器内所有进程后重试。"
            lastError = msg
            operations.fail(id: opID, error: msg)
            return false
        }

        let registryURL = externalPrefixesRegistryURL
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let newPath = try ExternalPrefixRegistry.renamePrefix(
                    at: oldPath,
                    toNewName: newName,
                    registryURL: registryURL
                )
                return .success(newPath)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let newPath):
            let updatedCount = store.renamePrefixPath(from: oldPath, to: newPath)
            await refreshPrefixes()
            selectedPrefixPath = newPath
            operations.update(
                id: opID,
                phase: "重命名完成",
                detail: updatedCount > 0 ? "已同步更新 \(updatedCount) 个关联程序" : nil,
                progress: 1.0
            )
            completeOperationWithAutoDismiss(id: opID)
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            operations.fail(id: opID, error: error.localizedDescription)
            return false
        }
    }

    func mountExternalPrefix(at url: URL) async -> Bool {
        lastError = nil

        let registryURL = externalPrefixesRegistryURL
        let managedRoot = defaultPrefixesRoot.path
        let targetPath = url.path
        let result: Result<String, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let validated = try ExternalPrefixRegistry.validateExternalPrefix(
                    at: targetPath,
                    managedPrefixesRoot: managedRoot
                )
                _ = try ExternalPrefixRegistry.mount(
                    path: validated.path,
                    registryURL: registryURL,
                    managedPrefixesRoot: managedRoot
                )
                return .success(validated.path)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let mountedPath):
            await refreshPrefixes()
            selectedPrefixPath = mountedPath
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            return false
        }
    }

    func unmountExternalPrefix(path: String) async -> Bool {
        lastError = nil

        let registryURL = externalPrefixesRegistryURL
        let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                _ = try ExternalPrefixRegistry.unmount(path: path, registryURL: registryURL)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success:
            await refreshPrefixes()
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            return false
        }
    }

    func exportPrefixArchive(prefixPath: String, destinationURL: URL) async -> PrefixArchiveExportResult? {
        lastError = nil

        let name = URL(fileURLWithPath: prefixPath).lastPathComponent
        let opID = operations.start(
            kind: .containerConfig,
            title: "导出容器备份：\(name)",
            phase: "正在停止容器并打包 .tar.gz…",
            cancellable: false
        )
        let stopped = await stopPrefixNative(prefixPath: prefixPath, wineRoot: nil)
        let remainingCount = await Task.detached(priority: .userInitiated) {
            ContainerProcessMonitor.runningProcesses(forPrefix: prefixPath).count
        }.value
        guard stopped && remainingCount == 0 else {
            let msg = "无法导出容器：仍有 \(max(1, remainingCount)) 个关联进程正在运行，请先停止该容器内所有进程后重试。"
            lastError = msg
            operations.fail(id: opID, error: msg)
            return nil
        }

        let result: Result<PrefixArchiveExportResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try PrefixArchiveManager.exportPrefix(
                    prefixPath: prefixPath,
                    destinationArchiveURL: destinationURL
                ))
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let exported):
            operations.update(
                id: opID,
                phase: "备份导出完成",
                detail: "\(formatByteCount(exported.archiveBytes)) · \(exported.elapsedMs) ms",
                progress: 1.0
            )
            completeOperationWithAutoDismiss(id: opID)
            return exported
        case .failure(let error):
            lastError = error.localizedDescription
            operations.fail(id: opID, error: error.localizedDescription)
            return nil
        }
    }

    func importPrefixArchive(archiveURL: URL, newName: String) async -> PrefixArchiveImportResult? {
        lastError = nil

        let opID = operations.start(
            kind: .containerConfig,
            title: "从归档恢复容器：\(newName)",
            phase: "校验归档安全性并解包重建 dosdevices…",
            cancellable: false
        )
        let destParent = defaultPrefixesRoot
        let result: Result<PrefixArchiveImportResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try PrefixArchiveManager.importPrefix(
                    archiveURL: archiveURL,
                    destinationName: newName,
                    destinationParent: destParent
                ))
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let imported):
            await refreshPrefixes()
            selectedPrefixPath = imported.restoredPrefixPath
            operations.update(
                id: opID,
                phase: "容器恢复完成",
                detail: "\(imported.entryCount) 个条目 · \(imported.elapsedMs) ms",
                progress: 1.0
            )
            completeOperationWithAutoDismiss(id: opID)
            return imported
        case .failure(let error):
            lastError = error.localizedDescription
            operations.fail(id: opID, error: error.localizedDescription)
            return nil
        }
    }


    func createPrefix(
        name: String,
        wineRoot: String,
        followGlobalEngine: Bool? = nil,
        cjkFonts: Bool = false,
        fontMode: String = "noto",
        fontSmooth: String = "rgb",
        dpi: Int,
        preset: String = WinetricksCatalog.defaultContainerCreationPresetID,
        noWinetricks: Bool = true,
        retinaMode: Bool? = nil
    ) async -> PrefixSummary? {
        let cleanName: String
        let targetURL: URL
        do {
            cleanName = try PrefixPathValidation.validateContainerName(name)
            targetURL = try PrefixPathValidation.validatedManagedPrefixURL(
                name: cleanName,
                managedPrefixesRoot: defaultPrefixesRoot
            )
        } catch {
            lastError = error.localizedDescription
            return nil
        }
        let trimmedRequestedRoot = wineRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldFollowGlobal = followGlobalEngine ?? trimmedRequestedRoot.isEmpty
        let validation = validateStandaloneEngineForWinebootInit(requestedRoot: wineRoot)
        guard let engine = validation.engine else {
            lastError = validation.preflight.errorMessageZH ?? WineEngineReadiness.missingEngineReasonZH
            return nil
        }

        let defaultRetina = retinaMode ?? ContainerDisplayPolicy.defaultRetinaMode
        let effectiveDPI = defaultRetina
            ? ContainerDisplayPolicy.desiredDPIOnRetinaToggle(enabled: true, currentDPI: dpi)
            : dpi
        let targetPath = targetURL.path

        lastError = nil
        let operationID = operations.start(
            kind: .containerInit,
            title: "创建容器 \(cleanName)",
            phase: "初始化 Wine 容器 (wineboot)…",
            detail: targetPath,
            cancellable: true
        )
        operationPrefixTargets[operationID] = (prefixPath: targetPath, wineRoot: engine.wineRoot)
        defer {
            operationPrefixTargets.removeValue(forKey: operationID)
        }

        var prefixInitialized = false

        // Stage 1 (0.00 - 0.35): Initialize prefix via cancellable process-group wineboot --init
        guard await bootstrapPrefixWithWineboot(
            targetURL: targetURL,
            engine: engine,
            followGlobalEngine: shouldFollowGlobal,
            defaultRetina: defaultRetina,
            effectiveDPI: effectiveDPI,
            operationID: operationID
        ) else {
            return nil
        }

        prefixInitialized = true
        operations.update(id: operationID, phase: "1/3 基础容器初始化完成", progress: 0.35)

        // Stage 2 (0.35 - 0.55): Fonts & smoothing within the same operation
        if let cancelledSummary = await applyInitialPrefixFonts(
            targetPath: targetPath,
            engine: engine,
            cjkFonts: cjkFonts,
            fontMode: fontMode,
            fontSmooth: fontSmooth,
            effectiveDPI: effectiveDPI,
            operationID: operationID
        ) {
            return cancelledSummary
        }

        // Stage 3 (0.55 - 1.00): Runtimes (native vcrun2022 + managed winetricks tail verbs)
        let cleanPreset = preset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !noWinetricks && !cleanPreset.isEmpty && cleanPreset != "none" {
            if let earlySummary = await installInitialPrefixRuntimes(
                targetPath: targetPath,
                engine: engine,
                cleanPreset: cleanPreset,
                prefixInitialized: prefixInitialized,
                operationID: operationID
            ) {
                return earlySummary
            }
        }

        await refreshPrefixes()
        selectedPrefixPath = targetPath
        await refreshPrefixFonts(prefixPath: targetPath)
        operations.update(id: operationID, phase: "容器创建完成", detail: cleanName, progress: 1.0)
        completeOperationWithAutoDismiss(id: operationID)
        return prefixes.first(where: { $0.path == targetPath })
    }

    private func bootstrapPrefixWithWineboot(
        targetURL: URL,
        engine: WineEngineInfo,
        followGlobalEngine: Bool,
        defaultRetina: Bool,
        effectiveDPI: Int,
        operationID: UUID
    ) async -> Bool {
        let targetPath = targetURL.path
        let prepResult: Result<(existedBefore: Bool, hostEnv: [String: String]), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let bgFM = FileManager.default
                let existed = bgFM.fileExists(atPath: targetPath)
                try bgFM.createDirectory(at: targetURL, withIntermediateDirectories: true)
                let hostEnv = Self.buildHostEnvironmentSync()
                return .success((existed, hostEnv))
            } catch {
                return .failure(error)
            }
        }.value
        let existedBefore: Bool
        let hostEnv: [String: String]
        switch prepResult {
        case .success(let prepared):
            existedBefore = prepared.existedBefore
            hostEnv = prepared.hostEnv
        case .failure(let error):
            lastError = "创建容器目录失败：\(error.localizedDescription)"
            operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
            return false
        }

        // Headless wineboot --init registers wine.inf (including winevulkan.dll) and requires base frameworks.
        let bootEnv = WineLaunchEnvironment.build(WineDirectLaunchInput(
            backend: .wine,
            wineRoot: engine.wineRoot,
            frameworksDir: engine.frameworksDir,
            prefixPath: targetPath,
            userDLLOverrides: ["mscoree": "", "mshtml": ""],
            baseEnv: hostEnv
        ))
        let bootStartedAt = Date()
        let bootHeartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                let elapsed = NativeRuntimeInstaller.formatElapsed(Date().timeIntervalSince(bootStartedAt))
                self.operations.update(
                    id: operationID,
                    phase: "1/3 初始化 Wine 容器",
                    detail: "正在执行 wineboot --init（已耗时 \(elapsed)）",
                    progress: 0.15
                )
            }
        }
        let bootRes = await runExecutableStreaming(
            path: engine.runner,
            arguments: ["wineboot", "--init"],
            environment: bootEnv,
            currentDirectory: targetPath,
            operationID: operationID
        )
        bootHeartbeat.cancel()

        if cancelledOperationIDs.remove(operationID) != nil {
            _ = await stopPrefixNative(prefixPath: targetPath, wineRoot: engine.wineRoot)
            if !existedBefore {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: targetURL)
                }.value
            }
            operations.setCancelDetail(
                id: operationID,
                phase: "已取消",
                detail: "已取消创建容器，未完成目录已清理"
            )
            await refreshPrefixes()
            return false
        }

        let wineserver = URL(fileURLWithPath: engine.wineRoot).appendingPathComponent("bin/wineserver").path
        let hasSystemReg = await Task.detached(priority: .utility) { () -> Bool in
            let bgFM = FileManager.default
            if bgFM.isExecutableFile(atPath: wineserver) {
                _ = Self.runProcessSync(executable: wineserver, arguments: ["-w"], environment: bootEnv, currentDirectory: nil)
            }
            return bgFM.fileExists(atPath: targetURL.appendingPathComponent("system.reg").path)
        }.value

        if bootRes.exitCode != 0 && !hasSystemReg {
            let summary = LogNoiseFilter.errorSummary(bootRes.stderr)
            let msg = summary.isEmpty
                ? "wineboot --init 失败（exit \(bootRes.exitCode)）"
                : "wineboot --init 失败（exit \(bootRes.exitCode)）：\(summary)"
            if !existedBefore {
                await Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: targetURL)
                }.value
            }
            lastError = msg
            operations.fail(id: operationID, error: msg)
            await refreshPrefixes()
            return false
        }

        let regResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            do {
                try Self.applyRetinaAndDPISync(
                    prefixPath: targetPath,
                    engine: engine,
                    retinaEnabled: defaultRetina,
                    dpi: effectiveDPI
                )
                let fields = ContainerEnginePolicy.metadataFields(
                    followGlobal: followGlobalEngine,
                    pinnedWineRoot: followGlobalEngine ? nil : engine.wineRoot,
                    lastBootedWineRoot: engine.wineRoot
                ).merging([ContainerDisplayPolicy.metadataRetinaModeKey: defaultRetina]) { _, new in new }
                WineFontManager.updatePrefixMetadata(
                    root: targetURL,
                    fields: fields
                )
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        if case .failure(let error) = regResult {
            lastError = "写入容器显示与元数据失败：\(error.localizedDescription)"
            operations.fail(id: operationID, error: lastError ?? error.localizedDescription)
            await refreshPrefixes()
            return false
        }
        return true
    }

    private func applyInitialPrefixFonts(
        targetPath: String,
        engine: WineEngineInfo,
        cjkFonts: Bool,
        fontMode: String,
        fontSmooth: String,
        effectiveDPI: Int,
        operationID: UUID
    ) async -> PrefixSummary? {
        if cjkFonts {
            operations.update(id: operationID, phase: "2/3 配置中/日文字库…", progress: 0.38)
            _ = await applyCJKFonts(
                prefixPath: targetPath,
                wineRoot: engine.wineRoot,
                mode: fontMode,
                smooth: fontSmooth,
                dpi: effectiveDPI,
                parentOperationID: operationID,
                progressRange: 0.35...0.55
            )
        } else if !fontSmooth.isEmpty {
            operations.update(id: operationID, phase: "2/3 配置字体平滑…", progress: 0.45)
            _ = await Task.detached(priority: .userInitiated) {
                try? WineFontManager.applyFontSmoothing(prefixPath: targetPath, mode: fontSmooth)
            }.value
        }

        if cancelledOperationIDs.remove(operationID) != nil {
            _ = await stopPrefixNative(prefixPath: targetPath, wineRoot: engine.wineRoot)
            await refreshPrefixes()
            selectedPrefixPath = targetPath
            operations.setCancelDetail(
                id: operationID,
                phase: "已中止",
                detail: "基础容器已创建，运行库安装已中止，可稍后点击修复运行库"
            )
            return prefixes.first(where: { $0.path == targetPath })
        }
        return nil
    }

    private func installInitialPrefixRuntimes(
        targetPath: String,
        engine: WineEngineInfo,
        cleanPreset: String,
        prefixInitialized: Bool,
        operationID: UUID
    ) async -> PrefixSummary? {
        operations.update(id: operationID, phase: "3/3 安装运行库…", progress: 0.55)
        let rtOK = await runWinetricks(
            prefixPath: targetPath,
            wineRoot: engine.wineRoot,
            preset: cleanPreset,
            verbs: [],
            force: false,
            parentOperationID: operationID,
            progressRange: 0.55...1.0
        )
        if cancelledOperationIDs.remove(operationID) != nil {
            _ = await stopPrefixNative(prefixPath: targetPath, wineRoot: engine.wineRoot)
            await refreshPrefixes()
            selectedPrefixPath = targetPath
            operations.setCancelDetail(
                id: operationID,
                phase: "已中止",
                detail: "基础容器已创建，运行库安装已中止，可稍后点击修复运行库"
            )
            return prefixes.first(where: { $0.path == targetPath })
        }
        if !rtOK && prefixInitialized {
            await refreshPrefixes()
            selectedPrefixPath = targetPath
            let reason = (lastError?.isEmpty == false ? lastError : nil) ?? "运行库安装未完成"
            operations.fail(id: operationID, error: "基础容器已创建，但运行库安装失败：\(reason)")
            return prefixes.first(where: { $0.path == targetPath })
        }
        return nil
    }

    func refreshContainerTemplates() async {
        let generation = refreshCoordinator.begin(.containerTemplates)
        let templatesRoot = vulmetSupportDir.appendingPathComponent("Templates", isDirectory: true)
        let count = await Task.detached(priority: .utility) {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: templatesRoot.path)) ?? []
            return entries.filter { !$0.hasPrefix(".") }.count
        }.value
        guard refreshCoordinator.isLatest(generation, for: .containerTemplates) else { return }
        containerTemplateCount = count
    }

    func cleanContainerTemplates() async -> Int {
        let generation = refreshCoordinator.begin(.containerTemplates)
        let supportDir = vulmetSupportDir
        let removed = await Task.detached(priority: .utility) {
            (try? WineRegistryEditor.cleanTemplates(supportDir: supportDir)) ?? 0
        }.value
        if refreshCoordinator.isLatest(generation, for: .containerTemplates) {
            containerTemplateCount = 0
        }
        return removed
    }

    nonisolated static func isCrossOverBottlePath(_ path: String) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        return normalized.contains("/Applications/CrossOver.app")
            || normalized.contains("/Library/Application Support/CrossOver/Bottles/")
    }

    nonisolated static func resolveRegistryEngineConfigSync(
        engine: WineEngineInfo?,
        targetRoot: String,
        supportDir: URL
    ) -> WineRegistryEngineConfig? {
        guard !isCrossOverBottlePath(targetRoot), let engine else {
            return nil
        }
        let sysReg = URL(fileURLWithPath: targetRoot, isDirectory: true)
            .appendingPathComponent("system.reg").path
        guard FileManager.default.fileExists(atPath: sysReg) else {
            return nil
        }
        let cleanFW = resolveMoltenVKFreeFrameworksDirSync(
            sourceFrameworksDir: engine.frameworksDir,
            supportDir: supportDir
        )
        let wineserver = URL(fileURLWithPath: engine.wineRoot, isDirectory: true)
            .appendingPathComponent("bin/wineserver").path
        return WineRegistryEngineConfig.resolve(
            wineBinaryPath: engine.runner,
            wineserverPath: wineserver,
            wineRoot: engine.wineRoot,
            frameworksDir: cleanFW
        )
    }


    func clonePrefix(sourcePath: String, newName: String) async -> Bool {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            lastError = "Clone name cannot be empty."
            return false
        }
        lastError = nil
        let operationID = operations.start(
            kind: .containerClone,
            title: "克隆容器 \(clean)",
            phase: "停止源容器后台进程…",
            cancellable: false
        )
        let stopped = await stopPrefixNative(prefixPath: sourcePath, wineRoot: nil)
        let remainingCount = await Task.detached(priority: .userInitiated) {
            ContainerProcessMonitor.runningProcesses(forPrefix: sourcePath).count
        }.value
        guard stopped && remainingCount == 0 else {
            let msg = "无法热克隆运行中的容器：源容器仍有 \(max(1, remainingCount)) 个存活进程，请先停止后重试。"
            lastError = msg
            operations.fail(id: operationID, error: msg)
            return false
        }
        operations.update(id: operationID, phase: "APFS CoW 复制", detail: nil, progress: 0.25)
        let result: Result<PrefixCloneResult, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try PrefixCloneAndDrives.clonePrefix(sourcePath: sourcePath, newName: clean))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let cloned):
            lastClonePerformance = ClonePerformance(
                dest: cloned.destination,
                cowUsed: cloned.cowUsed,
                elapsedMs: cloned.elapsedMs
            )
            let msg = "[prefix] Cloned \(sourcePath) -> \(cloned.destination) (cow=\(cloned.cowUsed), \(cloned.elapsedMs) ms)"
            appendConsole(msg)
            operations.appendLog(id: operationID, text: msg)
            operations.update(
                id: operationID,
                phase: cloned.cowUsed ? "APFS 克隆完成" : "完整复制完成",
                detail: "耗时 \(cloned.elapsedMs) ms",
                progress: 1
            )
            completeOperationWithAutoDismiss(id: operationID)
            await refreshPrefixes()
            if prefixes.contains(where: { $0.path == cloned.destination }) {
                selectedPrefixPath = cloned.destination
            }
            return true
        case .failure(let err):
            lastError = err.localizedDescription
            operations.fail(id: operationID, error: err.localizedDescription)
            return false
        }
    }


    func deletePrefixDirectory(path: String) async -> Bool {
        if isExternalPrefix(path) {
            lastError = "外置挂载容器受保护，请使用「解除外置挂载」，Vulmet 不会删除您的外置盘目录。"
            return false
        }
        let allowedRoot = defaultPrefixesRoot.standardizedFileURL.resolvingSymlinksInPath()
        let rawTarget = URL(fileURLWithPath: path).standardizedFileURL
        let validation: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
            if let vals = try? rawTarget.resourceValues(forKeys: [.isSymbolicLinkKey]),
               vals.isSymbolicLink == true {
                return .failure(NSError(domain: "VulmetDelete", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Refusing to delete symbolic link prefix path: \(rawTarget.path)"
                ]))
            }
            let resolvedTarget = rawTarget.resolvingSymlinksInPath()
            let allowedBase = allowedRoot.path.hasSuffix("/") ? allowedRoot.path : allowedRoot.path + "/"
            guard resolvedTarget.path.hasPrefix(allowedBase),
                  resolvedTarget.path != allowedRoot.path,
                  !resolvedTarget.path.contains("/Applications/CrossOver.app") else {
                return .failure(NSError(domain: "VulmetDelete", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Refusing to delete directory outside Vulmet Prefixes: \(resolvedTarget.path)"
                ]))
            }
            return .success(resolvedTarget)
        }.value
        let resolvedTarget: URL
        switch validation {
        case .success(let target):
            resolvedTarget = target
        case .failure(let err):
            lastError = err.localizedDescription
            return false
        }

        let stopped = await stopPrefixNative(prefixPath: resolvedTarget.path, wineRoot: nil)
        let remainingCount = await Task.detached(priority: .userInitiated) {
            ContainerProcessMonitor.runningProcesses(forPrefix: resolvedTarget.path).count
        }.value
        guard stopped && remainingCount == 0 else {
            lastError = "无法删除容器：仍有 \(max(1, remainingCount)) 个关联进程正在运行，请先停止该容器内所有进程后重试。"
            return false
        }

        let trashResult: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
            let bgFM = FileManager.default
            // Detach symlinks under drive_c/VulmetApps (and legacy Port86Apps / Program Files*) by unlinking ONLY the symlink entry itself.
            // Legacy compatibility: keep `Port86Apps` here so deleting a pre-rename container never follows external portable symlinks.
            let driveC = resolvedTarget.appendingPathComponent("drive_c", isDirectory: true)
            for sub in ["VulmetApps", "Port86Apps", "Program Files", "Program Files (x86)"] {
                let parentDir = driveC.appendingPathComponent(sub, isDirectory: true)
                if let children = try? bgFM.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) {
                    for child in children {
                        if let rv = try? child.resourceValues(forKeys: [.isSymbolicLinkKey]), rv.isSymbolicLink == true {
                            _ = Darwin.unlink(child.path)
                        }
                    }
                }
            }
            do {
                try bgFM.trashItem(at: resolvedTarget, resultingItemURL: nil)
                return .success(())
            } catch {
                return .failure(error)
            }
        }.value
        switch trashResult {
        case .success:
            await refreshPrefixes()
            return true
        case .failure(let error):
            lastError = error.localizedDescription
            return false
        }
    }


    // MARK: - Pure-Swift Model Mappers & Process Helpers

    nonisolated static func mapScannedExecutable(_ native: NativeScannedExecutable) -> ScannedExecutable {
        ScannedExecutable(
            name: native.name,
            path: native.path,
            relativePath: native.relativePath,
            depth: native.depth,
            size: native.size,
            score: native.score,
            reasons: native.reasons,
            windowsPath: native.windowsPath,
            windowsWorkdir: native.windowsWorkdir
        )
    }

    nonisolated static func mapDiscoveredShortcut(_ native: NativeDiscoveredShortcut) -> DiscoveredShortcut {
        DiscoveredShortcut(
            lnkPath: native.lnkPath,
            title: native.title,
            name: native.name,
            targetWinPath: native.targetWinPath,
            targetHostPath: native.targetHostPath,
            workingDir: native.workingDir,
            arguments: native.arguments,
            iconLocation: native.iconLocation
        )
    }

    nonisolated static func containsExactEnvMarker(line: String, marker: String) -> Bool {
        var searchStart = line.startIndex
        while let range = line.range(of: marker, range: searchStart..<line.endIndex) {
            let beforeOK = range.lowerBound == line.startIndex
                || line[line.index(before: range.lowerBound)].isWhitespace
            let afterOK = range.upperBound == line.endIndex
                || line[range.upperBound].isWhitespace
            if beforeOK && afterOK {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    nonisolated static func runProcessWithTimeoutSync(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) -> ProcessResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = environment
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let finished = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            finished.signal()
        }

        let readGroup = DispatchGroup()
        let outCollector = BoundedPipeStreamCollector(group: readGroup)
        let errCollector = BoundedPipeStreamCollector(group: readGroup)
        outCollector.attach(to: outPipe.fileHandleForReading)
        errCollector.attach(to: errPipe.fileHandleForReading)

        do {
            try proc.run()
        } catch {
            _ = outCollector.closeAndSnapshot(outPipe.fileHandleForReading)
            try? outPipe.fileHandleForWriting.close()
            _ = errCollector.closeAndSnapshot(errPipe.fileHandleForReading)
            try? errPipe.fileHandleForWriting.close()
            return ProcessResult(exitCode: 1, stdout: "", stderr: error.localizedDescription)
        }

        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()

        let effectiveTimeout = max(0.25, timeoutSeconds)
        let waitResult = finished.wait(timeout: .now() + effectiveTimeout)
        var timedOut = false
        if waitResult == .timedOut {
            timedOut = true
            proc.terminate()
            if finished.wait(timeout: .now() + 0.5) == .timedOut && proc.isRunning {
                _ = Darwin.kill(proc.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 0.5)
            }
        } else {
            // Bounded post-exit drain so grandchildren inheriting pipe FDs cannot block forever.
            _ = readGroup.wait(timeout: .now() + 1.5)
        }

        let outData = outCollector.closeAndSnapshot(outPipe.fileHandleForReading)
        let errData = errCollector.closeAndSnapshot(errPipe.fileHandleForReading)
        let exitCode: Int32 = timedOut ? -2 : proc.terminationStatus
        return ProcessResult(
            exitCode: exitCode,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }


    func prepareDefaultContainer(
        autoDownloadEngineIfMissing: Bool = false,
        installEngine: (() async -> Bool)? = nil
    ) async -> PrefixSummary? {
        lastError = nil

        if usableStandaloneWineEngines.isEmpty {
            await refreshEngines()
        }

        switch defaultContainerPreparationAction(autoDownloadEngineIfMissing: autoDownloadEngineIfMissing) {
        case let .runWineboot(readyEngine):
            return await createPrefix(
                name: "DefaultApps",
                wineRoot: readyEngine.wineRoot,
                followGlobalEngine: true,
                cjkFonts: false,
                dpi: ContainerDisplayPolicy.defaultDPI,
                preset: WinetricksCatalog.defaultContainerCreationPresetID,
                noWinetricks: true,
                retinaMode: ContainerDisplayPolicy.defaultRetinaMode
            )

        case .downloadEngineFirst:
            let downloaded: Bool
            if let installEngine {
                downloaded = await installEngine()
            } else {
                downloaded = await downloadRecommendedWineEngine()
            }
            guard downloaded else {
                if (lastError ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lastError = "所选 Wine 引擎下载失败，请检查网络连接后重试，或点击「导入本地 Wine」手动选择本地 Wine 目录。"
                }
                return nil
            }
            for op in operations.active where op.kind == .engineInstall {
                finishOperation(id: op.id, phase: "安装完成", autoDismissDelay: 1.5)
            }
            if usableStandaloneWineEngines.isEmpty {
                await refreshEngines()
            }
            let postDownloadCheck = validateStandaloneEngineForWinebootInit(requestedRoot: "")
            guard let readyEngine = postDownloadCheck.engine else {
                lastError = postDownloadCheck.preflight.errorMessageZH ?? WineEngineReadiness.missingEngineReasonZH
                return nil
            }
            return await createPrefix(
                name: "DefaultApps",
                wineRoot: readyEngine.wineRoot,
                followGlobalEngine: true,
                cjkFonts: false,
                dpi: ContainerDisplayPolicy.defaultDPI,
                preset: WinetricksCatalog.defaultContainerCreationPresetID,
                noWinetricks: true,
                retinaMode: ContainerDisplayPolicy.defaultRetinaMode
            )

        case let .requireUserAction(reasonZH, _):
            lastError = reasonZH
            return nil
        }
    }

    func prepareDefaultEnvironmentOneClick(
        installEngine: (() async -> Bool)? = nil
    ) async -> PrefixSummary? {
        await prepareDefaultContainer(
            autoDownloadEngineIfMissing: true,
            installEngine: installEngine
        )
    }


}
