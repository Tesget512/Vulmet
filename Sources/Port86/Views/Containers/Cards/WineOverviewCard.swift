import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Level 1: Overview & Quick Actions

struct WineOverviewCard: View {
    @ObservedObject var service: BackendService
    let prefix: PrefixSummary
    let onLaunchTool: (String) -> Void
    let onRequestClone: () -> Void
    let onRequestRename: () -> Void
    @EnvironmentObject private var l10n: L10n
    @State private var isDropTargeted = false
    @State private var showRunningProcesses = false

    private var engineLabel: String? {
        guard let enginePath = prefix.wineRoot, !enginePath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: enginePath)
        if url.lastPathComponent == "engine" {
            return url.deletingLastPathComponent().lastPathComponent
        }
        return url.lastPathComponent
    }

    var body: some View {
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
                        if let engineLabel {
                            BadgeChip(text: engineLabel, tint: .secondary)
                        }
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

