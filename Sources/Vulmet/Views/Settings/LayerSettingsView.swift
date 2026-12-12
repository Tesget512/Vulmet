import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

struct LayerSettingsView: View {
    @ObservedObject var service: BackendService
    let store: LibraryStore
    @EnvironmentObject var l10n: L10n
    @State private var pendingRemoveKind: String?
    @State private var showLegacyLayers = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    Task {
                        await service.refreshLayers()
                    }
                } label: {
                    Label(l10n.t("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .help(l10n.t("刷新图形转译层", "Refresh Graphics Layers"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()

            Group {
            switch service.layersState {
            case .loading where service.graphicsLayers.isEmpty:
                ProgressView(l10n.t("正在读取图形转译层…", "Loading graphics layers…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption)
                        .textSelection(.enabled)
                    Button(l10n.t("重试", "Retry")) {
                        Task { await service.refreshLayers() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                Form {
                    if service.isInstallingLayer {
                        LayerDownloadProgressSection(downloadProgress: service.downloadProgressStore)
                    }

                    accelVKStackSection
                    d3dMetalSection

                    Section {
                        DisclosureGroup(
                            l10n.t(
                                "更多 Metal 转译层",
                                "Additional Metal Layers"
                            ),
                            isExpanded: $showLegacyLayers
                        ) {
                            layerCardRow(
                                kind: .dxvk,
                                title: "DXVK-macOS",
                                subtitle: l10n.t(
                                    "DX10/11 → Vulkan → MoltenVK 转译层",
                                    "DX10/11 → Vulkan → MoltenVK translation layer"
                                ),
                                releases: service.dxvkReleases
                            )
                            Divider()
                            layerCardRow(
                                kind: .dxmt,
                                title: "DXMT",
                                subtitle: l10n.t(
                                    "DX10/11 → 原生 Metal 转译层",
                                    "DX10/11 → Native Metal translation layer"
                                ),
                                releases: service.dxmtReleases
                            )
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        }
        .confirmationDialog(
            l10n.t("移除图形转译层？", "Remove Graphics Layer?"),
            isPresented: Binding(
                get: { pendingRemoveKind != nil },
                set: { if !$0 { pendingRemoveKind = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let kind = pendingRemoveKind {
                Button(l10n.t("仍然移除", "Remove Anyway"), role: .destructive) {
                    pendingRemoveKind = nil
                    Task { _ = await service.removeLayer(kind: kind) }
                }
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {
                pendingRemoveKind = nil
            }
        } message: {
            if let kind = pendingRemoveKind {
                let count = store.items.filter { $0.graphicsBackend.rawValue == kind }.count
                Text(l10n.t(
                    "\(count) 个库条目正在使用该渲染层。",
                    "\(count) library items use this layer."
                ))
            }
        }
    }

    private var accelVKStackSection: some View {
        Section(l10n.t("AccelVK (RADV) 图形栈 · AMD RDNA 推荐", "AccelVK (RADV) Stack · AMD RDNA Recommended")) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(l10n.t("AccelVK 三件套", "AccelVK Complete Stack"))
                            .font(.headline)
                        if service.rdnaDetection.isAMDRDNA {
                            BadgeChip(text: "AMDRadeonX6000", tint: .green)
                        }
                        StatusPill(
                            label: service.isAccelVKStackComplete
                                ? l10n.t("三件套就绪", "Stack Ready")
                                : l10n.t("未完整安装", "Incomplete"),
                            ok: service.isAccelVKStackComplete
                        )
                    }
                    Text(l10n.t(
                        "包含 AccelVK (RADV Vulkan 1.4) + vkd3d-proton (DX12) + 官方 DXVK (DX9/10/11)，全程 SHA-256 校验与后台解压。",
                        "Includes AccelVK (RADV Vulkan 1.4) + vkd3d-proton (DX12) + Upstream DXVK (DX9/10/11) with SHA-256 verification."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { _ = await service.installAccelVKBundle() }
                } label: {
                    Label(
                        service.isAccelVKStackComplete
                            ? l10n.t("更新三件套", "Update Bundle")
                            : l10n.t("一键安装三件套", "Install 3-Piece Bundle"),
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isInstallingLayer)
            }
            .padding(.vertical, 2)

            layerCardRow(
                kind: .accelvk,
                title: "AccelVK (RADV)",
                subtitle: l10n.t(
                    "Tesget512/AccelVK · Mesa RADV + ACO 原生 AMD Vulkan 1.4 ICD",
                    "Tesget512/AccelVK · Mesa RADV + ACO Native AMD Vulkan 1.4 ICD"
                ),
                releases: service.accelvkReleases
            )
            layerCardRow(
                kind: .vkd3dProton,
                title: "vkd3d-proton",
                subtitle: l10n.t(
                    "HansKristian-Work/vkd3d-proton · Direct3D 12 → Vulkan (.tar.zst)",
                    "HansKristian-Work/vkd3d-proton · Direct3D 12 → Vulkan (.tar.zst)"
                ),
                releases: service.vkd3dReleases
            )
            layerCardRow(
                kind: .dxvkUpstream,
                title: "DXVK (Upstream)",
                subtitle: l10n.t(
                    "doitsujin/dxvk · 官方 DX9/10/11 → Vulkan（独立存储于 DXVK-Upstream）",
                    "doitsujin/dxvk · Upstream DX9/10/11 → Vulkan (stored in DXVK-Upstream)"
                ),
                releases: service.dxvkUpstreamReleases
            )
        }
    }

    private var d3dMetalSection: some View {
        let layer = service.graphicsLayers.first(where: { $0.kind == "d3dmetal" })
        let installed = service.isD3DMetalAvailable
        return Section(l10n.t("D3DMetal-x86 · Metal 3 转译层", "D3DMetal-x86 · Metal 3 Layer")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("D3DMetal-x86")
                                .font(.headline)
                            if let ver = DoctorPresentation.formatLayerVersionBadge(
                                layer?.version,
                                zhLocale: l10n.language == .zhHans
                            ) {
                                BadgeChip(text: ver, tint: .accentColor)
                            }
                            StatusPill(
                                label: installed
                                    ? l10n.t("已就绪", "Ready")
                                    : l10n.t("未安装", "Not Installed"),
                                ok: installed
                            )
                        }
                        Text(l10n.t(
                            "Tesget512/GPTK_For_x86 · Direct3D 10/11/12 → Metal 3（独立版可事后一键下载校验并即时生效）",
                            "Tesget512/GPTK_For_x86 · Direct3D 10/11/12 → Metal 3 (download & verify anytime without restart)"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if !service.resolvedRuntimePath.isEmpty {
                            Text(service.resolvedRuntimePath)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    Button(installed
                           ? l10n.t("更新 D3DMetal-x86", "Update D3DMetal-x86")
                           : l10n.t("一键下载安装", "Download & Install")) {
                        Task { _ = await service.installD3DMetalFromGitHub() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.isInstallingLayer)

                    Button(l10n.t("获取 Releases", "Releases")) {
                        Task { await service.fetchManagedLayerReleases(kind: .d3dmetal) }
                    }
                    .controlSize(.small)
                    .disabled(service.isInstallingLayer)

                    Button(l10n.t("导入本地", "Import")) {
                        importLayer(kind: ManagedLayerKind.d3dmetal.rawValue)
                    }
                    .controlSize(.small)
                    .disabled(service.isInstallingLayer)
                }

                if !service.d3dMetalReleases.isEmpty {
                    Divider()
                    ForEach(service.d3dMetalReleases.prefix(4)) { release in
                        HStack {
                            Text("\(release.tagName) · \(release.name)")
                                .font(.caption2.monospaced())
                                .lineLimit(1)
                            Spacer()
                            Button(l10n.t("安装", "Install")) {
                                Task { _ = await service.installManagedLayer(kind: .d3dmetal, release: release) }
                            }
                            .controlSize(.mini)
                            .disabled(service.isInstallingLayer)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func layerCardRow(
        kind: ManagedLayerKind,
        title: String,
        subtitle: String,
        releases: [GcenxRelease]
    ) -> some View {
        let layer = service.graphicsLayers.first(where: { $0.kind == kind.rawValue })
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title).font(.subheadline.weight(.semibold))
                        if let version = DoctorPresentation.formatLayerVersionBadge(
                            layer?.version,
                            zhLocale: l10n.language == .zhHans
                        ) {
                            BadgeChip(text: version, tint: .blue)
                        }
                        StatusPill(
                            label: layer?.installed == true
                                ? l10n.t("已安装", "Installed")
                                : l10n.t("未安装", "Not Installed"),
                            ok: layer?.installed == true
                        )
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(l10n.t("导入本地", "Import")) {
                    importLayer(kind: kind.rawValue)
                }
                .controlSize(.small)
                .disabled(service.isInstallingLayer)
                Button(l10n.t("获取 Releases", "Releases")) {
                    Task { await service.fetchManagedLayerReleases(kind: kind) }
                }
                .controlSize(.small)
                .disabled(service.isInstallingLayer)
                if layer?.installed == true {
                    Button(l10n.t("移除", "Remove"), role: .destructive) {
                        let count = store.items.filter {
                            $0.graphicsBackend.rawValue == kind.rawValue
                        }.count
                        if count > 0 {
                            pendingRemoveKind = kind.rawValue
                        } else {
                            Task { _ = await service.removeLayer(kind: kind.rawValue) }
                        }
                    }
                    .controlSize(.small)
                }
            }

            if !releases.isEmpty {
                Divider()
                ForEach(releases.prefix(4)) { release in
                    HStack {
                        Text("\(release.tagName) · \(release.assets.first(where: { LayerCatalog.matchesArchiveAsset(kind: kind, assetName: $0.name) })?.name ?? release.name)")
                            .font(.caption2.monospaced())
                            .lineLimit(1)
                        Spacer()
                        Button(l10n.t("安装", "Install")) {
                            Task { _ = await service.installManagedLayer(kind: kind, release: release) }
                        }
                        .controlSize(.mini)
                        .disabled(service.isInstallingLayer)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func importLayer(kind: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "gz") ?? .data,
            UTType(filenameExtension: "xz") ?? .data,
            UTType(filenameExtension: "zst") ?? .data,
            UTType(filenameExtension: "tar") ?? .data,
            .folder,
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { _ = await service.importLocalLayer(kind: kind, url: url) }
    }
}

private struct LayerDownloadProgressSection: View {
    @ObservedObject var downloadProgress: DownloadProgressStore
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        Section(l10n.t("安装进度", "Installation Progress")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(downloadProgress.layerDownloadStatusText.isEmpty
                     ? l10n.t("正在安装图形转译层…", "Installing graphics layer…")
                     : downloadProgress.layerDownloadStatusText)
                    .font(.caption)
                ProgressView(value: downloadProgress.layerDownloadProgress)
                    .progressViewStyle(.linear)
            }
        }
    }
}
