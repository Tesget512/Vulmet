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
    @State private var containerFilterID: String = ""
    @AppStorage("libraryViewMode") private var viewModeRaw: String = LibraryViewMode.grid.rawValue
    @AppStorage("librarySortOrder") private var sortOrderRaw: String = LibrarySortOrder.favoritesFirst.rawValue
    @State private var selectedItemID: UUID?
    @State private var showInspector = true
    @State private var showLiveLog = false
    @State private var autoScrollLog = true
    @State private var isDropTargeted = false

    @State private var installerPresentation: URLWrapper?
    @State private var folderPresentation: URLWrapper?
    @State private var editingItem: LibraryItem?
    @State private var uninstallingItem: LibraryItem?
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

    private var sortOrder: LibrarySortOrder {
        get { LibrarySortOrder(rawValue: sortOrderRaw) ?? .favoritesFirst }
        nonmutating set { sortOrderRaw = newValue.rawValue }
    }

    private func selectedItem(in items: [LibraryItem]) -> LibraryItem? {
        if let id = selectedItemID, let match = items.first(where: { $0.id == id }) {
            return match
        }
        return items.first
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

    private struct ContainerFilterOption: Identifiable, Hashable {
        let id: String
        let label: String
    }

    private var containerFilterOptions: [ContainerFilterOption] {
        var seen = Set<String>()
        var options: [ContainerFilterOption] = []
        for prefix in service.prefixes {
            let cid = ContainerID.wine(prefix.path).rawValue
            if seen.insert(cid).inserted {
                options.append(ContainerFilterOption(id: cid, label: prefix.name))
            }
        }
        for item in allProducts {
            let cid = item.resolvedContainerID.rawValue
            guard !cid.isEmpty, seen.insert(cid).inserted else { continue }
            let label: String
            switch item.runnerMode {
            case .crossoverBottle:
                label = item.selectedBottle.isEmpty ? "CrossOver" : "CrossOver · \(item.selectedBottle)"
            case .customWine:
                let name = URL(fileURLWithPath: item.winePrefix).lastPathComponent
                label = name.isEmpty ? cid : name
            }
            options.append(ContainerFilterOption(id: cid, label: label))
        }
        return options
    }

    private var filteredItems: [LibraryItem] {
        let matching = allProducts.filter { item in
            switch filter {
            case .all: break
            case .app: if item.category != .app { return false }
            case .game: if item.category != .game { return false }
            }
            if !containerFilterID.isEmpty, item.resolvedContainerID.rawValue != containerFilterID {
                return false
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return item.title.lowercased().contains(q)
                || item.exePath.lowercased().contains(q)
                || item.winePrefix.lowercased().contains(q)
                || item.selectedBottle.lowercased().contains(q)
        }
        return LibrarySorter.sort(matching, by: sortOrder)
    }

    private var steamArtworkBackfillKey: String {
        store.items
            .filter { $0.isSteamGame && ($0.customCoverPath.isEmpty || $0.iconPath.isEmpty) }
            .map { "\($0.resolvedSteamAppID)|\($0.customCoverPath.isEmpty)|\($0.iconPath.isEmpty)" }
            .sorted()
            .joined(separator: ",")
    }

    private var steamInstalled: Bool { service.steamStatus?.installed == true }
    private var itemHealthRefreshKey: String {
        let itemSig = store.items.map { "\($0.id.uuidString):\($0.exePath):\($0.winePrefix):\($0.selectedBottle)" }.joined(separator: ";")
        let prefixCount = service.prefixes.count
        let bottleCount = service.bottlesResponse?.bottles.count ?? -1
        return "\(prefixCount)|\(bottleCount)|\(itemSig)"
    }

    var body: some View {
        let currentItems = filteredItems
        let currentItemIDs = currentItems.map(\.id)

        Group {
            switch service.onboardingState(libraryItemCount: store.items.count) {
            case .loading, .failed, .needsEngine, .needsContainer:
                OnboardingView(service: service)
            case .ready:
                libraryContent(items: currentItems)
            }
        }
        .onAppear {
            service.presentNextIncomingURLIfIdle()
            syncSelection(with: currentItems)
        }
        .task(id: itemHealthRefreshKey) {
            await service.refreshItemHealth(items: store.items)
        }
        .task(id: steamArtworkBackfillKey) {
            guard !steamArtworkBackfillKey.isEmpty else { return }
            let proxyURL = (await service.resolvePreferredProxyAsync()).flatMap { URL(string: $0.url) }
            await SteamArtworkService.backfillMissingArtwork(
                in: store,
                managedSteamPrefixPath: service.managedSteamPrefixURL.path,
                preferredProxyURL: proxyURL
            )
        }
        .onChange(of: service.pendingIncomingURLs) { _, _ in
            service.presentNextIncomingURLIfIdle()
        }
        .onChange(of: currentItemIDs) { _, newIDs in
            syncSelection(with: newIDs)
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
        .sheet(item: $uninstallingItem) { item in
            UninstallSoftwareSheet(service: service, store: store, item: item)
        }
        .sheet(isPresented: $showBatchScan) {
            BatchScanSheet(service: service, store: store)
        }
        .sheet(isPresented: $showInstallSteamSheet) {
            InstallSteamSheet(service: service)
        }
        .confirmationDialog(
            l10n.t("移除失效主页条目？", "Remove Broken Home Items?"),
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

    private func libraryContent(items: [LibraryItem]) -> some View {
        let currentSelected = selectedItem(in: items)

        return VStack(spacing: 0) {
            libraryHeaderBar
            Divider()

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
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ZStack {
                        mainCanvas(items: items, selectedID: currentSelected?.id)
                        if isDropTargeted {
                            dropOverlay
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop(providers:))

                    if showLiveLog {
                        Divider()
                        LiveLogDrawerView(
                            service: service,
                            store: store,
                            sessionLogStore: service.sessionLogStore,
                            allProducts: allProducts,
                            autoScrollLog: $autoScrollLog
                        )
                        .frame(height: 205)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

                if showInspector {
                    Divider()
                    LibraryInspectorView(
                        service: service,
                        store: store,
                        item: currentSelected,
                        onEdit: { editingItem = $0 },
                        onShowLog: { item in
                            service.activeLogFilterID = item.id
                            withAnimation(.easeInOut(duration: 0.18)) {
                                showLiveLog = true
                            }
                        },
                        onLaunch: { launchItem($0) },
                        onRequestUninstall: { uninstallingItem = $0 }
                    )
                    .frame(width: 300)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var libraryHeaderBar: some View {
        let containerOptions = containerFilterOptions
        return HStack(spacing: 10) {
            Picker("", selection: $filter) {
                ForEach(LibraryFilter.allCases) { itemFilter in
                    Text(itemFilter.title(l10n)).tag(itemFilter)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 196)

            Picker(
                l10n.t("容器槽位", "Container Slot"),
                selection: $containerFilterID
            ) {
                Text(l10n.t("全部容器", "All Containers")).tag("")
                ForEach(containerOptions) { option in
                    Text(option.label).tag(option.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(minWidth: 108, maxWidth: 156)
            .accessibilityIdentifier("home-container-filter")
            .help(l10n.t("按独立容器槽位筛选应用", "Filter apps by container slot"))

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(
                    l10n.t("搜索名称、路径或容器…", "Search title, path, or container…"),
                    text: $searchText
                )
                .textFieldStyle(.plain)
                .font(.caption)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(minWidth: 180, maxWidth: 260)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 1)
            )

            Spacer(minLength: 4)

            Picker(
                l10n.t("排序方式", "Sort By"),
                selection: Binding(
                    get: { sortOrder },
                    set: { sortOrder = $0 }
                )
            ) {
                ForEach(LibrarySortOrder.allCases) { order in
                    Text(l10n.t(order.labelZH, order.labelEN)).tag(order)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 112)
            .help(l10n.t("主页排序", "Sort Home"))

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
            .frame(width: 68)

            RunningSessionsToggleButton(
                sessionStatus: service.sessionLogStore.status,
                showLiveLog: $showLiveLog
            )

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
            .buttonStyle(.borderless)
            .disabled(service.isBusy || service.isRefreshing)
            .help(l10n.t("刷新主页", "Refresh Home"))

            Menu {
                Button {
                    service.presentRunCommand(preselectedPrefixPath: nil)
                } label: {
                    Label(l10n.t("运行命令…", "Run Command…"), systemImage: "play.rectangle")
                }
                Divider()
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
            .controlSize(.small)
            .disabled(service.isBusy || service.isSteamBusy)
            .help(l10n.t("添加应用或游戏", "Add App or Game"))

            Button {
                showInspector.toggle()
            } label: {
                Image(systemName: "sidebar.trailing")
            }
            .buttonStyle(.borderless)
            .help(showInspector ? l10n.t("隐藏右侧详情", "Hide Inspector") : l10n.t("显示右侧详情", "Show Inspector"))
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(.bar)
    }

    private func syncSelection(with items: [LibraryItem]) {
        syncSelection(with: items.map(\.id))
    }

    private func syncSelection(with itemIDs: [UUID]) {
        if let current = selectedItemID, itemIDs.contains(current) {
            return
        }
        let nextID = itemIDs.first
        if selectedItemID != nextID {
            selectedItemID = nextID
        }
    }

    private func launchItem(_ item: LibraryItem) {
        selectedItemID = item.id
        if item.isManagedSteamClient {
            Task {
                _ = await service.launchManagedSteam(language: l10n.language.steamLanguage)
            }
        } else {
            service.launchLibraryItem(item, store: store, steamLanguage: l10n.language.steamLanguage)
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

    private func routeIncomingURL(_ url: URL) {
        service.routeIncomingURL(url, preselectedPrefixPath: nil)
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
    private func mainCanvas(items: [LibraryItem], selectedID: UUID?) -> some View {
        if items.isEmpty {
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
                        ForEach(items) { item in
                            LibraryItemCard(
                                service: service,
                                store: store,
                                item: item,
                                isSelected: selectedID == item.id,
                                onSelect: { selectedItemID = item.id },
                                onEdit: { editingItem = item },
                                onShowLog: {
                                    service.activeLogFilterID = item.id
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        showLiveLog = true
                                    }
                                },
                                onLaunch: { launchItem(item) },
                                onRequestUninstall: { uninstallingItem = item }
                            )
                        }
                    }
                    .padding(18)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(items) { item in
                            LibraryItemListRow(
                                service: service,
                                store: store,
                                item: item,
                                isSelected: selectedID == item.id,
                                onSelect: { selectedItemID = item.id },
                                onEdit: { editingItem = item },
                                onShowLog: {
                                    service.activeLogFilterID = item.id
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        showLiveLog = true
                                    }
                                },
                                onLaunch: { launchItem(item) },
                                onRequestUninstall: { uninstallingItem = item }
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
}

private struct RunningSessionsToggleButton: View {
    @ObservedObject var sessionStatus: SessionStatusStore
    @Binding var showLiveLog: Bool
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                showLiveLog.toggle()
            }
        } label: {
            Image(systemName: showLiveLog ? "terminal.fill" : "terminal")
                .overlay(alignment: .topTrailing) {
                    if sessionStatus.runningSessionCount > 0 {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                            .offset(x: 2, y: -2)
                    }
                }
        }
        .keyboardShortcut("l", modifiers: .command)
        .help(showLiveLog ? l10n.t("收起运行日志 (⌘L)", "Hide Logs (⌘L)") : l10n.t("运行日志 (⌘L)", "Logs (⌘L)"))
    }
}

private struct LiveLogDrawerView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @ObservedObject var sessionLogStore: SessionLogStore
    let allProducts: [LibraryItem]
    @Binding var autoScrollLog: Bool
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        let selectedSession = sessionLogStore.activeLogFilterID.flatMap { sessionLogStore.appSessions[$0] }
        let displayedLog = selectedSession?.log ?? sessionLogStore.liveLog
        let activeLogItem = sessionLogStore.activeLogFilterID
            .flatMap { id in allProducts.first(where: { $0.id == id }) }
            ?? service.lastLaunchedItem
        let missingEntries = groupedMissingVerbEntries
        let orderedSessions = sessionLogStore.orderedSessions

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(l10n.t("实时运行与安装日志 (stdout / stderr)", "Live Launch & Installer Output"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if sessionLogStore.runningSessionCount > 0 {
                    ProgressView().controlSize(.mini)
                    Text(l10n.t("\(sessionLogStore.runningSessionCount) 个进程运行中", "\(sessionLogStore.runningSessionCount) running"))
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
                } else if sessionLogStore.hasRunningSessions {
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
                    service.clearLog(for: sessionLogStore.activeLogFilterID)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            if !orderedSessions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button {
                            sessionLogStore.activeLogFilterID = nil
                        } label: {
                            Text(l10n.t("全部日志", "All Logs"))
                                .font(.caption2.weight(sessionLogStore.activeLogFilterID == nil ? .bold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(sessionLogStore.activeLogFilterID == nil ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)

                        ForEach(orderedSessions) { session in
                            let isSelected = sessionLogStore.activeLogFilterID == session.id
                            HStack(spacing: 4) {
                                Button {
                                    sessionLogStore.activeLogFilterID = session.id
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

            if !missingEntries.isEmpty {
                VStack(spacing: 4) {
                    ForEach(missingEntries) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: "wrench.and.screwdriver.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text(l10n.t(
                                "检测到可能缺失 \(entry.dllLabel)（对应 \(entry.verb)）",
                                "Possibly missing \(entry.dllLabel) (maps to \(entry.verb))"
                            ))
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            Spacer(minLength: 6)
                            Button(l10n.t("立即安装 \(entry.verb)", "Install \(entry.verb) Now")) {
                                Task { await service.installDetectedVerb(entry.verb, for: activeLogItem) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            .disabled(service.isBusy)

                            Button {
                                service.dismissDetectedVerb(entry.verb)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 18, height: 18)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(l10n.t("忽略", "Dismiss"))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.14))
                    }
                }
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

            ReadOnlyLogTextView(
                text: displayedLog,
                placeholder: l10n.t("暂无日志输出。", "No log output yet."),
                autoScrollToBottom: autoScrollLog,
                fontSize: 11,
                horizontalInset: 8,
                verticalInset: 4
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.bar)
    }

    private struct MissingVerbBannerEntry: Identifiable {
        let verb: String
        let dllNames: [String]
        var id: String { verb.lowercased() }
        var dllLabel: String { dllNames.joined(separator: ", ") }
    }

    private var groupedMissingVerbEntries: [MissingVerbBannerEntry] {
        var order: [String] = []
        var byKey: [String: (verb: String, dlls: [String])] = [:]
        for suggestion in service.detectedMissingVerbs {
            let key = suggestion.verb.lowercased()
            if var existing = byKey[key] {
                if !existing.dlls.contains(suggestion.dllName) {
                    existing.dlls.append(suggestion.dllName)
                    byKey[key] = existing
                }
            } else {
                order.append(key)
                byKey[key] = (verb: suggestion.verb, dlls: [suggestion.dllName])
            }
        }
        return order.compactMap { key in
            guard let entry = byKey[key] else { return nil }
            return MissingVerbBannerEntry(verb: entry.verb, dllNames: entry.dlls)
        }
    }
}

private struct UninstallSoftwareSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let item: LibraryItem

    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var plan: SoftwareUninstallPlan?
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                LibraryItemIcon(item: item, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(l10n.t("卸载 / 删除软件", "Uninstall / Delete Software"))
                        .font(.headline)
                    Text(item.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let plan {
                    kindBadge(for: plan.kind)
                }
            }

            Divider()

            if let plan {
                planDetails(plan)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l10n.t("正在检查软件安装路径…", "Inspecting installation paths…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }

            if let errorMessage, !errorMessage.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Divider()

            actionButtons
        }
        .padding(20)
        .frame(width: 500)
        .task(id: item.id) {
            let computed = service.inspectUninstallPlan(for: item)
            plan = computed
        }
    }

    @ViewBuilder
    private func kindBadge(for kind: SoftwareUninstallKind) -> some View {
        switch kind {
        case .greenSymlink:
            BadgeChip(text: l10n.t("绿色软链", "Portable Symlink"), tint: .blue)
        case .containerInstalled:
            BadgeChip(text: l10n.t("容器内安装", "Container Installed"), tint: .teal)
        case .crossoverManaged:
            BadgeChip(text: "CrossOver", tint: .orange)
        case .externalOrUnsupported:
            BadgeChip(text: l10n.t("外部路径", "External Path"), tint: .secondary)
        }
    }

    @ViewBuilder
    private func planDetails(_ plan: SoftwareUninstallPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            pathRow(label: l10n.t("可执行文件", "Executable"), path: plan.executablePath)

            switch plan.kind {
            case let .greenSymlink(symlinkURL, resolvedSourceURL, canTrashSource, sourceRefusalReason):
                pathRow(label: l10n.t("容器软链", "Symlink"), path: symlinkURL.path)
                if let resolvedSourceURL {
                    pathRow(label: l10n.t("源目录", "Source Folder"), path: resolvedSourceURL.path)
                }
                if !canTrashSource, let reason = sourceRefusalReason {
                    safetyNote(reason)
                }
            case let .containerInstalled(appDirectoryURL, canTrashDirectory, refusalReason):
                if let appDirectoryURL {
                    pathRow(label: l10n.t("程序目录", "App Folder"), path: appDirectoryURL.path)
                }
                if !canTrashDirectory, let reason = refusalReason {
                    safetyNote(reason)
                }
            case let .crossoverManaged(bottleName):
                safetyNote(l10n.t(
                    "该项目属于 CrossOver 容器「\(bottleName.isEmpty ? "CrossOver" : bottleName)」，Port86 不会直接删除 CrossOver 容器内的文件。",
                    "This item belongs to CrossOver bottle '\(bottleName.isEmpty ? "CrossOver" : bottleName)'. Direct file deletion is disabled to avoid modifying CrossOver bottles."
                ))
            case let .externalOrUnsupported(reason):
                safetyNote(reason)
            }
        }
    }

    private func pathRow(label: String, path: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(path)
                .font(.caption2.monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func safetyNote(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "shield.lefthalf.filled")
                .foregroundStyle(.orange)
                .font(.caption)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    @ViewBuilder
    private var actionButtons: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let plan {
                switch plan.kind {
                case let .greenSymlink(_, _, canTrashSource, _):
                    HStack(spacing: 8) {
                        Button(l10n.t("取消", "Cancel")) {
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isWorking)

                        Spacer(minLength: 0)

                        Button(l10n.t("仅移除容器软链并移出主页", "Remove Symlink & Home Entry Only")) {
                            runAction {
                                await service.uninstallGreenSymlinkItem(item, trashSource: false, store: store)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isWorking)
                    }

                    HStack {
                        Spacer(minLength: 0)
                        Button(role: .destructive) {
                            runAction {
                                await service.uninstallGreenSymlinkItem(item, trashSource: true, store: store)
                            }
                        } label: {
                            Label(
                                l10n.t("同时将源目录移入废纸篓并移出主页", "Move Source Folder to Trash & Remove"),
                                systemImage: "trash"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(isWorking || !canTrashSource)
                    }

                case let .containerInstalled(_, canTrashDirectory, _):
                    HStack(spacing: 8) {
                        Button(l10n.t("取消", "Cancel")) {
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isWorking)

                        Spacer(minLength: 0)

                        Button(l10n.t("启动容器卸载程序（wine uninstaller）", "Launch Container Uninstaller (wine uninstaller)")) {
                            Task {
                                await service.launchContainerUninstaller(for: item)
                            }
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                        .disabled(isWorking)
                    }

                    HStack {
                        Spacer(minLength: 0)
                        Button(role: .destructive) {
                            runAction {
                                await service.uninstallContainerAppByTrashing(item, store: store)
                            }
                        } label: {
                            Label(
                                l10n.t("将程序目录移入废纸篓并移出主页", "Move App Folder to Trash & Remove"),
                                systemImage: "trash"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(isWorking || !canTrashDirectory)
                    }

                case .crossoverManaged, .externalOrUnsupported:
                    HStack(spacing: 8) {
                        Button(l10n.t("取消", "Cancel")) {
                            dismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isWorking)

                        Spacer(minLength: 0)

                        Button(l10n.t("仅从主页移除", "Remove from Home Only")) {
                            store.delete(id: item.id)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                    }
                }
            } else {
                HStack {
                    Spacer(minLength: 0)
                    Button(l10n.t("取消", "Cancel")) {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func runAction(_ work: @escaping () async -> Bool) {
        isWorking = true
        errorMessage = nil
        Task {
            let ok = await work()
            isWorking = false
            if ok {
                dismiss()
            } else {
                errorMessage = service.lastError ?? l10n.t("操作失败，请检查文件权限后重试。", "Operation failed. Please check file permissions and retry.")
            }
        }
    }
}
