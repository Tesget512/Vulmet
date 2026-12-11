import AppKit
import VulmetKit
import SwiftUI

/// Offline Winetricks verb catalog browser and batch installer scoped to a single Wine prefix.
///
/// Parses the bundled `Resources/tools/winetricks` script off the main thread and highlights
/// verbs that overlap with Vulmet's native silent installers (e.g. `vcrun2022`).
struct WinetricksBrowserSheet: View {
    @ObservedObject var service: BackendService
    let prefix: PrefixSummary

    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var allEntries: [WinetricksScriptEntry] = []
    @State private var isLoadingCatalog = true
    @State private var catalogLoadError: String?
    @State private var resolvedScriptPath: String?
    @State private var hasNativeVC2022 = false

    @State private var selectedCategory: WinetricksScriptCategory = .all
    @State private var searchText = ""
    @State private var selectedOnly = false
    @State private var hideInstalled = false
    @State private var selectedVerbs: Set<String> = []
    @State private var forceReinstall = false

    @State private var isRunningInstall = false
    @State private var activeInstallOpID: UUID?
    @State private var installLog = ""
    @State private var showLogPanel = true
    @State private var autoScrollLog = true
    @State private var lastInstallResult: Bool?

    private var currentPrefix: PrefixSummary {
        service.prefixes.first(where: { $0.path == prefix.path }) ?? prefix
    }

    private var installedSet: Set<String> {
        WinetricksCatalog.installedSet(from: currentPrefix.winetricksApplied)
    }

    private var isChinese: Bool {
        l10n.language == .zhHans
    }

    private var categoryCounts: [WinetricksScriptCategory: Int] {
        var counts: [WinetricksScriptCategory: Int] = [.all: allEntries.count]
        for entry in allEntries {
            counts[entry.category, default: 0] += 1
        }
        return counts
    }

    private var filteredEntries: [WinetricksScriptEntry] {
        let base = WinetricksScriptCatalogParser.filter(
            entries: allEntries,
            category: selectedCategory,
            query: searchText
        )
        let installed = installedSet
        return base.filter { entry in
            if selectedOnly && !selectedVerbs.contains(entry.verb) {
                return false
            }
            if hideInstalled && installed.contains(entry.verb.lowercased()) {
                return false
            }
            return true
        }
    }

