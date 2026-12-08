import Port86Kit
import SwiftUI

struct CrossOverContainerDetailView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let bottle: BottleInfo
    @EnvironmentObject private var l10n: L10n

    private var linkedItems: [LibraryItem] {
        store.items.filter {
            $0.runnerMode == .crossoverBottle && $0.selectedBottle == bottle.bottle
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                overviewCard
                ContainerLinkedAppsCard(
                    service: service,
                    store: store,
                    items: linkedItems
                )
                graphicsOptionsCard
                dangerZoneCard
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }

    private var overviewCard: some View {
        ContainerSectionCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: bottle.installed ? "checkmark.seal.fill" : "shippingbox")
                    .font(.title2)
                    .foregroundStyle(bottle.installed ? Color.green : Color.secondary)
                    .frame(width: 38, height: 38)
                    .background(
                        (bottle.installed ? Color.green : Color.secondary).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(bottle.bottle)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                        if let backend = bottle.cxGraphicsBackend, !backend.isEmpty {
                            BadgeChip(text: backend.uppercased(), tint: .blue)
                        }
                        if bottle.checksumOk == false {
                            BadgeChip(text: l10n.t("校验异常", "Checksum Mismatch"), tint: .red)
                        }
                    }
                    Text(bottle.bottlePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                StatusPill(
                    label: bottle.installed
                        ? l10n.t("D3DMetal-x86 已覆盖", "Overlay Active")
                        : l10n.t("原生容器", "Stock Bottle"),
                    ok: bottle.installed
                )
            }

            Divider()

            ContainerFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                Button {
                    service.revealInFinder(path: bottle.bottlePath)
                } label: {
                    Label(l10n.t("打开容器", "Open Container"), systemImage: "folder")
                }

                Button {
                    Task {
                        await service.launchPrefixTool(
                            prefixPath: nil,
                            wineRoot: nil,
                            crossoverBottle: bottle.bottle,
                            tool: "terminal"
                        )
                    }
                } label: {
                    Label(l10n.t("在终端中打开", "Open in Terminal"), systemImage: "terminal")
                }

                if let overlay = bottle.cxRoot {
                    Button {
                        service.revealInFinder(path: overlay)
                    } label: {
                        Label(l10n.t("打开叠加层", "Open Overlay"), systemImage: "square.stack.3d.up")
                    }
                }
            }
            .controlSize(.small)
        }
    }

    private var graphicsOptionsCard: some View {
        ContainerSectionCard(
            title: l10n.t("图形与补丁选项", "Graphics & Patch Options"),
            systemImage: "display"
        ) {
            SettingToggleRow(
                title: "Metal HUD",
                subtitle: "MTL_HUD_ENABLED",
                isOn: $service.editedOptions.hud
            )
            Divider()
            SettingToggleRow(
                title: "MetalFX",
                subtitle: "MULLION_ENABLE_NVEXT",
                isOn: $service.editedOptions.metalfx
            )
            Divider()
            SettingToggleRow(
                title: "DXR",
                subtitle: "MULLION_D3D12_RAYTRACING",
                isOn: $service.editedOptions.dxrEnabled
            )
            Divider()
            SettingToggleRow(
                title: "Metal Validation",
                subtitle: "MTL_DEBUG_LAYER",
                isOn: $service.editedOptions.debugMetal
            )

            Divider()

            HStack {
                Button(
                    bottle.installed
                        ? l10n.t("应用补丁与配置", "Apply Patch & Settings")
                        : l10n.t("安装 D3DMetal-x86", "Install D3DMetal-x86")
                ) {
                    Task {
                        await service.applyPatch(
                            bottleName: bottle.bottle,
                            options: service.editedOptions
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isBusy)
                Spacer()
            }
        }
    }

    private var dangerZoneCard: some View {
        ContainerSectionCard(
            title: l10n.t("危险操作", "Danger Zone"),
            subtitle: l10n.t(
                "移除此 CrossOver 容器的 D3DMetal-x86 叠加层并恢复为原生配置。",
                "Removes the D3DMetal-x86 overlay for this CrossOver bottle and restores its stock settings."
            ),
            systemImage: "exclamationmark.triangle.fill",
            isDestructive: true
        ) {
            HStack {
                Spacer()
                Button(l10n.t("恢复原生容器", "Restore Stock"), role: .destructive) {
                    Task { await service.restoreBottle(bottleName: bottle.bottle) }
                }
                .controlSize(.small)
                .disabled(service.isBusy)
            }
        }
    }
}
