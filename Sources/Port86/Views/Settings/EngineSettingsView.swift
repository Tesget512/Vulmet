import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EngineSettingsView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n

    var body: some View {
        Form {
            Section(l10n.t("推荐开源引擎 · WineCX (CrossOver-FOSS)", "Recommended Open-Source Engine · WineCX (CrossOver-FOSS)")) {
                ForEach(service.curatedWineCXReleases) { release in
                    let installed = service.isInstalledWineCX(release)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.green)
                            Text(release.name)
                                .font(.subheadline.weight(.semibold))
                            BadgeChip(text: release.license, tint: .green)
                            if installed {
                                BadgeChip(text: l10n.t("已安装", "Installed"), tint: .accentColor)
                            }
                            Spacer()
                            Button {
                                Task {
                                    _ = await service.downloadAndInstallWineCX(release, setAsDefault: true)
                                }
                            } label: {
                                Label(
                                    installed
                                        ? l10n.t("重新校验安装", "Reinstall & Verify")
                                        : l10n.t("一键下载并安装", "Download & Install"),
                                    systemImage: "arrow.down.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(service.isDownloadingEngine)
                        }
                        Text(l10n.t(
                            "基于开源 CrossOver 26.3 Wine 11.0 源码树构建（附带独立 Frameworks 运行库），原生支持 Steam 跨进程渲染、Denuvo 正版游戏与 D3DMetal-x86 v137。",
                            "Built from open-source CrossOver 26.3 Wine 11.0 sources with self-contained Frameworks. Supports native Steam cross-process rendering, Denuvo direct syscalls, and D3DMetal-x86 v137."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Text("v\(release.version) · \(formatByteCount(release.totalDownloadSize)) · SHA-256: \(release.archiveSha256.prefix(16))…")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(l10n.t("已安装引擎 (\(service.detectedWineEngines.count))", "Installed Engines (\(service.detectedWineEngines.count))")) {
                if service.detectedWineEngines.isEmpty {
                    Text(l10n.t("尚未安装 Wine 引擎。", "No Wine engine installed."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(service.detectedWineEngines) { engine in
                        let isPreferred = service.preferredWineEngine?.id == engine.id
                        let isWineCX = engine.engineFlavor == .winecx
                        HStack(spacing: 10) {
                            Image(systemName: isWineCX ? "checkmark.seal.fill" : "shippingbox.fill")
                                .foregroundStyle(isWineCX ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("\(engine.name) · v\(engine.version)")
                                        .font(.subheadline.weight(.semibold))
                                    BadgeChip(
                                        text: engine.flavorBadge(l10n),
                                        tint: isWineCX ? .green : .secondary
                                    )
                                    if engine.isDefault || isPreferred {
                                        BadgeChip(text: l10n.t("默认", "Default"), tint: .accentColor)
                                    }
                                }
                                Text(engine.wineRoot)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            if !engine.isDefault {
                                Button(l10n.t("设为默认", "Set Default")) {
                                    Task { _ = await service.setDefaultWineEngine(engine) }
                                }
                                .controlSize(.small)
                                .disabled(service.isDownloadingEngine)
                            }
                            Button(l10n.t("打开", "Open")) {
                                service.revealInFinder(path: engine.appPath ?? engine.wineRoot)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            if service.isDownloadingEngine {
                Section(l10n.t("下载进度", "Download Progress")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(service.downloadStatusText)
                            .font(.caption)
                        ProgressView(value: service.downloadProgress, total: 1)
                    }
                }
            }

            if !service.gcenxReleases.isEmpty {
                Section(l10n.t("上游 Gcenx Wine-Staging / Devel 可用版本", "Upstream Gcenx Wine-Staging / Devel Releases")) {
                    ForEach(service.gcenxReleases) { release in
                        DisclosureGroup("\(release.name) (\(release.tagName))") {
                            ForEach(release.assets) { asset in
                                HStack {
                                    Text("\(asset.name) · \(formatByteCount(asset.size))")
                                        .font(.caption2.monospaced())
                                    Spacer()
                                    Button(l10n.t("安装", "Install")) {
                                        Task {
                                            _ = await service.downloadAndInstallGcenxAsset(
                                                asset,
                                                tagName: release.tagName
                                            )
                                        }
                                    }
                                    .controlSize(.mini)
                                    .disabled(service.isDownloadingEngine)
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    importLocalEngine()
                } label: {
                    Label(l10n.t("导入本地", "Import Local"), systemImage: "folder.badge.plus")
                }
                .help(l10n.t("导入本地 Wine 引擎", "Import Local Wine Engine"))

                Button {
                    Task { await service.fetchGcenxReleases() }
                } label: {
                    Label(l10n.t("获取 Gcenx Releases", "Fetch Gcenx Releases"), systemImage: "arrow.down.circle")
                }
                .disabled(service.isFetchingReleases)
                .help(l10n.t("获取 Gcenx Wine Releases", "Fetch Gcenx Releases"))
            }
        }
    }

    private func importLocalEngine() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "xz") ?? .data,
            UTType(filenameExtension: "gz") ?? .data,
            UTType(filenameExtension: "tgz") ?? .data,
            UTType(filenameExtension: "tar") ?? .data,
            .folder,
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { _ = await service.importLocalWineEngine(url: url) }
    }
}
