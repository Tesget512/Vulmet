import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
func promptAndExportAppShortcut(for item: LibraryItem, service: BackendService, l10n: L10n) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType.applicationBundle]
    panel.canCreateDirectories = true
    panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    let safeTitle = item.title
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: "-")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\0", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    panel.nameFieldStringValue = "\(safeTitle.isEmpty ? "Port86App" : safeTitle).app"
    panel.message = l10n.t(
        "选择 .app 快捷方式导出位置（默认桌面，双击直接拉起程序）",
        "Choose where to save the standalone macOS .app shortcut"
    )
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    Task {
        let res = await service.exportAppShortcut(for: item, destinationAppURL: dest)
        switch res {
        case .success(let appURL):
            service.appendConsole("[export .app] Created \(appURL.path)")
            NSWorkspace.shared.activateFileViewerSelecting([appURL])
        case .failure(let err):
            service.lastError = err.localizedDescription
        }
    }
}

struct GraphicsBackendPickerView: View {
    @Binding var selection: GraphicsBackend
    let runnerMode: LaunchTargetMode
    @ObservedObject var service: BackendService
    let onNavigateToLayers: () -> Void

    @EnvironmentObject var l10n: L10n

    private var resolution: BackendResolution {
        BackendCompatibility.resolve(
            containerKind: runnerMode == .crossoverBottle ? .crossover : .wine,
            requested: selection.rawValue,
            installedLayers: service.installedLayerKinds,
            d3dMetalAvailable: service.isD3DMetalAvailable
        )
    }

    private var allowedBackends: [GraphicsBackend] {
        resolution.allowed.compactMap { GraphicsBackend(rawValue: $0.rawValue) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if allowedBackends.count <= 3 {
                Picker("", selection: $selection) {
                    ForEach(allowedBackends) { b in
                        Text(b.title(l10n)).tag(b)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            } else {
                Picker("", selection: $selection) {
                    ForEach(allowedBackends) { b in
                        Text(b.title(l10n)).tag(b)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text(selection.shortDescription(l10n))
                .font(.caption2)
                .foregroundStyle(.secondary)

            if runnerMode == .crossoverBottle {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "CrossOver 容器保留瓶子自身后端；Port86 的 D3DMetal/DXVK/DXMT 覆盖仅适用于独立 Wine 容器。",
                        "CrossOver bottles keep their own backend; Port86 D3DMetal/DXVK/DXMT overlays apply only to standalone Wine containers."
                    ))
                    .font(.caption2)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
            } else if let warning = resolution.warning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.caption2)
                }
            } else if selection.requiresExternalLayer && !service.isLayerInstalled(selection) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "尚未下载安装 \(selection.title(l10n)) 转译层。",
                        "\(selection.title(l10n)) translation layer is not installed yet."
                    ))
                    .font(.caption2)
                    Spacer()
                    Button(l10n.t("前往下载安装…", "Download & Install…")) {
                        service.navigateToLayers()
                        onNavigateToLayers()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
            }
        }
        .task {
            if service.graphicsLayers.isEmpty {
                await service.refreshLayers()
            }
            normalizeSelection()
        }
        .onAppear { normalizeSelection() }
        .onChange(of: runnerMode) { _, _ in normalizeSelection() }
        .onChange(of: service.installedLayerKinds) { _, _ in normalizeSelection() }
    }

    private func normalizeSelection() {
        guard let effective = GraphicsBackend(rawValue: resolution.effective.rawValue) else { return }
        if effective != selection {
            selection = effective
        }
    }
}

