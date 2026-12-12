import AppKit
import VulmetKit
import SwiftUI

struct SaveBackupsSheet: View {
    @ObservedObject var service: BackendService
    let item: LibraryItem
    let autoBackupOnAppear: Bool

    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var backups: [SaveBackupRecord] = []
    @State private var saveDirectories: [ContainerSaveDirectory] = []
    @State private var hostSymlinkPaths: Set<String> = []
    @State private var isWorking = false
    @State private var statusBanner: String?
    @State private var errorBanner: String?
    @State private var pendingRestore: SaveBackupRecord?
    @State private var pendingDelete: SaveBackupRecord?
    @State private var didTriggerAutoBackup = false

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                LibraryItemIcon(item: item, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.t("存档备份与安全还原", "Save Backups & Safe Restore"))
                        .font(.headline)
                    Text(item.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button {
                    createSnapshot()
                } label: {
                    Label(l10n.t("立即备份当前存档", "Backup Now"), systemImage: "archivebox.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isWorking || existingSaveDirectories.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()

            if let statusBanner {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(statusBanner)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.09))
                Divider()
            }

            if let errorBanner {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorBanner)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.09))
                Divider()
            }

            Form {
                Section(l10n.t("已识别的存档目录", "Detected Save Directories")) {
                    if existingSaveDirectories.isEmpty {
                        Text(l10n.t(
                            "当前容器中尚未生成 Documents / AppData 存档目录，运行一次应用后再试。",
                            "No existing Documents / AppData save directories were found in this container yet."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        ForEach(existingSaveDirectories) { dir in
                            let isHostSymlink = hostSymlinkPaths.contains(dir.path)
                            HStack(spacing: 8) {
                                Image(systemName: isHostSymlink ? "link" : "folder.fill")
                                    .font(.caption)
                                    .foregroundStyle(isHostSymlink ? .orange : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(l10n.t(dir.kind.labelZH, dir.kind.labelEN))
                                            .font(.caption.weight(.medium))
                                        if isHostSymlink {
                                            BadgeChip(
                                                text: l10n.t("宿主符号链接（自动跳过）", "Host Symlink (Skipped)"),
                                                tint: .orange
                                            )
                                        }
                                    }
                                    Text(dir.path)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    service.openSaveDirectoryAsync(dir, for: item)
                                } label: {
                                    Image(systemName: "arrow.up.forward.square")
                                }
                                .buttonStyle(.borderless)
                                .help(l10n.t("在访达中打开", "Open in Finder"))
                            }
                        }
                    }
                }

                Section(l10n.t(
                    "历史快照 (\(backups.count))",
                    "Saved Snapshots (\(backups.count))"
                )) {
                    if isWorking && backups.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(l10n.t("正在处理存档快照…", "Working on save snapshot…"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if backups.isEmpty {
                        Text(l10n.t(
                            "暂无备份记录。点击右上角「立即备份当前存档」创建首个时间戳快照。",
                            "No backups yet. Click \"Backup Now\" to create your first timestamped snapshot."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        ForEach(backups) { record in
                            backupRow(record)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
            HStack {
                Button {
                    let dir = SaveBackupManager.itemBackupDirectory(itemID: item.id.uuidString)
                    Task { @MainActor in
                        await Task.detached(priority: .userInitiated) {
                            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        }.value
                        NSWorkspace.shared.open(dir)
                    }
                } label: {
                    Label(l10n.t("打开备份目录", "Open Backups Folder"), systemImage: "folder")
                }
                .controlSize(.small)
                Spacer()
                Button(l10n.t("关闭", "Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .frame(width: 560, height: 480)
        .task {
            await reloadData()
            if autoBackupOnAppear && !didTriggerAutoBackup && !existingSaveDirectories.isEmpty {
                didTriggerAutoBackup = true
                createSnapshot()
            }
        }
        .confirmationDialog(
            l10n.t("确认还原此存档快照？", "Restore This Save Snapshot?"),
            isPresented: Binding(
                get: { pendingRestore != nil },
                set: { if !$0 { pendingRestore = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let record = pendingRestore {
                Button(l10n.t("先安全快照再还原", "Snapshot Current & Restore"), role: .destructive) {
                    pendingRestore = nil
                    restoreSnapshot(record)
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {
                pendingRestore = nil
            }
        } message: {
            if let record = pendingRestore {
                Text(l10n.t(
                    "还原「\(record.id)」前，Vulmet 会先自动把当前存档备份为 pre-restore-*.zip，避免误操作丢失进度。",
                    "Before restoring \"\(record.id)\", Vulmet will automatically save your current files to pre-restore-*.zip."
                ))
            }
        }
        .confirmationDialog(
            l10n.t("删除存档备份？", "Delete Save Backup?"),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let record = pendingDelete {
                Button(l10n.t("删除", "Delete"), role: .destructive) {
                    pendingDelete = nil
                    deleteSnapshot(record)
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {
                pendingDelete = nil
            }
        }
    }

    private var existingSaveDirectories: [ContainerSaveDirectory] {
        saveDirectories.filter(\.exists)
    }

    @ViewBuilder
    private func backupRow(_ record: SaveBackupRecord) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: record.isPreRestoreSafetySnapshot ? "shield.lefthalf.filled" : "doc.zipper")
                .foregroundStyle(record.isPreRestoreSafetySnapshot ? .orange : .accentColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(record.id)
                        .font(.caption.monospaced().weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if record.isPreRestoreSafetySnapshot {
                        BadgeChip(text: l10n.t("还原前安全快照", "Pre-Restore Safety"), tint: .orange)
                    }
                }
                Text("\(Self.timestampFormatter.string(from: record.createdAt)) · \(formatByteCount(record.sizeBytes)) · \(record.sourceKinds.joined(separator: ", "))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button(l10n.t("还原", "Restore")) {
                pendingRestore = record
            }
            .controlSize(.small)
            .disabled(isWorking)

            Button {
                service.revealInFinder(path: record.archivePath)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help(l10n.t("在访达中显示", "Reveal in Finder"))

            Button(role: .destructive) {
                pendingDelete = record
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(isWorking)
            .help(l10n.t("删除快照", "Delete Backup"))
        }
        .padding(.vertical, 2)
    }

    private func reloadData() async {
        let itemID = item.id.uuidString
        let containerRoot = item.winePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let loaded = await Task.detached(priority: .userInitiated) { () -> (dirs: [ContainerSaveDirectory], symlinks: Set<String>, backups: [SaveBackupRecord]) in
            let dirs = containerRoot.isEmpty
                ? []
                : ContainerSaveDirectoryLocator.listSaveDirectories(forContainerRoot: containerRoot)
            var symlinks = Set<String>()
            for dir in dirs where dir.exists {
                if SaveBackupManager.isExternalSymlinkDirectory(dir.path) {
                    symlinks.insert(dir.path)
                }
            }
            let backups = SaveBackupManager.listBackups(itemID: itemID)
            return (dirs, symlinks, backups)
        }.value
        saveDirectories = loaded.dirs
        hostSymlinkPaths = loaded.symlinks
        backups = loaded.backups
    }

    private func createSnapshot() {
        let itemID = item.id.uuidString
        let dirs = saveDirectories
        isWorking = true
        errorBanner = nil
        statusBanner = nil
        Task {
            let result: Result<SaveBackupRecord, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try SaveBackupManager.createBackup(itemID: itemID, directories: dirs)
                }
            }.value
            isWorking = false
            switch result {
            case .success(let rec):
                statusBanner = l10n.t(
                    "已创建存档快照：\(rec.id)（\(formatByteCount(rec.sizeBytes))）",
                    "Created save snapshot: \(rec.id) (\(formatByteCount(rec.sizeBytes)))"
                )
                await reloadData()
            case .failure(let err):
                errorBanner = err.localizedDescription
            }
        }
    }

    private func restoreSnapshot(_ record: SaveBackupRecord) {
        let itemID = item.id.uuidString
        let dirs = saveDirectories
        isWorking = true
        errorBanner = nil
        statusBanner = nil
        Task {
            let result: Result<SaveRestoreResult, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try SaveBackupManager.restoreBackup(record, itemID: itemID, targetDirectories: dirs)
                }
            }.value
            isWorking = false
            switch result {
            case .success(let res):
                let safetyNote = res.safetySnapshot.map {
                    l10n.t("（已先安全备份：\($0.id)）", " (safety snapshot: \($0.id))")
                } ?? ""
                statusBanner = l10n.t(
                    "已还原 \(res.restoredKinds.count) 个存档目录\(safetyNote)",
                    "Restored \(res.restoredKinds.count) save folder(s)\(safetyNote)"
                )
                await reloadData()
            case .failure(let err):
                errorBanner = err.localizedDescription
            }
        }
    }

    private func deleteSnapshot(_ record: SaveBackupRecord) {
        isWorking = true
        errorBanner = nil
        Task {
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try SaveBackupManager.deleteBackup(record)
                }
            }.value
            isWorking = false
            if case .failure(let err) = result {
                errorBanner = err.localizedDescription
            }
            await reloadData()
        }
    }
}
