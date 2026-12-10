import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Level 1: Runtimes & Components

struct WineRuntimesCard: View {
    @ObservedObject var service: BackendService
    let prefix: PrefixSummary
    @Binding var selectedCategory: WinetricksCategory
    @Binding var selectedRuntimeVerbs: Set<String>
    @Binding var selectedVerbs: String
    @Binding var manualVerbsExpanded: Bool
    @EnvironmentObject private var l10n: L10n
    @State private var showWinetricksBrowser = false

    private var isInstallingRuntimes: Bool {
        service.winetricksStepTotal > 0
            || service.activeOperation?.kind == .runtimeInstall
            || service.activeOperation?.kind == .runtimeRepair
    }

    private var orderedSelectedVerbs: [String] {
        let catalogOrder = WinetricksCatalog.quickNativeItems.map(\.verb)
        var ordered = catalogOrder.filter { selectedRuntimeVerbs.contains($0) }
        let catalogSet = Set(catalogOrder)
        let extras = selectedRuntimeVerbs.filter { !catalogSet.contains($0) }.sorted()
        ordered.append(contentsOf: extras)
        return ordered
    }

    private func selectedCount(in category: WinetricksCategory) -> Int {
        WinetricksCatalog.quickNativeItems(in: category)
            .filter { selectedRuntimeVerbs.contains($0.verb) }
            .count
    }

    private var effectiveSelectedCategory: WinetricksCategory {
        WinetricksCatalog.quickNativeCategories.contains(selectedCategory)
            ? selectedCategory
            : .cpp
    }

