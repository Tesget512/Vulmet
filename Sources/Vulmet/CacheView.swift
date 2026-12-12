import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

/// Unified shader and pipeline cache inspector across Mesa RADV, vkd3d-proton, DXVK, and D3DMetal.
struct CacheView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n
    @State private var selectedCategory: ShaderCacheCategory = .mesaRADV
    @State private var confirmCleanAll = false
    @State private var pendingCategoryClean: ShaderCacheCategory?
    @State private var pendingItemClean: ShaderCacheItem?
    @State private var primaryPathExists: Bool = false

    private var visibleCategories: [ShaderCacheCategorySummary] {
        service.cacheResponse?.categories ?? []
    }

    private var activeSummary: ShaderCacheCategorySummary? {
        visibleCategories.first(where: { $0.category == selectedCategory })
            ?? visibleCategories.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let cache = service.cacheResponse {
                    HStack(spacing: 8) {
                        Image(systemName: "internaldrive")
                            .foregroundStyle(.secondary)
                        Text(l10n.t(
                            "总占用 \(formatByteCount(cache.totalBytes))",
                            "Total \(formatByteCount(cache.totalBytes))"
                        ))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        Text(l10n.t(
                            "· \(cache.totalEntryCount) 条目 · \(cache.totalFileCount) 文件 · \(cache.categories.count) 类别",
                            "· \(cache.totalEntryCount) items · \(cache.totalFileCount) files · \(cache.categories.count) categories"
                        ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)

                Button(role: .destructive) {
                    confirmCleanAll = true
                } label: {
                    Label(l10n.t("全部清理", "Clean All"), systemImage: "trash")
                }
                .disabled(service.isBusy || (service.cacheResponse?.isEmpty ?? true))
                .help(l10n.t("清理全部类别着色器缓存", "Clean All Shader Cache Categories"))

                Button {
                    Task { await service.refreshCache() }
                } label: {
                    Label(l10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
                .disabled(service.isBusy)
                .help(l10n.t("重新扫描着色器缓存占用", "Rescan Shader Cache Disk Usage"))
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()

            Group {
                switch service.cacheState {
                case .loading where service.cacheResponse == nil:
                    ProgressView(l10n.t("正在扫描多引擎着色器缓存…", "Scanning shader caches…"))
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
                        categoryList
                        Divider()
                        detailPane
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: visibleCategories.map(\.category)) { _, available in
            if !available.contains(selectedCategory), let first = available.first {
                selectedCategory = first
            }
        }
        .task(id: activeSummary?.primaryPath ?? "") {
            let path = activeSummary?.primaryPath ?? ""
            guard !path.isEmpty else {
                primaryPathExists = false
                return
            }
            let exists = await Task.detached(priority: .utility) {
                FileManager.default.fileExists(atPath: path)
            }.value
            if !Task.isCancelled {
                primaryPathExists = exists
            }
        }
        .confirmationDialog(
            l10n.t("清理全部着色器缓存？", "Clean All Shader Caches?"),
            isPresented: $confirmCleanAll,
            titleVisibility: .visible
        ) {
            Button(l10n.t("清理全部缓存", "Delete All Shader Caches"), role: .destructive) {
                Task { await service.cleanAllCaches() }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(l10n.t(
                "将删除所有已扫描类别（Mesa RADV、vkd3d-proton、DXVK 及 D3DMetal）的着色器缓存，游戏下次启动时会自动重建。",
                "Removes cached shaders across all detected categories (Mesa RADV, vkd3d-proton, DXVK, and D3DMetal). Games will rebuild caches automatically on next launch."
            ))
        }
        .confirmationDialog(
            l10n.t(
                "清理「\(pendingCategoryClean?.titleZH ?? "")」全部缓存？",
                "Clean all caches in \"\(pendingCategoryClean?.titleEN ?? "")\"?"
            ),
            isPresented: Binding(
                get: { pendingCategoryClean != nil },
                set: { if !$0 { pendingCategoryClean = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let cat = pendingCategoryClean {
                Button(l10n.t("清理此类别", "Clean Category"), role: .destructive) {
                    pendingCategoryClean = nil
                    Task { await service.cleanCacheCategory(cat) }
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {
                pendingCategoryClean = nil
            }
        } message: {
            Text(l10n.t(
                "仅删除该类别下的着色器缓存文件，不影响游戏本体与存档。",
                "Removes shader cache files in this category only; game installations and saves are untouched."
            ))
        }
        .confirmationDialog(
            l10n.t(
                "清理「\(pendingItemClean?.name ?? "")」缓存？",
                "Clean cache entry \"\(pendingItemClean?.name ?? "")\"?"
            ),
            isPresented: Binding(
                get: { pendingItemClean != nil },
                set: { if !$0 { pendingItemClean = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = pendingItemClean {
                Button(l10n.t("删除此条目", "Delete Entry"), role: .destructive) {
                    pendingItemClean = nil
                    Task { await service.cleanCacheItem(item) }
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {
                pendingItemClean = nil
            }
        } message: {
            Text(pendingItemClean?.path ?? "")
        }
    }

    private var categoryList: some View {
        List(selection: $selectedCategory) {
            Section(l10n.t("缓存引擎分类", "Cache Categories")) {
                ForEach(visibleCategories) { summary in
                    HStack(spacing: 10) {
                        Image(systemName: summary.category.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 18, alignment: .center)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t(summary.category.titleZH, summary.category.titleEN))
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(l10n.t(
                                "\(summary.category.engineBadge) · \(summary.entries.count) 项",
                                "\(summary.category.engineBadge) · \(summary.entries.count) item(s)"
                            ))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(formatByteCount(summary.totalBytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(summary.totalBytes > 0 ? .primary : .secondary)
                    }
                    .padding(.vertical, 4)
                    .tag(summary.category)
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .frame(width: 282)
        .onAppear {
            if !visibleCategories.contains(where: { $0.category == selectedCategory }),
               let first = visibleCategories.first {
                selectedCategory = first.category
            }
        }
    }

    private var detailPane: some View {
        Group {
            if let summary = activeSummary {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        categoryOverviewCard(summary)
                        entriesCard(summary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                }
            } else {
                ContentUnavailableView(
                    l10n.t("暂无着色器缓存信息", "No Shader Cache Data"),
                    systemImage: "internaldrive",
                    description: Text(l10n.t(
                        "点击右上角「刷新」重新扫描 Mesa RADV、vkd3d-proton、DXVK 与 D3DMetal 缓存目录。",
                        "Click Refresh to scan Mesa RADV, vkd3d-proton, DXVK, and D3DMetal shader cache directories."
                    ))
                )
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Category Overview & Entry List

    private func categoryOverviewCard(_ summary: ShaderCacheCategorySummary) -> some View {
        ContainerSectionCard(
            title: l10n.t(summary.category.titleZH, summary.category.titleEN),
            subtitle: l10n.t(summary.category.descriptionZH, summary.category.descriptionEN),
            systemImage: summary.category.symbolName,
            headerAccessory: {
                HStack(spacing: 8) {
                    if summary.category == .d3dMetal {
                        Button {
                            importArchivePrompt()
                        } label: {
                            Label(l10n.t("导入…", "Import…"), systemImage: "square.and.arrow.down")
                        }
                        .controlSize(.small)
                        .disabled(service.isBusy)
                    }
                    Button(role: .destructive) {
                        pendingCategoryClean = summary.category
                    } label: {
                        Label(l10n.t("清理此类别", "Clean Category"), systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(service.isBusy || summary.entries.isEmpty)
                }
            }
        ) {
            ContainerLabeledRow(l10n.t("真实磁盘占用", "Disk Usage")) {
                HStack(spacing: 8) {
                    Text(formatByteCount(summary.totalBytes))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    BadgeChip(
                        text: l10n.t(
                            "\(summary.entries.count) 条目 · \(summary.totalFileCount) 文件",
                            "\(summary.entries.count) items · \(summary.totalFileCount) files"
                        ),
                        tint: summary.entries.isEmpty ? .secondary : .accentColor
                    )
                }
            }

            Divider()

            ContainerLabeledRow(l10n.t("主缓存路径", "Primary Path")) {
                HStack(spacing: 8) {
                    Text(summary.primaryPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .layoutPriority(1)
                    Button {
                        revealExistingPath(summary.primaryPath)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .controlSize(.small)
                    .disabled(!primaryPathExists)
                    .help(l10n.t("在访达中显示", "Reveal in Finder"))
                    .accessibilityLabel(l10n.t("在访达中显示", "Reveal in Finder"))
                }
                .layoutPriority(1)
            }

            if summary.category == .mesaRADV {
                Divider()
                HStack(alignment: .center, spacing: 12) {
                    Text(l10n.t("默认缓存策略", "Cache Policy"))
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        BadgeChip(
                            text: "MESA_SHADER_CACHE_MAX_SIZE=\(WineLaunchEnvironment.defaultMesaShaderCacheMaxSize)",
                            tint: .green
                        )
                        .fixedSize(horizontal: true, vertical: false)
                        BadgeChip(
                            text: l10n.t("多文件默认模式", "Multi-file Default"),
                            tint: .secondary
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.vertical, 2)
            } else if summary.category == .dxvk {
                Divider()
                ContainerLabeledRow(l10n.t("已扫描容器", "Scanned Containers")) {
                    Text(l10n.t(
                        "\(summary.scannedPaths.count) 个 Wine 容器 (*.dxvk-cache)",
                        "\(summary.scannedPaths.count) Wine container(s) (*.dxvk-cache)"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func entriesCard(_ summary: ShaderCacheCategorySummary) -> some View {
        ContainerSectionCard(
            title: l10n.t("缓存条目 (\(summary.entries.count))", "Cache Entries (\(summary.entries.count))"),
            systemImage: "list.bullet.rectangle"
        ) {
            if summary.entries.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.secondary)
                    Text(l10n.t(
                        "该类别当前没有已落盘的着色器缓存文件。",
                        "No shader cache files found in this category yet."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(summary.entries.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider().padding(.vertical, 8)
                        }
                        cacheEntryRow(item)
                    }
                }
            }
        }
    }

    private func cacheEntryRow(_ item: ShaderCacheItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.isLegacy {
                        BadgeChip(text: l10n.t("旧默认路径", "Legacy Path"), tint: .orange)
                    }
                    if let containerName = item.containerName, !containerName.isEmpty {
                        BadgeChip(text: containerName, tint: .blue)
                    }
                }
                Text(item.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(formatByteCount(item.sizeBytes))
                    .font(.subheadline.weight(.medium).monospacedDigit())
                Text(l10n.t("\(item.fileCount) 文件", "\(item.fileCount) file(s)"))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                if item.canExportArchive {
                    Button {
                        exportArchivePrompt(exe: item.name)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .controlSize(.small)
                    .disabled(service.isBusy)
                    .help(l10n.t("导出归档", "Export Archive"))
                    .accessibilityLabel(l10n.t("导出归档", "Export Archive"))
                }
                Button {
                    revealExistingPath(item.path)
                } label: {
                    Image(systemName: "folder")
                }
                .controlSize(.small)
                .help(l10n.t("在访达中显示", "Reveal in Finder"))
                .accessibilityLabel(l10n.t("在访达中显示", "Reveal in Finder"))

                Button(role: .destructive) {
                    pendingItemClean = item
                } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .disabled(service.isBusy)
                .help(l10n.t("清理此条目", "Clean Entry"))
                .accessibilityLabel(l10n.t("清理此条目", "Clean Entry"))
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Archive Import / Export Prompts

    private func revealExistingPath(_ path: String) {
        Task { @MainActor in
            let exists = await Task.detached(priority: .userInitiated) {
                FileManager.default.fileExists(atPath: path)
            }.value
            if exists {
                service.revealInFinder(path: path)
            }
        }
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
        field.stringValue = "game.exe"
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
