import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CacheView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n
    @State private var selectedEntryPath: String?
    @State private var confirmCleanAll = false

    private var selectedEntry: CacheEntry? {
        service.cacheResponse?.entries.first(where: { $0.path == selectedEntryPath })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    importArchivePrompt()
                } label: {
                    Label(l10n.t("导入…", "Import…"), systemImage: "square.and.arrow.down")
                }
                .disabled(service.isBusy)
                .help(l10n.t("导入着色器缓存归档", "Import Shader Cache Archive"))

                Button {
                    Task { await service.cleanCache(exe: nil, staleOnly: true, all: false) }
                } label: {
                    Label(l10n.t("清理旧版本", "Clean Stale"), systemImage: "sparkles")
                }
                .disabled(service.isBusy)
                .help(l10n.t("清理旧版本 AIRCONV 缓存", "Clean Stale AIRCONV Caches"))

                Button(role: .destructive) {
                    confirmCleanAll = true
                } label: {
                    Label(l10n.t("全部清理", "Clean All"), systemImage: "trash")
                }
                .disabled(service.isBusy || (service.cacheResponse?.entries.isEmpty ?? true))
                .help(l10n.t("清理全部着色器缓存", "Clean All Shader Caches"))

                Button {
                    Task { await service.refreshCache() }
                } label: {
                    Label(l10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
                .disabled(service.isBusy)
                .help(l10n.t("刷新缓存列表", "Refresh Cache Status"))
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()

            Group {
            switch service.cacheState {
            case .loading where service.cacheResponse == nil:
                ProgressView(l10n.t("正在读取着色器缓存…", "Loading shader cache…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption)
                        .textSelection(.enabled)
                    Button(l10n.t("重试", "Retry")) {
                        Task { await service.refreshCache() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                HStack(spacing: 0) {
                    entryList
                    Divider()
                    detailPane
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        }
        .confirmationDialog(
            l10n.t("清理全部着色器与管线缓存？", "Clean All Shader & Pipeline Caches?"),
            isPresented: $confirmCleanAll,
            titleVisibility: .visible
        ) {
            Button(l10n.t("删除所有缓存着色器与归档", "Delete All Cached Shaders & Archives"), role: .destructive) {
                Task { await service.cleanCache(exe: nil, staleOnly: false, all: true) }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(l10n.t(
                "清理后游戏下次启动将重新编译着色器并生成 MTLBinaryArchive。",
                "Games will recompile shaders and rebuild MTLBinaryArchives on their next launch."
            ))
        }
    }

    private var entryList: some View {
        List(selection: $selectedEntryPath) {
            Section {
                if let entries = service.cacheResponse?.entries, !entries.isEmpty {
                    ForEach(entries) { ent in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ent.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(l10n.t(
                                    "DB \(ent.dbFiles.count) · 归档 \(ent.metallibs.count)",
                                    "DB \(ent.dbFiles.count) · Archives \(ent.metallibs.count)"
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text(formatByteCount(ent.totalBytes))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .tag(ent.path)
                    }
                } else {
                    Text(l10n.t("暂无缓存目标。", "No cached shader targets yet."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                if let cache = service.cacheResponse {
                    Text(l10n.t(
                        "总计 \(formatByteCount(cache.totalBytes)) · AIRCONV v\(cache.airconvVersion)",
                        "Total \(formatByteCount(cache.totalBytes)) · AIRCONV v\(cache.airconvVersion)"
                    ))
                } else {
                    Text(l10n.t("已缓存程序", "Cached Executables"))
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .frame(width: 268)
        .onAppear {
            if selectedEntryPath == nil {
                selectedEntryPath = service.cacheResponse?.entries.first?.path
            }
        }
    }

    private var detailPane: some View {
        Group {
            if let ent = selectedEntry {
                Form {
                    Section {
                        HStack {
                            Text(ent.name)
                                .font(.title3.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            Text(formatByteCount(ent.totalBytes))
                                .font(.headline.monospacedDigit())
                            }
                        LabeledContent(l10n.t("缓存路径", "Path")) {
                            Text(ent.path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        LabeledContent(l10n.t("SQLite 着色器库", "SQLite Shader DB Files")) {
                            Text("\(ent.dbFiles.count)")
                        }
                        LabeledContent(l10n.t("MTLBinaryArchive 分片", "MTLBinaryArchive Shards")) {
                            Text("\(ent.metallibs.count)")
                        }
                        LabeledContent("com.apple.metal") {
                            Text(formatByteCount(ent.comAppleMetalBytes))
                        }
                        LabeledContent(l10n.t("过期文件数", "Stale Items")) {
                            Text("\(ent.staleFiles.count + ent.gpuarchiverDirs.count)")
                        }

                        HStack(spacing: 8) {
                            Button(l10n.t("在访达中显示", "Reveal in Finder")) {
                                service.revealInFinder(path: ent.path)
                            }
                            Button(l10n.t("导出缓存归档 (.tar.gz)…", "Export Cache Archive…")) {
                                exportArchivePrompt(exe: ent.name)
                            }
                            .disabled(service.isBusy)
                            Button(l10n.t("清理此程序缓存", "Clean Target"), role: .destructive) {
                                Task { await service.cleanCache(exe: ent.name, staleOnly: false, all: false) }
                            }
                            .disabled(service.isBusy)
                            Spacer()
                        }
                        .controlSize(.small)
                    }

                    if !ent.metallibs.isEmpty {
                        Section(l10n.t("MTLBinaryArchive 管线分片 (.metallib)", "MTLBinaryArchive Shards (.metallib)")) {
                            ForEach(ent.metallibs, id: \.name) { item in
                                HStack {
                                    Text(item.name)
                                        .font(.caption.monospaced())
                                    Spacer()
                                    Text(formatByteCount(item.size))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView(
                    l10n.t("选择一个已缓存的可执行程序", "Select a Cached Executable"),
                    systemImage: "internaldrive",
                    description: Text(l10n.t(
                        "查看 DXIL/DXBC SQLite 着色器缓存、MTLBinaryArchive 分片，或导出/导入归档以便跨设备迁移。",
                        "Inspect DXIL/DXBC SQLite caches, MTLBinaryArchive shards, or export/import caches between machines."
                    ))
                )
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func exportArchivePrompt(exe: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(exe)-shader-cache.tar.gz"
        panel.allowedContentTypes = [.gzip]
        if panel.runModal() == .OK, let dest = panel.url {
            Task { await service.exportCache(exe: exe, destinationURL: dest) }
        }
    }

    private func importArchivePrompt() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.gzip]
        guard panel.runModal() == .OK, let archive = panel.url else { return }

        let alert = NSAlert()
        alert.messageText = l10n.t("目标可执行程序文件名", "Target Executable Name")
        alert.informativeText = l10n.t(
            "输入要导入着色器缓存的 Windows 可执行程序文件名（例如 game.exe）：",
            "Enter the Windows executable name (e.g. game.exe) to import the shader cache for:"
        )
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = selectedEntry?.name ?? "game.exe"
        alert.accessoryView = field
        alert.addButton(withTitle: l10n.t("导入", "Import"))
        alert.addButton(withTitle: l10n.t("取消", "Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            let target = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty {
                Task { await service.importCache(archiveURL: archive, exe: target) }
            }
        }
    }
}
