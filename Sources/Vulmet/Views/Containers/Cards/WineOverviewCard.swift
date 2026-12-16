import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Level 1: Overview & Quick Actions

struct WineOverviewCard: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let prefix: PrefixSummary
    let onLaunchTool: (String) -> Void
    let onRequestClone: () -> Void
    let onRequestRename: () -> Void
    @EnvironmentObject private var l10n: L10n
    @State private var isDropTargeted = false
    @State private var showRunningProcesses = false
    @State private var showScanSteamGames = false
    @State private var hasInstalledSteam = false
    @State private var isSwitchingEngine = false

    private var effectiveEngineInfo: (resolution: EngineResolution, engine: WineEngineInfo?) {
        service.resolveEffectiveEngine(for: prefix)
    }

    private var effectiveEngineLabel: String {
        let resolved = effectiveEngineInfo
        if let engine = resolved.engine {
            return engine.name
        }
        let fallback = service.engineDisplayName(forWineRoot: resolved.resolution.wineRoot)
        return fallback.isEmpty ? l10n.t("默认引擎", "Default Engine") : fallback
    }

    private var globalDefaultEngineName: String {
        service.preferredWineEngine?.name ?? l10n.t("未设置", "Not Set")
    }

    private var currentSlotSelectionTag: String {
        if prefix.followGlobalEngine {
            return ""
        }
        return ContainerEnginePolicy.normalizeWineRoot(prefix.wineRoot)
    }

    private var hardcodedContainerItemCount: Int {
        let records = store.items.map { item in
            EngineMigrationPlanner.ItemRecord(
                id: item.id,
                title: item.title,
                wineRoot: item.wineRoot,
                winePrefix: item.winePrefix
            )
        }
        return EngineMigrationPlanner.hardcodedItems(inContainerPath: prefix.path, items: records).count
    }

    var body: some View {
        let resolvedEngine = effectiveEngineInfo
        let slotTag = currentSlotSelectionTag
        let hardcodedCount = hardcodedContainerItemCount

        ContainerSectionCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(
                        Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(prefix.name)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                        if service.isExternalPrefix(prefix.path) {
                            BadgeChip(text: l10n.t("外置挂载", "External"), tint: .blue)
                        }
                        BadgeChip(
                            text: "\(effectiveEngineLabel) · \(l10n.t(resolvedEngine.resolution.source.containerLabelZH, resolvedEngine.resolution.source.containerLabelEN))",
                            tint: resolvedEngine.resolution.source == .globalDefault ? .accentColor : .secondary
                        )
                    }
                    Text(prefix.path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                StatusPill(
                    label: prefix.initialized
                        ? l10n.t("就绪", "Ready")
                        : l10n.t("未初始化", "Not Initialized"),
                    ok: prefix.initialized
                )
            }

            if let performance = service.lastClonePerformance,
               URL(fileURLWithPath: performance.dest).lastPathComponent == prefix.name {
                HStack(spacing: 8) {
                    Image(systemName: performance.cowUsed ? "bolt.fill" : "doc.on.doc.fill")
                        .foregroundStyle(performance.cowUsed ? .green : .orange)
                    Text(
                        performance.elapsedMs.map {
                            l10n.t(
                                "APFS CoW 克隆耗时 \($0) ms",
                                "APFS CoW clone took \($0) ms"
                            )
                        } ?? l10n.t("容器克隆完成", "Container clone completed")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 10) {
                    Label(l10n.t("运行引擎", "Running Engine"), systemImage: "cpu")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    Picker(
                        l10n.t("运行引擎", "Running Engine"),
                        selection: Binding(
                            get: { slotTag },
                            set: { newValue in
                                guard newValue != slotTag, !isSwitchingEngine else { return }
                                isSwitchingEngine = true
                                let targetPath = prefix.path
                                let followGlobal = newValue.isEmpty
                                let pinnedRoot: String? = followGlobal ? nil : newValue
                                Task {
                                    _ = await service.switchContainerEngine(
                                        prefixPath: targetPath,
                                        followGlobal: followGlobal,
                                        pinnedWineRoot: pinnedRoot,
                                        normalizeItemsIn: store
                                    )
                                    isSwitchingEngine = false
                                }
                            }
                        )
                    ) {
                        Text(l10n.t(
                            "跟随全局默认（\(globalDefaultEngineName)）",
                            "Follow Global Default (\(globalDefaultEngineName))"
                        ))
                        .tag("")

                        ForEach(service.detectedWineEngines) { engine in
                            Text(engine.pickerLabel(l10n))
                                .tag(ContainerEnginePolicy.normalizeWineRoot(engine.wineRoot))
                        }

                        if !slotTag.isEmpty
                            && !service.detectedWineEngines.contains(where: {
                                ContainerEnginePolicy.normalizeWineRoot($0.wineRoot) == slotTag
                            }) {
                            Text(service.engineDisplayName(forWineRoot: slotTag))
                                .tag(slotTag)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .disabled(service.isBusy || isSwitchingEngine)
                    .accessibilityIdentifier("container-slot-engine-picker")
                    .accessibilityLabel(l10n.t("容器运行引擎", "Container Running Engine"))

                    if isSwitchingEngine {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Spacer(minLength: 0)

                    if hardcodedCount > 0 {
                        Button {
                            _ = service.normalizeContainerItemsToInheritEngine(prefixPath: prefix.path, store: store)
                        } label: {
                            Label(
                                l10n.t(
                                    "同步 \(hardcodedCount) 个程序跟随容器",
                                    "Sync \(hardcodedCount) App(s) to Container"
                                ),
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                        }
                        .controlSize(.small)
                        .disabled(service.isBusy || isSwitchingEngine)
                        .help(l10n.t(
                            "将该容器内固定绑定旧引擎的程序统一设为「跟随所属容器」",
                            "Switch apps with hardcoded engine paths in this container to follow the container engine"
                        ))
                    }
                }

                Text(l10n.t(
                    "切换运行引擎时自动执行 wineboot -u 平滑更新前缀系统组件，完整保留 C 盘文件、已安装程序、Steam 与存档。",
                    "Switching engines runs wineboot -u to refresh prefix system DLLs while preserving C: drive files, installed apps, Steam, and saves."
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            ContainerFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                Button {
                    service.presentRunCommand(preselectedPrefixPath: prefix.path)
                } label: {
                    Label(l10n.t("运行命令…", "Run Command…"), systemImage: "play.rectangle")
                }
                .accessibilityLabel(l10n.t("运行命令…", "Run Command…"))

                Button {
                    service.revealInFinder(path: prefix.path + "/drive_c")
                } label: {
                    Label(l10n.t("打开 C 盘", "Open C: Drive"), systemImage: "folder")
                }

                Button {
                    onLaunchTool("terminal")
                } label: {
                    Label(l10n.t("在终端中打开", "Open in Terminal"), systemImage: "terminal")
                }

                Button {
                    onLaunchTool("winecfg")
                } label: {
                    Label(l10n.t("Wine 设置 (winecfg)", "Wine Settings (winecfg)"), systemImage: "gearshape.2")
                }
                .accessibilityIdentifier("container-open-winecfg")
                .accessibilityLabel(l10n.t("Wine 设置 (winecfg)", "Wine Settings (winecfg)"))
                .help(l10n.t(
                    "使用当前容器引擎与 WINEPREFIX 打开原生 Wine 配置窗口（winecfg）",
                    "Open native Wine configuration (winecfg) using this container's Wine engine and WINEPREFIX"
                ))

                Menu {
                    Button("winecfg") { onLaunchTool("winecfg") }
                    Button("regedit") { onLaunchTool("regedit") }
                    Button("taskmgr") { onLaunchTool("taskmgr") }
                    Button("uninstaller") { onLaunchTool("uninstaller") }
                } label: {
                    Label(l10n.t("Windows 工具", "Windows Tools"), systemImage: "wrench.and.screwdriver")
                }
                .fixedSize()

                Button {
                    onRequestClone()
                } label: {
                    Label(l10n.t("克隆", "Clone"), systemImage: "doc.on.doc")
                }

                Button {
                    onRequestRename()
                } label: {
                    Label(l10n.t("重命名", "Rename"), systemImage: "pencil")
                }
                .disabled(service.isBusy)

                Button {
                    promptExportArchive()
                } label: {
                    Label(l10n.t("导出备份", "Export Backup"), systemImage: "archivebox")
                }
                .disabled(service.isBusy)
                .help(l10n.t("打包为 .tar.gz 归档（自动跳过外部软链与大缓存）", "Export container to a .tar.gz backup"))

                Button {
                    showRunningProcesses = true
                } label: {
                    Label(l10n.t("运行中进程", "Running Processes"), systemImage: "list.bullet.rectangle")
                }
                .accessibilityLabel(l10n.t("运行中进程", "Running Processes"))

                if hasInstalledSteam {
                    Button {
                        showScanSteamGames = true
                    } label: {
                        Label(l10n.t("扫描 Steam 游戏…", "Scan Steam Games…"), systemImage: "magnifyingglass")
                    }
                    .accessibilityIdentifier("container-scan-steam-games")
                }

                Button(role: .destructive) {
                    onLaunchTool("kill")
                } label: {
                    Label(l10n.t("Kill Wineserver", "Kill Wineserver"), systemImage: "xmark.octagon")
                }
                .accessibilityLabel("Kill Wineserver")
            }
            .controlSize(.small)
        }
        .sheet(isPresented: $showRunningProcesses) {
            ContainerProcessesSheet(
                service: service,
                prefix: prefix,
                onKillWineserver: { onLaunchTool("kill") }
            )
            .environmentObject(l10n)
        }
        .sheet(isPresented: $showScanSteamGames) {
            ScanSteamGamesSheet(
                service: service,
                store: store,
                initialPrefixPath: prefix.path
            )
            .environmentObject(l10n)
        }
        .task(id: prefix.path) {
            let targetPath = prefix.path
            hasInstalledSteam = await Task.detached(priority: .utility) {
                SteamLibraryScanner.resolveSteamRoot(prefixPath: targetPath) != nil
            }.value
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.08))
                    )
                    .overlay {
                        Label(
                            l10n.t("松开以在「\(prefix.name)」中运行或安装", "Drop to Run or Install in \(prefix.name)"),
                            systemImage: "arrow.down.doc.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                    }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        let url: URL?
                        if let u = item as? URL {
                            url = u
                        } else if let data = item as? Data {
                            url = URL(dataRepresentation: data, relativeTo: nil)
                        } else if let nsurl = item as? NSURL {
                            url = nsurl as URL
                        } else {
                            url = nil
                        }
                        guard let url, WindowsExecutableKind.classify(path: url.path) != nil else { return }
                        DispatchQueue.main.async {
                            service.routeIncomingURL(url, preselectedPrefixPath: prefix.path)
                        }
                    }
                    return true
                }
            }
            return false
        }
    }

    private func promptExportArchive() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.gzip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(prefix.name)-backup.tar.gz"
        panel.message = l10n.t(
            "选择容器 .tar.gz 备份保存位置（自动跳过 dosdevices 软链与大缓存）",
            "Choose destination for the container .tar.gz backup"
        )
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let srcPath = prefix.path
        Task {
            if let exported = await service.exportPrefixArchive(prefixPath: srcPath, destinationURL: dest) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: exported.archivePath)])
            }
        }
    }
}

