import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

struct WineFontsCard: View {
    @ObservedObject var service: BackendService
    @ObservedObject var prefixFontsStore: PrefixFontsStore
    let prefix: PrefixSummary
    let selectedDPI: Int
    @Binding var selectedFontMode: FontPolicyMode
    @Binding var selectedFontSmooth: FontSmoothMode
    @Binding var selectedFontScriptID: String
    @Binding var installedFontsExpanded: Bool
    let onImportCustomFonts: () -> Void
    let onImportWindowsFonts: () -> Void
    @EnvironmentObject private var l10n: L10n
    @State private var hasPanCJKFont: Bool? = nil

    private var fontPresenceCheckKey: String {
        "\(prefix.path)|\(prefix.cjkFontsFiles.joined(separator: ","))|\(prefix.customFonts.joined(separator: ","))|\(prefixFontsStore.items.count)"
    }

    var body: some View {
        let custom = Set(prefix.customFonts)
        let builtin = prefix.cjkFontsFiles.filter { !custom.contains($0) }
        let inventory = ContainerFontInventory(
            mode: prefix.fontMode,
            smooth: prefix.fontSmooth,
            builtinFiles: builtin,
            customFiles: prefix.customFonts
        )
        let presentation = fontStatusPresentation(for: inventory)
        let activeScript = FontCatalog.scriptPacks.first(where: { $0.id == selectedFontScriptID })
            ?? FontCatalog.scriptPacks.first
        let allInstalledFonts = inventory.sortedAllInstalledFonts

        ContainerSectionCard(
            title: l10n.t("多语种字库（简中 / 繁中 / 日文 / 韩文）", "Multi-Language Fonts (SC / TC / JP / KR)"),
            systemImage: "textformat"
        ) {
            if hasPanCJKFont == false {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "未检测到有效的中/日文泛 CJK 字体，Windows 界面或游戏可能出现 □□ 方块乱码。",
                        "No valid Pan-CJK font detected in this container; Windows UI or games may show □□ tofu boxes."
                    ))
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(l10n.t("一键修复 CJK 字体（解决 □□ 方块）", "Repair CJK Fonts (Fix □□ Tofu)")) {
                        Task {
                            _ = await service.applyCJKFonts(
                                prefixPath: prefix.path,
                                wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                crossoverBottle: nil,
                                mode: "noto",
                                smooth: nil,
                                dpi: nil
                            )
                            let path = prefix.path
                            hasPanCJKFont = await Task.detached(priority: .utility) {
                                WineFontManager.hasPanCJKFontInstalled(prefixPath: path)
                            }.value
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.orange.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                )
            }

            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(presentation.dotColor)
                    .frame(width: 8, height: 8)
                    .padding(.top, 5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(presentation.statusText)
                            .font(.subheadline.weight(.medium))
                        BadgeChip(text: presentation.badgeText, tint: presentation.badgeTint)
                    }
                    Text(l10n.t(
                        "平滑：\(inventory.smooth.uppercased()) · 内置 \(inventory.builtinCount) · 自定义 \(inventory.customCount) · 33 项核心系统字体自动注册",
                        "Smoothing: \(inventory.smooth.uppercased()) · Built-in \(inventory.builtinCount) · Custom \(inventory.customCount) · 33 core system fonts registered"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(presentation.hint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            Picker(l10n.t("语言预览", "Script Preview"), selection: $selectedFontScriptID) {
                ForEach(FontCatalog.scriptPacks) { pack in
                    Text(l10n.t(pack.zhTitle, pack.enTitle)).tag(pack.id)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let activeScript {
                VStack(alignment: .leading, spacing: 3) {
                    Text(activeScript.sampleText)
                        .font(.callout)
                    Text(
                        l10n.t("映射 Windows 字体：", "Mapped Windows families: ")
                            + activeScript.windowsFamilies.joined(separator: ", ")
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(l10n.t("容器字库预设（4 档）", "Container Font Presets (4 Modes)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 180), spacing: 8),
                        GridItem(.flexible(minimum: 180), spacing: 8),
                    ],
                    spacing: 8
                ) {
                    FontPresetTileView(
                        isSelected: selectedFontMode == .noto,
                        title: l10n.t(FontPolicyMode.noto.presetTitleZh, FontPolicyMode.noto.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.noto.presetBadgeZh, FontPolicyMode.noto.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.noto.presetSubtitleZh, FontPolicyMode.noto.presetSubtitleEn),
                        onSelect: { selectedFontMode = .noto }
                    )
                    FontPresetTileView(
                        isSelected: selectedFontMode == .lxgw,
                        title: l10n.t(FontPolicyMode.lxgw.presetTitleZh, FontPolicyMode.lxgw.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.lxgw.presetBadgeZh, FontPolicyMode.lxgw.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.lxgw.presetSubtitleZh, FontPolicyMode.lxgw.presetSubtitleEn),
                        onSelect: { selectedFontMode = .lxgw }
                    )
                    FontPresetTileView(
                        isSelected: selectedFontMode == .galgameCN,
                        title: l10n.t(FontPolicyMode.galgameCN.presetTitleZh, FontPolicyMode.galgameCN.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.galgameCN.presetBadgeZh, FontPolicyMode.galgameCN.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.galgameCN.presetSubtitleZh, FontPolicyMode.galgameCN.presetSubtitleEn),
                        onSelect: { selectedFontMode = .galgameCN }
                    )
                    FontPresetTileView(
                        isSelected: selectedFontMode == .reset || selectedFontMode == .windowsNative,
                        title: l10n.t(FontPolicyMode.reset.presetTitleZh, FontPolicyMode.reset.presetTitleEn),
                        badge: l10n.t(FontPolicyMode.reset.presetBadgeZh, FontPolicyMode.reset.presetBadgeEn),
                        subtitle: l10n.t(FontPolicyMode.reset.presetSubtitleZh, FontPolicyMode.reset.presetSubtitleEn),
                        onSelect: { selectedFontMode = .reset }
                    )
                }
            }

            ContainerLabeledRow(l10n.t("字体平滑", "Font Smoothing")) {
                Picker("", selection: $selectedFontSmooth) {
                    ForEach(FontSmoothMode.allCases) { mode in
                        Text(l10n.t(mode.labelZh, mode.labelEn)).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 240)
            }

            ContainerFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                Button(
                    applyPresetButtonTitle
                ) {
                    Task {
                        _ = await service.applyCJKFonts(
                            prefixPath: prefix.path,
                            wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                            crossoverBottle: nil,
                            mode: selectedFontMode.rawValue,
                            smooth: selectedFontSmooth.rawValue,
                            dpi: selectedDPI
                        )
                        let path = prefix.path
                        hasPanCJKFont = await Task.detached(priority: .utility) {
                            WineFontManager.hasPanCJKFontInstalled(prefixPath: path)
                        }.value
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(service.isBusy)

                Button(l10n.t("导入字体文件…", "Add Font File…")) {
                    onImportCustomFonts()
                }
                .disabled(service.isBusy)

                Button(l10n.t("导入 Windows 字体…", "Import Windows Fonts…")) {
                    onImportWindowsFonts()
                }
                .disabled(service.isBusy)

                Button(l10n.t("恢复默认", "Reset")) {
                    Task {
                        _ = await service.applyCJKFonts(
                            prefixPath: prefix.path,
                            wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                            crossoverBottle: nil,
                            mode: "reset",
                            smooth: selectedFontSmooth.rawValue
                        )
                    }
                }
                .disabled(service.isBusy)

                Button(l10n.t("清理冲突字库", "Clean Conflicts")) {
                    Task {
                        _ = await service.cleanConflictingFonts(
                            prefixPath: prefix.path,
                            wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot
                        )
                    }
                }
                .disabled(service.isBusy)
            }
            .controlSize(.small)

            if !allInstalledFonts.isEmpty {
                Divider()
                ContainerDisclosureSection(
                    title: l10n.t(
                        "查看已安装字体（\(allInstalledFonts.count)）",
                        "Installed fonts (\(allInstalledFonts.count))"
                    ),
                    isExpanded: $installedFontsExpanded
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(allInstalledFonts, id: \.self) { file in
                            Text(file)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .task(id: fontPresenceCheckKey) {
            let path = prefix.path
            hasPanCJKFont = await Task.detached(priority: .utility) {
                WineFontManager.hasPanCJKFontInstalled(prefixPath: path)
            }.value
        }
    }

    private var applyPresetButtonTitle: String {
        l10n.t(selectedFontMode.applyButtonTitleZh, selectedFontMode.applyButtonTitleEn)
    }

    private func fontStatusPresentation(
        for inventory: ContainerFontInventory
    ) -> (statusText: String, badgeText: String, badgeTint: Color, dotColor: Color, hint: String) {
        if inventory.usesGalgameCNOverride {
            return (
                l10n.t("已启用 Galgame-CN 统一黑体", "Galgame-CN Unified Sans Enabled"),
                l10n.t(FontPolicyMode.galgameCN.shortZh, FontPolicyMode.galgameCN.shortEn),
                .accentColor,
                .green,
                l10n.t(
                    FontPolicyMode.galgameCN.presetSubtitleZh,
                    FontPolicyMode.galgameCN.presetSubtitleEn
                )
            )
        }
        if inventory.usesStandardMultiStyleCJK {
            let roles = inventory.installedRoles
            var roleTags: [String] = []
            if roles.contains(.sans) { roleTags.append(l10n.t("黑体", "Sans")) }
            if roles.contains(.serif) { roleTags.append(l10n.t("宋体", "Serif")) }
            if roles.contains(.mono) { roleTags.append(l10n.t("等宽/韩文", "Mono/KR")) }
            let roleSummary = roleTags.isEmpty
                ? l10n.t("多风格分类映射", "Categorized CJK")
                : roleTags.joined(separator: " · ")
            return (
                l10n.t("已启用全能标准 CJK 字库（\(roleSummary)）", "All-Round Standard CJK Enabled (\(roleSummary))"),
                l10n.t("全能标准 CJK", "Standard CJK"),
                .green,
                .green,
                l10n.t(
                    FontPolicyMode.noto.presetSubtitleZh,
                    FontPolicyMode.noto.presetSubtitleEn
                )
            )
        }
        if inventory.usesLXGWSingleCJK {
            return (
                l10n.t("已启用霞鹜新晰黑（轻量单字库）", "LXGW Neo XiHei Plus (Lightweight Single Font) Enabled"),
                l10n.t("霞鹜新晰黑", "LXGW Single"),
                .green,
                .green,
                l10n.t(
                    FontPolicyMode.lxgw.presetSubtitleZh,
                    FontPolicyMode.lxgw.presetSubtitleEn
                )
            )
        }
        if inventory.usesWindowsNativeFonts {
            return (
                l10n.t("Windows 原生字体模式", "Windows Native Font Mode"),
                l10n.t("原生字体", "Native"),
                .secondary,
                .secondary,
                l10n.t(
                    FontPolicyMode.reset.presetSubtitleZh,
                    FontPolicyMode.reset.presetSubtitleEn
                )
            )
        }
        return (
            l10n.t("字体状态待确认", "Font status needs review"),
            prefix.fontMode,
            .orange,
            .orange,
            l10n.t(
                "建议应用开源字库或汉化视觉小说强覆写（Galgame-CN）以补全字库注册与映射。",
                "Apply Open-Source CJK or Galgame-CN Forced Override to complete font registration and mappings."
            )
        )
    }
}

struct FontPresetTileView: View {
    let isSelected: Bool
    let title: String
    let badge: String
    let subtitle: String
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .font(.subheadline)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                BadgeChip(text: badge, tint: isSelected ? .accentColor : .secondary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .padding(9)
            .background(
                isSelected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

