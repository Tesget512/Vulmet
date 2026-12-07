import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

private struct URLWrapper: Identifiable {
    let id = UUID()
    let url: URL?
}

struct LibraryView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n

    @State private var searchText = ""
    @State private var filter: LibraryFilter = .all
    @AppStorage("libraryViewMode") private var viewModeRaw: String = LibraryViewMode.grid.rawValue
    @State private var selectedItemID: UUID?
    @State private var showInspector = true
    @State private var showLiveLog = false
    @State private var autoScrollLog = true
    @State private var isDropTargeted = false

    @State private var installerPresentation: URLWrapper?
    @State private var folderPresentation: URLWrapper?
    @State private var editingItem: LibraryItem?
    @State private var showBatchScan = false
    @State private var showInstallSteamSheet = false
    @State private var confirmBrokenRemoval = false

    private let gridColumns = [
        GridItem(.adaptive(minimum: 248, maximum: 330), spacing: 14)
    ]

    private var viewMode: LibraryViewMode {
        get { LibraryViewMode(rawValue: viewModeRaw) ?? .grid }
        nonmutating set { viewModeRaw = newValue.rawValue }
    }

    private var selectedItem: LibraryItem? {
        if let id = selectedItemID, let match = filteredItems.first(where: { $0.id == id }) {
            return match
        }
        return filteredItems.first
    }

    private var brokenItems: [LibraryItem] {
        store.items.filter { service.itemHealthIssue($0) != nil }
    }

    private var allProducts: [LibraryItem] {
        var products = store.items
        if let steamProduct = service.steamProductItem,
           !products.contains(where: { $0.resolvedProductID == steamProduct.resolvedProductID }) {
            products.append(steamProduct)
        }
        return products
    }

    private var filteredItems: [LibraryItem] {
        allProducts.filter { item in
            switch filter {
            case .all: break
            case .app: if item.category != .app { return false }
            case .game: if item.category != .game { return false }
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return item.title.lowercased().contains(q)
                || item.exePath.lowercased().contains(q)
                || item.winePrefix.lowercased().contains(q)
                || item.selectedBottle.lowercased().contains(q)
        }
    }

    private var steamInstalled: Bool { service.steamStatus?.installed == true }
    private var visibleItemCount: Int { filteredItems.count }

    var body: some View {
        Group {
            switch service.onboardingState(libraryItemCount: store.items.count) {
            case .loading, .failed, .needsEngine, .needsContainer:
                OnboardingView(service: service)
            case .ready:
                libraryContent
            }
        }
        .onAppear {
            consumePendingURLs()
            syncSelection()
        }
        .onChange(of: service.pendingIncomingURLs) { _, _ in
            consumePendingURLs()
        }
        .onChange(of: filteredItems.map(\.id)) { _, _ in
            syncSelection()
        }
        .sheet(item: $installerPresentation) { wrap in
            InstallExecutableSheet(service: service, store: store, initialURL: wrap.url)
        }
        .sheet(item: $folderPresentation) { wrap in
            ImportFolderSheet(service: service, store: store, initialFolder: wrap.url)
        }
        .sheet(item: $editingItem) { item in
            EditLibraryItemSheet(service: service, store: store, item: item)
        }
        .sheet(isPresented: $showBatchScan) {
            BatchScanSheet(service: service, store: store)
        }
        .sheet(isPresented: $showInstallSteamSheet) {
            InstallSteamSheet(service: service)
        }
        .confirmationDialog(
            l10n.t("移除失效库条目？", "Remove Broken Library Items?"),
            isPresented: $confirmBrokenRemoval,
            titleVisibility: .visible
        ) {
            Button(l10n.t("仅移除 Port86 记录", "Remove Port86 Records Only"), role: .destructive) {
                store.deleteItems(ids: Set(brokenItems.map(\.id)))
            }
            Button(l10n.t("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(l10n.t(
                "不会删除容器、游戏文件或 Steam 数据。",
                "Containers, game files, and Steam data will not be deleted."
            ))
        }
    }

    private var libraryContent: some View {
        VStack(spacing: 0) {
            if let recovery = store.loadRecoveryWarning, !recovery.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(recovery)
                        .font(.caption)
                    Spacer()
                    Button(l10n.t("知道了", "Dismiss")) {
                        store.loadRecoveryWarning = nil
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }
            if !brokenItems.isEmpty {
                orphanedItemsBanner
                Divider()
            }
            ZStack {
                mainCanvas
                if isDropTargeted {
                    dropOverlay
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop(providers:))

            if showLiveLog {
                Divider()
                liveLogDrawer
                    .frame(height: 205)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .navigationTitle(l10n.t("游戏库", "Library"))
        .navigationSubtitle(l10n.t("共 \(visibleItemCount) 项", "\(visibleItemCount) items"))
        .searchable(
            text: $searchText,
            placement: .toolbar,
            prompt: l10n.t("搜索名称、路径或容器…", "Search title, path, or container…")
        )
        .inspector(isPresented: $showInspector) {
            LibraryInspectorView(
                service: service,
                store: store,
                item: selectedItem,
                onEdit: { editingItem = $0 },
                onShowLog: { item in
                    service.activeLogFilterID = item.id
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showLiveLog = true
                    }
                },
                onLaunch: { launchItem($0) }
            )
            .inspectorColumnWidth(min: 272, ideal: 300, max: 356)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $filter) {
                    ForEach(LibraryFilter.allCases) { itemFilter in
                        Text(itemFilter.title(l10n)).tag(itemFilter)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 216)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Picker(
                    l10n.t("视图模式", "View Mode"),
                    selection: Binding(
                        get: { viewMode },
                        set: { viewMode = $0 }
                    )
                ) {
                    Image(systemName: "square.grid.2x2")
                        .help(l10n.t("网格视图", "Grid View"))
                        .tag(LibraryViewMode.grid)
                    Image(systemName: "list.bullet")
                        .help(l10n.t("列表视图", "List View"))
                        .tag(LibraryViewMode.list)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showLiveLog.toggle()
                    }
                } label: {
                    Image(systemName: showLiveLog ? "terminal.fill" : "terminal")
                        .overlay(alignment: .topTrailing) {
                            if service.runningSessionCount > 0 {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 2, y: -2)
                            }
                        }
                }
                .keyboardShortcut("l", modifiers: .command)
                .help(showLiveLog ? l10n.t("收起运行日志 (⌘L)", "Hide Logs (⌘L)") : l10n.t("运行日志 (⌘L)", "Logs (⌘L)"))

                Button {
                    let extra = Array(Set(store.items.compactMap {
                        $0.runnerMode == .customWine && !$0.winePrefix.isEmpty ? $0.winePrefix : nil
                    }))
                    Task { await service.refreshAll(extraPrefixes: extra) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(service.isRefreshing ? 360 : 0))
                        .animation(
                            service.isRefreshing
                                ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                                : .default,
                            value: service.isRefreshing
                        )
                }
                .disabled(service.isBusy || service.isRefreshing)
                .help(l10n.t("刷新游戏库", "Refresh Library"))

                Menu {
                    Button(l10n.t("安装 .exe / .msi", "Install .exe / .msi")) {
                        installerPresentation = URLWrapper(url: nil)
                    }
                    Button(l10n.t("导入绿色文件夹", "Link Portable Folder")) {
                        folderPresentation = URLWrapper(url: nil)
                    }
                    Button(l10n.t("批量扫描导入", "Batch Scan")) {
                        showBatchScan = true
                    }
                    Divider()
                    if steamInstalled {
                        Button(l10n.t("同步 Steam 游戏", "Sync Steam Games")) {
                            Task { _ = await service.syncSteamLibrary(into: store) }
                        }
                        Button(l10n.t("打开 Steam", "Open Steam")) {
                            Task {
                                _ = await service.launchManagedSteam(
                                    language: l10n.language.steamLanguage
                                )
                            }
                        }
                    } else {
                        Button(l10n.t("安装 Steam", "Install Steam")) {
                            showInstallSteamSheet = true
                        }
                    }
                } label: {
                    Label(l10n.t("添加", "Add"), systemImage: "plus")
                }
                .disabled(service.isBusy || service.isSteamBusy)
                .help(l10n.t("添加应用或游戏", "Add App or Game"))

                Button {
                    showInspector.toggle()
                } label: {
                    Label(l10n.t("详情检视器", "Inspector"), systemImage: "sidebar.trailing")
                }
                .help(showInspector ? l10n.t("隐藏右侧详情", "Hide Inspector") : l10n.t("显示右侧详情", "Show Inspector"))
            }
        }
    }

    private func syncSelection() {
        if let current = selectedItemID, filteredItems.contains(where: { $0.id == current }) {
            return
        }
        selectedItemID = filteredItems.first?.id
    }

    private func launchItem(_ item: LibraryItem) {
        selectedItemID = item.id
        if item.isSteamProduct {
            Task {
                _ = await service.launchManagedSteam(language: l10n.language.steamLanguage)
            }
        } else {
            service.launchLibraryItem(item, store: store)
        }
    }

    private var orphanedItemsBanner: some View {
        let count = brokenItems.count
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(l10n.t(
                "检测到 \(count) 个失效库条目（目标容器或 .exe 可执行文件已缺失），建议重新定位或一键清理。",
                "\(count) broken library item(s) detected (missing prefix, bottle, or .exe)."
            ))
            .font(.caption)
            Spacer()
            Button(l10n.t("一键清理失效条目 (\(count))", "Remove Broken (\(count))"), role: .destructive) {
                confirmBrokenRemoval = true
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.10))
    }

    private func consumePendingURLs() {
        guard let url = service.pendingIncomingURLs.first else { return }
        service.pendingIncomingURLs.removeFirst()
        routeIncomingURL(url)
    }

    private func routeIncomingURL(_ url: URL) {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            folderPresentation = URLWrapper(url: url)
            return
        }
        let ext = url.pathExtension.lowercased()
        if ext == "exe" || ext == "msi" {
            installerPresentation = URLWrapper(url: url)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    var resolvedURL: URL?
                    if let u = item as? URL {
                        resolvedURL = u
                    } else if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let nsurl = item as? NSURL {
                        resolvedURL = nsurl as URL
                    }
                    if let resolvedURL {
                        DispatchQueue.main.async {
                            routeIncomingURL(resolvedURL)
                        }
                    }
                }
                break
            }
        }
        return accepted
    }

    @ViewBuilder
    private var mainCanvas: some View {
        if filteredItems.isEmpty {
            VStack(spacing: 14) {
                ContentUnavailableView(
                    store.items.isEmpty
                        ? l10n.t("将 .exe / .msi 或绿色软件文件夹拖到这里", "Drop .exe, .msi, or a Portable Folder Here")
                        : l10n.t("没有匹配的程序或游戏", "No Matching Apps or Games"),
                    systemImage: "square.grid.2x2.fill",
                    description: Text(
                        store.items.isEmpty
                        ? l10n.t(
                            "支持运行安装包并自动抓取快捷方式，或零拷贝符号链接任意免安装文件夹并智能递归查找主程序；创建容器时自动配置开源中/日文 TrueType 字库（霞鹜新晰黑），改善中/日文缺字显示。韩文需导入自定义字体或运行 winetricks cjkfonts。",
                            "Install .exe/.msi setups with automatic shortcut capture, or zero-copy symlink any portable folder with smart recursive .exe discovery and the Open-Source Chinese/Japanese TrueType Fonts (LXGW Neo XiHei Plus) to improve Chinese/Japanese glyph coverage. Korean requires importing custom fonts or running winetricks cjkfonts."
                        )
                        : l10n.t("尝试更改筛选分类或搜索关键字。", "Try changing the category filter or search query.")
                    )
                )
                if store.items.isEmpty {
                    HStack(spacing: 10) {
                        Button(l10n.t("安装 .exe / .msi", "Install .exe / .msi")) {
                            installerPresentation = URLWrapper(url: nil)
                        }
                        .buttonStyle(.borderedProminent)
                        Button(l10n.t("导入绿色文件夹", "Link Portable Folder")) {
                            folderPresentation = URLWrapper(url: nil)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                if viewMode == .grid {
                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(filteredItems) { item in
                            LibraryItemCard(
                                service: service,
                                store: store,
                                item: item,
                                isSelected: selectedItem?.id == item.id,
                                onSelect: { selectedItemID = item.id },
                                onEdit: { editingItem = item },
                                onShowLog: {
                                    service.activeLogFilterID = item.id
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        showLiveLog = true
                                    }
                                },
                                onLaunch: { launchItem(item) }
                            )
                        }
                    }
                    .padding(18)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredItems) { item in
                            LibraryItemListRow(
                                service: service,
                                store: store,
                                item: item,
                                isSelected: selectedItem?.id == item.id,
                                onSelect: { selectedItemID = item.id },
                                onEdit: { editingItem = item },
                                onShowLog: {
                                    service.activeLogFilterID = item.id
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        showLiveLog = true
                                    }
                                },
                                onLaunch: { launchItem(item) }
                            )
                        }
                    }
                    .padding(14)
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
            .foregroundStyle(Color.accentColor)
            .background(Color.accentColor.opacity(0.08))
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.accentColor)
                    Text(l10n.t("松开以接入 .exe / .msi 安装包或绿色文件夹", "Drop to Import .exe / .msi or Portable Folder"))
                        .font(.headline)
                }
            )
            .padding(14)
    }

    private var liveLogDrawer: some View {
        let selectedSession = service.activeLogFilterID.flatMap { service.appSessions[$0] }
        let displayedLog = selectedSession?.log ?? service.liveLog

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(l10n.t("实时运行与安装日志 (stdout / stderr)", "Live Launch & Installer Output"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if service.runningSessionCount > 0 {
                    ProgressView().controlSize(.mini)
                    Text(l10n.t("\(service.runningSessionCount) 个进程运行中", "\(service.runningSessionCount) running"))
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
                Spacer()
                Toggle(l10n.t("自动跟随", "Auto-Scroll"), isOn: $autoScrollLog)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                if let sel = selectedSession, sel.isRunning {
                    Button(l10n.t("停止当前应用", "Kill This App")) {
                        let target = store.items.first(where: { $0.id == sel.id })
                        Task { await service.forceStopLibraryItem(target, killWineserver: false) }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.red)
                } else if service.isGameRunning {
                    Button(l10n.t("全部终止", "Kill All")) {
                        Task { await service.forceStopLibraryItem(nil, killWineserver: false) }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.red)
                }
                Button(l10n.t("复制", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(displayedLog, forType: .string)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                Button(l10n.t("清空", "Clear")) {
                    service.clearLog(for: service.activeLogFilterID)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if !service.orderedSessions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button {
                            service.activeLogFilterID = nil
                        } label: {
                            Text(l10n.t("全部日志", "All Logs"))
                                .font(.caption2.weight(service.activeLogFilterID == nil ? .bold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(service.activeLogFilterID == nil ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)

                        ForEach(service.orderedSessions) { session in
                            let isSelected = service.activeLogFilterID == session.id
                            HStack(spacing: 4) {
                                Button {
                                    service.activeLogFilterID = session.id
                                } label: {
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(session.isRunning ? Color.green : Color.secondary)
                                            .frame(width: 6, height: 6)
                                        Text(session.title)
                                            .font(.caption2.weight(isSelected ? .bold : .regular))
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)

                                if !session.isRunning {
                                    Button {
                                        service.dismissFinishedSession(session.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.vertical, 2)
            }

            if !service.detectedMissingVerbs.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .foregroundStyle(.orange)
                    Text(l10n.t(
                        "检测到缺失运行库：\(service.detectedMissingVerbs.map(\.dllName).joined(separator: ", ")) → 推荐安装 \(Array(Set(service.detectedMissingVerbs.map(\.verb))).sorted().joined(separator: ", "))",
                        "Missing DLLs detected (\(service.detectedMissingVerbs.map(\.dllName).joined(separator: ", "))) → Recommended winetricks: \(Array(Set(service.detectedMissingVerbs.map(\.verb))).sorted().joined(separator: ", "))"
                    ))
                    .font(.caption)
                    .lineLimit(2)
                    Spacer()
                    Button(l10n.t("一键用 Winetricks 自动补全", "Auto-Fix via Winetricks")) {
                        Task { await service.autoFixDetectedVerbs(for: service.lastLaunchedItem) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .disabled(service.isBusy)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.14))
            }

            if service.detectedLocaleEmulatorHint {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.blue)
                    Text(l10n.t(
                        "检测到 Locale Emulator 进程注入失败（Wine 下常见）；建议检查游戏目录配置文件关闭内置 LE，或将启动文件改为游戏本体 .exe + 配合同目录代理 DLL 覆写与原生区域设置。",
                        "Locale Emulator process injection failed (common under Wine); disable built-in LE in the game's config file, or launch the original game .exe with same-folder proxy DLL overrides and native Locale settings."
                    ))
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.blue.opacity(0.12))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(displayedLog.isEmpty ? l10n.t("暂无日志输出。", "No log output yet.") : displayedLog)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 4)
                            .textSelection(.enabled)
                        Color.clear
                            .frame(height: 1)
                            .id("liveLogBottom")
                    }
                }
                .scrollContentBackground(.hidden)
                .onChange(of: displayedLog) { _, _ in
                    if autoScrollLog {
                        proxy.scrollTo("liveLogBottom", anchor: .bottom)
                    }
                }
            }
        }
        .background(.bar)
    }

}