    var body: some View {
        let installedSet = WinetricksCatalog.installedSet(from: prefix.winetricksApplied)

        ContainerSectionCard(
            title: l10n.t("运行库与组件", "Runtimes & Components"),
            systemImage: "cube.box"
        ) {
            HStack(spacing: 8) {
                Button {
                    showWinetricksBrowser = true
                } label: {
                    Label(
                        l10n.t("打开 Winetricks 组件浏览器…", "Winetricks Browser…"),
                        systemImage: "books.vertical"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("open-winetricks-browser-button")
                .help(l10n.t("离线浏览并按需安装全部 Winetricks 冷门组件、字体与调优项", "Browse and install any long-tail Winetricks verb offline"))

                Button {
                    Task {
                        _ = await service.runWinetricks(
                            prefixPath: prefix.path,
                            wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                            preset: "app",
                            verbs: []
                        )
                    }
                } label: {
                    Label(
                        l10n.t("一键修复运行库", "Repair Runtimes"),
                        systemImage: "wrench.adjustable"
                    )
                }
                .controlSize(.small)
                .disabled(service.isBusy)
            }
        } content: {
            if isInstallingRuntimes || !selectedRuntimeVerbs.isEmpty {
                batchActionStatusBar
                Divider()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.t("场景一键预设", "One-Click Scene Presets"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ContainerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(WinetricksCatalog.presets) { preset in
                        Button {
                            Task {
                                _ = await service.runWinetricks(
                                    prefixPath: prefix.path,
                                    wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                    preset: preset.id,
                                    verbs: []
                                )
                            }
                        } label: {
                            Text(l10n.t(preset.zhTitle, preset.enTitle))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(service.isBusy)
                        .help(l10n.t(preset.zhSummary, preset.enSummary))
                    }
                }
            }

            Divider()

            Picker("", selection: Binding(
                get: { effectiveSelectedCategory },
                set: { selectedCategory = $0 }
            )) {
                ForEach(WinetricksCatalog.quickNativeCategories) { category in
                    let count = selectedCount(in: category)
                    let baseTitle = l10n.t(category.zhTitle, category.enTitle)
                    Label(
                        count > 0 ? "\(baseTitle) (\(count))" : baseTitle,
                        systemImage: category.symbolName
                    )
                    .tag(category)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(WinetricksCatalog.quickNativeItems(in: effectiveSelectedCategory)) { item in
                    WinetricksComponentTile(
                        item: item,
                        installed: installedSet.contains(item.verb.lowercased()),
                        checked: selectedRuntimeVerbs.contains(item.verb),
                        isNative: NativeRuntimeInstaller.supportsNativeInstall(verb: item.verb),
                        isDisabled: service.isBusy,
                        onToggle: {
                            if selectedRuntimeVerbs.contains(item.verb) {
                                selectedRuntimeVerbs.remove(item.verb)
                            } else {
                                selectedRuntimeVerbs.insert(item.verb)
                            }
                        }
                    )
                }
            }

            Divider()

            ContainerDisclosureSection(
                title: l10n.t("手动输入 Winetricks verbs", "Manual Winetricks Verbs"),
                isExpanded: $manualVerbsExpanded
            ) {
                HStack(spacing: 8) {
                    TextField(
                        l10n.t("逗号分隔的 verbs，例如 d3dcompiler_47, faudio", "Comma-separated verbs, e.g. d3dcompiler_47, faudio"),
                        text: $selectedVerbs
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    Button(l10n.t("安装", "Install")) {
                        let verbs = selectedVerbs
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        Task {
                            _ = await service.runWinetricks(
                                prefixPath: prefix.path,
                                wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                                preset: nil,
                                verbs: verbs
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(
                        service.isBusy
                            || selectedVerbs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
        .sheet(isPresented: $showWinetricksBrowser) {
            WinetricksBrowserSheet(service: service, prefix: prefix)
                .environmentObject(l10n)
        }
    }

    @ViewBuilder
    private var batchActionStatusBar: some View {
        if isInstallingRuntimes {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    if service.winetricksStepTotal > 0 {
                        let verb = service.winetricksCurrentVerb.isEmpty
                            ? l10n.t("运行库", "runtime")
                            : service.winetricksCurrentVerb
                        Text(l10n.t(
                            "正在安装 \(verb)（\(service.winetricksStepIndex)/\(service.winetricksStepTotal)）",
                            "Installing \(verb) (\(service.winetricksStepIndex)/\(service.winetricksStepTotal))"
                        ))
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    } else if let op = service.activeOperation {
                        Text(op.phase.isEmpty ? op.title : op.phase)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    } else {
                        Text(l10n.t("正在安装运行库…", "Installing runtimes…"))
                            .font(.caption.weight(.medium))
                    }
                    Spacer(minLength: 0)
                    if let op = service.activeOperation, !op.detail.isEmpty {
                        Text(op.detail)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let op = service.activeOperation {
                    ProgressView(value: op.progress)
                        .progressViewStyle(.linear)
                } else if service.winetricksStepTotal > 0 {
                    ProgressView(
                        value: Double(service.winetricksStepIndex),
                        total: Double(service.winetricksStepTotal)
                    )
                    .progressViewStyle(.linear)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            )
        } else if !selectedRuntimeVerbs.isEmpty {
            let ordered = orderedSelectedVerbs
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "checklist")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(ordered.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Button(l10n.t("清空选择", "Clear Selection")) {
                    selectedRuntimeVerbs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(service.isBusy)

                Button(l10n.t("安装已选 (\(ordered.count))", "Install Selected (\(ordered.count))")) {
                    Task {
                        let ok = await service.runWinetricks(
                            prefixPath: prefix.path,
                            wineRoot: service.resolveEffectiveEngine(for: prefix).resolution.wineRoot,
                            preset: nil,
                            verbs: ordered
                        )
                        if ok {
                            selectedRuntimeVerbs.removeAll()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(service.isBusy)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            )
        }
    }
}

// MARK: - Level 1: Multilingual Fonts

struct WinetricksComponentTile: View {
    let item: WinetricksVerbItem
    let installed: Bool
    let checked: Bool
    let isNative: Bool
    let isDisabled: Bool
    let onToggle: () -> Void
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.caption)
                        .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                    Text(item.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isNative {
                        BadgeChip(text: l10n.t("原生直装", "Native"), tint: .accentColor)
                    }
                    Spacer(minLength: 0)
                    if installed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                            .help(l10n.t("已安装", "Installed"))
                    }
                }
                HStack(spacing: 6) {
                    Text(l10n.t(item.zhSummary, item.enSummary))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(item.verb)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tileFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(tileStroke, lineWidth: checked ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private var tileFill: Color {
        if checked { return Color.accentColor.opacity(0.09) }
        if installed { return Color.green.opacity(0.05) }
        return Color.primary.opacity(0.03)
    }

    private var tileStroke: Color {
        if checked { return Color.accentColor }
        if installed { return Color.green.opacity(0.35) }
        return Color.primary.opacity(0.10)
    }
}

struct WineLinkedAppsSection: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let prefixPath: String

    private var linkedItems: [LibraryItem] {
        store.items.filter {
            $0.runnerMode == .customWine && $0.winePrefix == prefixPath
        }
    }

    var body: some View {
        ContainerLinkedAppsCard(
            service: service,
            store: store,
            items: linkedItems
        )
    }
}

