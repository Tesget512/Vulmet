import Foundation
import VulmetKit

// MARK: - OperationCenter Coordination Service

@MainActor
extension BackendService {
    func cancelActivePrefixTask() {
        for operation in operations.active {
            cancelledOperationIDs.insert(operation.id)
            operations.appendLog(
                id: operation.id,
                text: "[Vulmet] 已由用户取消后台任务。"
            )
            if installerOperationID == operation.id {
                Task { @MainActor [weak self] in
                    await self?.cancelActiveInstaller(killPrefix: false)
                }
            }
            operations.cancel(id: operation.id)
            cancelProcess(for: operation.id)
        }
        activeDownloadTask?.cancel()
    }

    func handleStreamingProgressLine(_ line: String, operationID: UUID) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Legacy compatibility: accept `PORT86_PROGRESS:` from external helper scripts alongside `VULMET_PROGRESS:`.
        if trimmed.hasPrefix("VULMET_PROGRESS:") || trimmed.hasPrefix("PORT86_PROGRESS:") {
            let prefix = trimmed.hasPrefix("VULMET_PROGRESS:") ? "VULMET_PROGRESS:" : "PORT86_PROGRESS:"
            let payload = String(trimmed.dropFirst(prefix.count))
            let parts = payload.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                var nextProgress: Double?
                let nums = parts[0].split(separator: "/")
                if nums.count == 2, let cur = Double(nums[0]), let tot = Double(nums[1]), tot > 0 {
                    nextProgress = min(1.0, max(0.0, cur / tot))
                }
                let msg = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                let nextMessage = msg.isEmpty ? nil : msg
                if nextProgress != nil || nextMessage != nil {
                    operations.update(
                        id: operationID,
                        phase: nextMessage,
                        detail: nextMessage,
                        progress: nextProgress
                    )
                }
            }
        } else {
            if LogNoiseFilter.isActionableDiagnostic(line: trimmed) {
                operations.update(
                    id: operationID,
                    detail: String(trimmed.prefix(240))
                )
            }
        }
    }


    func cancelOperation(_ id: UUID) {
        cancelledOperationIDs.insert(id)
        if installerOperationID == id {
            Task { @MainActor [weak self] in
                await self?.cancelActiveInstaller(killPrefix: false)
            }
        }
        operations.cancel(id: id)
        cancelProcess(for: id)
        if activeDownloadOperationID == id {
            activeDownloadTask?.cancel()
        }
    }

    func pruneCancelledOperationIDs(for records: [OperationRecord]) {
        guard !cancelledOperationIDs.isEmpty else { return }
        let retainableIDs = Set(records.compactMap { record -> UUID? in
            switch record.status {
            case .running, .cancelled:
                return record.id
            case .completed, .failed:
                return nil
            }
        })
        cancelledOperationIDs.formIntersection(retainableIDs)
    }

    func dismissOperation(_ id: UUID) {
        cancelledOperationIDs.remove(id)
        operations.dismiss(id: id)
    }

    func cancelProcess(for operationID: UUID) {
        if let groupHandle = operationProcessGroups[operationID] {
            groupHandle.terminateProcessGroup()
        }
        if let process = operationProcesses[operationID], process.isRunning {
            let pid = process.processIdentifier
            if pid > 0 {
                DispatchQueue.global(qos: .userInitiated).async {
                    let killer = Process()
                    killer.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
                    killer.arguments = ["-TERM", "-P", "\(pid)"]
                    killer.standardInput = FileHandle.nullDevice
                    killer.standardOutput = FileHandle.nullDevice
                    killer.standardError = FileHandle.nullDevice
                    try? killer.run()
                    killer.waitUntilExit()
                }
            }
            process.terminate()
        }
        if let target = operationPrefixTargets[operationID] {
            let wineserver = URL(fileURLWithPath: target.wineRoot)
                .appendingPathComponent("bin/wineserver")
                .path
            let prefixPath = target.prefixPath
            DispatchQueue.global(qos: .userInitiated).async {
                guard FileManager.default.isExecutableFile(atPath: wineserver) else { return }
                var env = ProcessInfo.processInfo.environment
                env["WINEPREFIX"] = prefixPath
                _ = Self.runProcessSync(
                    executable: wineserver,
                    arguments: ["-k"],
                    environment: env,
                    currentDirectory: nil
                )
            }
        }
    }

}