    private var orderedSelectedVerbs: [String] {
        let order = allEntries.map(\.verb)
        let selected = selectedVerbs
        var result = order.filter { selected.contains($0) }
        let orderSet = Set(order)
        result.append(contentsOf: selected.filter { !orderSet.contains($0) }.sorted())
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            filterToolbar
            Divider()
            catalogContent
            Divider()
            queueActionBar
            if showLogPanel {
                Divider()
                logPanel
            }
        }
        .frame(minWidth: 780, idealWidth: 920, minHeight: 560, idealHeight: 680)
        .accessibilityIdentifier("winetricks-browser-sheet")
        .task(id: prefix.path) {
            await loadOfflineCatalog()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(l10n.t("Winetricks 组件浏览器", "Winetricks Catalog Browser"))
                        .font(.headline)
                    BadgeChip(text: currentPrefix.name, tint: .secondary)
                    if !allEntries.isEmpty {
                        BadgeChip(
                            text: l10n.t("\(allEntries.count) 项离线目录", "\(allEntries.count) offline verbs"),
                            tint: .teal
                        )
                    }
                    if hasNativeVC2022 || installedSet.contains("vcrun2022") {
                        BadgeChip(
                            text: l10n.t("已具备原生 VC++ 2022", "Native VC++ 2022 Ready"),
                            tint: .green
                        )
                    }
                }
                Text(l10n.t(
                    "离线解析内置 Winetricks 完整目录，支持按需挑选冷门 DLL、字体、应用与 Wine 调优项；执行时沿用当前系统代理与原生加速策略。",
                    "Offline index parsed from bundled Winetricks script. Browse and install any long-tail DLL, font, app, or Wine setting using your active proxy and native runtime acceleration."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(l10n.t("关闭", "Close")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(isRunningInstall)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var filterToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $selectedCategory) {
                ForEach(WinetricksScriptCategory.allCases) { category in
                    let count = categoryCounts[category] ?? 0
                    let label = l10n.t(category.zhTitle, category.enTitle)
                    Text(count > 0 ? "\(label) (\(count))" : label)
                        .tag(category)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    TextField(
                        l10n.t("搜索 verb 名称、英文说明或厂商（例如 corefonts, dotnet48, fontsmooth）…", "Search verb, description, or publisher (e.g. corefonts, dotnet48, fontsmooth)…"),
                        text: $searchText
                    )
                    .textFieldStyle(.plain)
                    .font(.callout)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )

                Toggle(l10n.t("仅看已勾选", "Selected Only"), isOn: $selectedOnly)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)

                Toggle(l10n.t("隐藏已安装", "Hide Installed"), isOn: $hideInstalled)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)

                Text(l10n.t("匹配 \(filteredEntries.count) 项", "\(filteredEntries.count) shown"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 68, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var catalogContent: some View {
        if isLoadingCatalog {
            VStack(spacing: 10) {
                ProgressView()
                Text(l10n.t("正在离线解析内置 Winetricks 目录…", "Parsing bundled Winetricks catalog offline…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = catalogLoadError {
            ContentUnavailableView(
                l10n.t("无法读取内置 Winetricks 脚本", "Unable to Read Bundled Winetricks Script"),
                systemImage: "exclamationmark.triangle",
                description: Text(error)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredEntries.isEmpty {
            ContentUnavailableView(
                l10n.t("没有匹配的组件条目", "No Matching Verbs"),
                systemImage: "magnifyingglass",
                description: Text(l10n.t("请尝试更换分类标签或搜索关键字。", "Try another category tab or search keyword."))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let installed = installedSet
            let queued = selectedVerbs
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(filteredEntries) { entry in
                        let isInstalled = installed.contains(entry.verb.lowercased())
                        let isChecked = queued.contains(entry.verb)
                        let isNative = NativeRuntimeInstaller.supportsNativeInstall(verb: entry.verb)
                        let hint = WinetricksScriptCatalogParser.conflictHint(
                            for: entry,
                            installedVerbs: installed,
                            selectedVerbs: queued,
                            hasNativeVC2022: hasNativeVC2022,
                            isChinese: isChinese
                        )
                        WinetricksBrowserRow(
                            entry: entry,
                            isInstalled: isInstalled,
                            isChecked: isChecked,
                            isNative: isNative,
                            conflictHint: hint,
                            isDisabled: isRunningInstall,
                            onToggle: {
                                if selectedVerbs.contains(entry.verb) {
                                    selectedVerbs.remove(entry.verb)
                                } else {
                                    selectedVerbs.insert(entry.verb)
                                }
                            }
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var queueActionBar: some View {
        let ordered = orderedSelectedVerbs
        return HStack(spacing: 10) {
            if isRunningInstall {
                ProgressView().controlSize(.small)
                let verbText = service.winetricksCurrentVerb.isEmpty
                    ? l10n.t("组件", "verbs")
                    : service.winetricksCurrentVerb
                Text(l10n.t(
                    "正在安装 \(verbText)（\(max(1, service.winetricksStepIndex))/\(max(1, service.winetricksStepTotal))）",
                    "Installing \(verbText) (\(max(1, service.winetricksStepIndex))/\(max(1, service.winetricksStepTotal)))"
                ))
                .font(.caption.weight(.medium))
                .lineLimit(1)
            } else if !ordered.isEmpty {
                Image(systemName: "checklist")
                    .foregroundStyle(Color.accentColor)
                    .font(.caption)
                Text(ordered.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let ok = lastInstallResult {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ok ? .green : .orange)
                    .font(.caption)
                Text(ok
                    ? l10n.t("队列安装已完成，可在下方日志查看详情。", "Queue finished successfully. Inspect details in the log below.")
                    : (service.lastError ?? l10n.t("安装未完成，请查看下方日志。", "Installation did not complete. Check the log below.")))
                    .font(.caption)
                    .foregroundStyle(ok ? Color.secondary : Color.orange)
                    .lineLimit(1)
            } else {
                Text(l10n.t("勾选一个或多个组件即可加入安装队列。", "Check one or more verbs to queue installation."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Toggle(l10n.t("强制重装", "Force"), isOn: $forceReinstall)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.caption)
                .disabled(isRunningInstall)
                .help(l10n.t("传递 --force 跳过已安装检查", "Pass --force to reinstall already-applied verbs"))

            Button {
                showLogPanel.toggle()
            } label: {
                Image(systemName: showLogPanel ? "terminal.fill" : "terminal")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(showLogPanel ? l10n.t("收起日志面板", "Hide Log Panel") : l10n.t("展开日志面板", "Show Log Panel"))

            if !ordered.isEmpty && !isRunningInstall {
                Button(l10n.t("清空勾选", "Clear")) {
                    selectedVerbs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if isRunningInstall {
                Button(l10n.t("取消安装", "Cancel"), role: .destructive) {
                    if let opID = activeInstallOpID {
                        service.cancelOperation(opID)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            } else {
                Button(l10n.t("安装已选 (\(ordered.count))", "Install Selected (\(ordered.count))")) {
                    startSelectedInstall(verbs: ordered)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(ordered.isEmpty || service.isBusy)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(l10n.t("Winetricks 独立执行日志", "Standalone Winetricks Execution Log"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let path = resolvedScriptPath {
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Toggle(l10n.t("自动跟随", "Auto-Scroll"), isOn: $autoScrollLog)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                Button(l10n.t("复制", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(installLog, forType: .string)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(installLog.isEmpty)
                Button(l10n.t("清空", "Clear")) {
                    installLog = ""
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(installLog.isEmpty || isRunningInstall)
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)

            ReadOnlyLogTextView(
                text: installLog,
                placeholder: l10n.t("选择组件并点击「安装已选」后，这里将实时显示执行日志与网络代理状态。", "Select verbs and click Install Selected to view live execution logs and active proxy status here."),
                autoScrollToBottom: autoScrollLog,
                fontSize: 11,
                horizontalInset: 10,
                verticalInset: 6
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 168)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    // MARK: - Offline Catalog Loading & Queued Execution

    private func loadOfflineCatalog() async {
        isLoadingCatalog = true
        catalogLoadError = nil
        let supportDir = service.vulmetSupportDir
        let targetPrefixPath = prefix.path

        let loaded = await Task.detached(priority: .userInitiated) { () -> (entries: [WinetricksScriptEntry], scriptPath: String?, hasVC2022: Bool, error: String?) in
            let hasVC = NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: targetPrefixPath)
            guard let scriptPath = WinetricksScriptCatalogParser.resolveLocalScriptPath(supportDir: supportDir) else {
                return ([], nil, hasVC, "未找到内置 Resources/tools/winetricks 脚本。")
            }
            do {
                let parsed = try WinetricksScriptCatalogParser.loadCachedCatalog(from: scriptPath)
                return (parsed, scriptPath, hasVC, nil)
            } catch {
                return ([], scriptPath, hasVC, error.localizedDescription)
            }
        }.value

        allEntries = loaded.entries
        resolvedScriptPath = loaded.scriptPath
        hasNativeVC2022 = loaded.hasVC2022
        catalogLoadError = loaded.error
        isLoadingCatalog = false
    }

    private func startSelectedInstall(verbs: [String]) {
        guard !verbs.isEmpty, !isRunningInstall else { return }
        showLogPanel = true
        isRunningInstall = true
        lastInstallResult = nil
        let header = "[Vulmet] 开始队列安装 (\(verbs.count) 项): \(verbs.joined(separator: ", "))"
        installLog = installLog.isEmpty ? header + "\n" : installLog + "\n" + header + "\n"

        let targetPath = currentPrefix.path
        let targetWineRoot = service.resolveEffectiveEngine(for: currentPrefix).resolution.wineRoot
        let force = forceReinstall

        Task {
            let ok = await service.runWinetricks(
                prefixPath: targetPath,
                wineRoot: targetWineRoot,
                preset: nil,
                verbs: verbs,
                force: force,
                onOperationID: { opID in
                    activeInstallOpID = opID
                },
                onLogLine: { line in
                    DispatchQueue.main.async {
                        installLog.append(line + "\n")
                    }
                }
            )
            isRunningInstall = false
            activeInstallOpID = nil
            lastInstallResult = ok
            hasNativeVC2022 = await Task.detached(priority: .utility) {
                NativeRuntimeInstaller.hasValidVCRun2022(prefixPath: targetPath)
            }.value
            if ok {
                selectedVerbs.removeAll()
            }
        }
    }
}

private struct WinetricksBrowserRow: View {
    let entry: WinetricksScriptEntry
    let isInstalled: Bool
    let isChecked: Bool
    let isNative: Bool
    let conflictHint: String?
    let isDisabled: Bool
    let onToggle: () -> Void

    @EnvironmentObject private var l10n: L10n

    private var descriptionText: String {
        if l10n.language == .zhHans, let zh = entry.zhTitle, !zh.isEmpty, zh != entry.title {
            return "\(zh) — \(entry.title)"
        }
        return entry.title
    }

    private var metaText: String? {
        let parts = [entry.publisher, entry.year].compactMap { val -> String? in
            guard let v = val?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return v
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .font(.callout)
                        .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)

                    Text(entry.verb)
                        .font(.callout.monospaced().weight(.semibold))
                        .foregroundStyle(.primary)

                    BadgeChip(
                        text: entry.category.rawValue,
                        tint: categoryTint
                    )

                    if isNative {
                        BadgeChip(
                            text: l10n.t("原生直装", "Native"),
                            tint: .accentColor
                        )
                    }

                    if isInstalled {
                        BadgeChip(
                            text: l10n.t("已安装", "Installed"),
                            tint: .green
                        )
                    }

                    Spacer(minLength: 6)

                    if let meta = metaText {
                        Text(meta)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                Text(descriptionText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.leading, 24)

                if let hint = conflictHint {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        Text(hint)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                    .padding(.leading, 24)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(rowBorder, lineWidth: isChecked ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private var categoryTint: Color {
        switch entry.category {
        case .dlls: return .blue
        case .fonts: return .teal
        case .settings: return .indigo
        case .apps: return .orange
        case .benchmarks: return .pink
        case .all: return .secondary
        }
    }

    private var rowBackground: Color {
        if isChecked { return Color.accentColor.opacity(0.08) }
        if conflictHint != nil { return Color.orange.opacity(0.04) }
        if isInstalled { return Color.green.opacity(0.04) }
        return Color.primary.opacity(0.025)
    }

    private var rowBorder: Color {
        if isChecked { return Color.accentColor }
        if conflictHint != nil { return Color.orange.opacity(0.32) }
        if isInstalled { return Color.green.opacity(0.30) }
        return Color.primary.opacity(0.08)
    }
}
