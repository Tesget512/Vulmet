import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

struct ContainersView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n

    @State private var selection: ContainerSelection?
    @State private var showCreatePrefix = false
    @State private var showClonePrefix = false
    @State private var showDeletePrefix = false
    @State private var advancedExpanded = false
    @State private var selectedWinver: PrefixWinverOption = .win10
    @State private var selectedDPI = 96
    @State private var selectedFontMode: FontPolicyMode = .noto
    @State private var selectedFontSmooth: FontSmoothMode = .rgb
    @State private var selectedWinetricksCategory: WinetricksCategory = .cpp
    @State private var selectedFontScriptID: String = "sc"
    @State private var selectedVerbs = ""
    @State private var dllOverrides = ""
    @State private var newDriveLetter = "D"

    private var selectedPrefix: PrefixSummary? {
        guard case let .wine(path) = selection else { return nil }
        return service.prefixes.first(where: { $0.path == path })
    }

    private var selectedBottle: BottleInfo? {
        guard case let .crossover(name) = selection else { return nil }
        return service.bottlesResponse?.bottles.first(where: { $0.bottle == name })
    }

    var body: some View {
        HStack(spacing: 0) {
            containerList
                .frame(width: 228)
            Divider()
            detail
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(l10n.t("容器", "Containers"))
        .navigationSubtitle(l10n.t(
            "\(service.prefixes.count) 个 Wine 容器",
            "\(service.prefixes.count) Wine container(s)"
        ))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if service.isBusy {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    Task { await service.refreshAll() }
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
                .disabled(service.isRefreshing)
                .help(l10n.t("刷新容器", "Refresh Containers"))

                Button {
                    showCreatePrefix = true
                } label: {
                    Label(l10n.t("新建容器", "New Container"), systemImage: "plus")
                }
                .help(l10n.t("新建 Wine 容器", "New Wine Container"))
            }
        }
        .onAppear {
            ensureSelection()
            applyRequestedContainer()
        }
        .onChange(of: service.prefixes.map(\.path)) { _, _ in ensureSelection() }
        .onChange(of: service.bottlesResponse?.bottles.map(\.bottle)) { _, _ in ensureSelection() }
        .onChange(of: service.selectedPrefixPath) { _, path in
            guard service.prefixes.contains(where: { $0.path == path }) else {
                return
            }
            selection = .wine(path)
        }
        .onChange(of: service.requestedContainerID) { _, _ in applyRequestedContainer() }
        .onChange(of: selection) { _, _ in loadSelectedConfiguration() }
        .sheet(isPresented: $showCreatePrefix) {
            CreatePrefixSheet(service: service)
                .environmentObject(l10n)
        }
        .sheet(isPresented: $showClonePrefix) {
            if let prefix = selectedPrefix {
                ClonePrefixSheet(service: service, sourcePrefix: prefix)
                    .environmentObject(l10n)
            }
        }
        .sheet(isPresented: $showDeletePrefix) {
            if let prefix = selectedPrefix {
                DeletePrefixConfirmSheet(
                    service: service,
                    store: store,
                    prefix: prefix
                )
                .environmentObject(l10n)
            }
        }
    }

    private var containerList: some View {
        List(selection: $selection) {
            Section(l10n.t("Wine 容器", "Wine Containers")) {
                if service.prefixes.isEmpty {
                    Text(l10n.t("尚未创建 Wine 容器", "No Wine containers"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(service.prefixes) { prefix in
                        HStack(spacing: 9) {
                            Image(systemName: prefix.initialized ? "shippingbox.fill" : "shippingbox")
                                .foregroundStyle(prefix.initialized ? Color.accentColor : Color.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(prefix.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text("\(prefix.resolvedWinver.rawValue) · DPI \(prefix.dpi)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                        .tag(ContainerSelection.wine(prefix.path))
                    }
                }
            }

            Section(l10n.t("CrossOver 容器", "CrossOver Containers")) {
                let bottles = service.bottlesResponse?.bottles ?? []
                if bottles.isEmpty {
                    Text(l10n.t("未检测到 CrossOver 容器", "No CrossOver bottles"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(bottles) { bottle in
                        HStack(spacing: 9) {
                            Image(systemName: bottle.installed ? "checkmark.seal.fill" : "shippingbox")
                                .foregroundStyle(bottle.installed ? Color.green : Color.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(bottle.bottle)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(bottle.installed ? "D3DMetal-x86" : l10n.t("原生容器", "Stock Bottle"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                        .tag(ContainerSelection.crossover(bottle.bottle))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .onChange(of: selection) { _, next in
            switch next {
            case let .wine(path):
                service.selectedPrefixPath = path
                Task { await service.refreshPrefixFonts(prefixPath: path) }
            case let .crossover(name):
                if let bottle = service.bottlesResponse?.bottles.first(where: { $0.bottle == name }) {
                    service.selectBottle(bottle)
                }
            case nil:
                break
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let prefix = selectedPrefix {
            wineDetail(prefix)
        } else if let bottle = selectedBottle {
            crossOverDetail(bottle)
        } else {
            ContentUnavailableView(
                l10n.t("选择一个容器", "Select a Container"),
                systemImage: "shippingbox",
                description: Text(l10n.t(
                    "从左侧选择 Wine 容器或 CrossOver 容器。",
                    "Choose a Wine or CrossOver container from the sidebar."
                ))
            )
        }
    }

    private func wineDetail(_ prefix: PrefixSummary) -> some View {
        let linked = store.items.filter {
            $0.runnerMode == .customWine && $0.winePrefix == prefix.path
        }
        return Form {
            Section {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "shippingbox.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(prefix.name)
                            .font(.title3.weight(.semibold))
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

                if let enginePath = prefix.wineRoot, !enginePath.isEmpty {
                    LabeledContent(l10n.t("Wine 引擎", "Wine Engine")) {
                        Text(shortEngineName(enginePath))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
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

                HStack(spacing: 8) {
                    Button(l10n.t("打开 C 盘", "Open C: Drive")) {
                        service.revealInFinder(path: prefix.path + "/drive_c")
                    }
                    Button(l10n.t("在终端中打开", "Open in Terminal")) {
                        Task {
                            await service.launchPrefixTool(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                crossoverBottle: nil,
                                tool: "terminal"
                            )
                        }
                    }
                    Menu(l10n.t("Windows 工具", "Windows Tools")) {
                        Button("winecfg") { launchTool("winecfg", prefix: prefix, bottle: nil) }
                        Button("regedit") { launchTool("regedit", prefix: prefix, bottle: nil) }
                        Button("taskmgr") { launchTool("taskmgr", prefix: prefix, bottle: nil) }
                        Button("uninstaller") { launchTool("uninstaller", prefix: prefix, bottle: nil) }
                    }
                    .fixedSize()
                    Button(l10n.t("修复运行库", "Repair Runtimes")) {
                        Task {
                            _ = await service.runWinetricks(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                preset: "app",
                                verbs: []
                            )
                        }
                    }
                    Button {
                        showClonePrefix = true
                    } label: {
                        Label(l10n.t("克隆", "Clone"), systemImage: "doc.on.doc")
                    }
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
            }

            linkedItemsFormSection(linked)
            fontStatusFormSection(prefix)

            Section {
                Toggle(isOn: $advancedExpanded.animation(.easeInOut(duration: 0.18))) {
                    Label(
                        l10n.t("显示高级容器配置", "Show Advanced Container Settings"),
                        systemImage: "slider.horizontal.3"
                    )
                }
            }

            if advancedExpanded {
                wineAdvancedSections(prefix)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func wineAdvancedSections(_ prefix: PrefixSummary) -> some View {
        let installedSet = WinetricksCatalog.installedSet(from: prefix.winetricksApplied)

        Section(l10n.t("系统与显示", "System & Display")) {
            LabeledContent(l10n.t("Windows 版本", "Windows Version")) {
                HStack(spacing: 8) {
                    Picker("", selection: $selectedWinver) {
                        ForEach(PrefixWinverOption.allCases) { version in
                            Text(version.title(l10n)).tag(version)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    Button(l10n.t("应用", "Apply")) {
                        Task {
                            _ = await service.applyWinver(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                crossoverBottle: nil,
                                version: selectedWinver.rawValue
                            )
                        }
                    }
                    .controlSize(.small)
                }
            }

            LabeledContent("DPI") {
                HStack(spacing: 8) {
                    Picker("", selection: $selectedDPI) {
                        Text("96").tag(96)
                        Text("120").tag(120)
                        Text("144").tag(144)
                        Text("192").tag(192)
                    }
                    .labelsHidden()
                    .frame(width: 100)
                    Button(l10n.t("应用", "Apply")) {
                        Task {
                            _ = await service.applyDPI(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                crossoverBottle: nil,
                                dpi: selectedDPI
                            )
                        }
                    }
                    .controlSize(.small)
                }
            }

            Toggle(
                l10n.t("Retina 高清模式（写入 RetinaMode=Y 并同步 LogPixels）", "Retina HiDPI Mode (writes RetinaMode=Y & syncs LogPixels)"),
                isOn: Binding(
                    get: { prefix.retinaMode },
                    set: { enabled in
                        Task {
                            _ = await service.applyRetinaMode(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                crossoverBottle: nil,
                                enabled: enabled
                            )
                        }
                    }
                )
            )

            LabeledContent("AccelVK (RADV)") {
                HStack(spacing: 8) {
                    StatusPill(
                        label: prefix.accelvkDeployed
                            ? l10n.t("已部署 \(prefix.accelvkVersion ?? "")", "Deployed \(prefix.accelvkVersion ?? "")").trimmingCharacters(in: .whitespaces)
                            : l10n.t("未部署", "Not Deployed"),
                        ok: prefix.accelvkDeployed
                    )
                    Button(prefix.accelvkDeployed
                           ? l10n.t("重新部署 AccelVK", "Redeploy AccelVK")
                           : l10n.t("部署 AccelVK", "Deploy AccelVK")) {
                        Task { _ = await service.deployAccelVKToPrefix(prefixPath: prefix.path) }
                    }
                    .controlSize(.small)
                    .disabled(service.isBusy)
                }
            }

            if FileManager.default.fileExists(atPath: URL(fileURLWithPath: prefix.path).appendingPathComponent("drive_c/Program Files (x86)/Steam/steam.exe").path) {
                LabeledContent(l10n.t("Steam 网络 / hosts", "Steam Network / hosts")) {
                    HStack(spacing: 8) {
                        if service.steamHostsStatus.detected {
                            StatusPill(
                                label: service.steamHostsStatus.markerHint
                                    ?? l10n.t("已检测 302 反代 (\(service.steamHostsStatus.matchedCount))", "Loopback Proxy (\(service.steamHostsStatus.matchedCount))"),
                                ok: true
                            )
                        }
                        Button(l10n.t("重启 Steam（应用网络/hosts）", "Restart Steam (Apply Network/hosts)")) {
                            Task { await service.restartSteamForNetworkChange(prefixPath: prefix.path, store: store) }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }

        Section(l10n.t("盘符映射", "Drive Mappings")) {
            ForEach(prefix.drives) { drive in
                HStack {
                    Text("\(drive.letter):")
                        .font(.caption.monospaced().bold())
                        .frame(width: 24, alignment: .leading)
                    Text(drive.resolved.isEmpty ? drive.target : drive.resolved)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if !drive.protected {
                        Button(role: .destructive) {
                            Task {
                                _ = await service.managePrefixDrives(
                                    prefixPath: prefix.path,
                                    removeLetter: drive.letter
                                )
                            }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Button {
                addDriveMapping(for: prefix)
            } label: {
                Label(l10n.t("添加盘符映射…", "Add Drive Mapping…"), systemImage: "plus")
            }
            .controlSize(.small)
        }

        Section(l10n.t("运行库与组件 (Winetricks)", "Runtimes & Components (Winetricks)")) {
            Picker("", selection: $selectedWinetricksCategory) {
                ForEach(WinetricksCategory.allCases) { category in
                    Label(
                        l10n.t(category.zhTitle, category.enTitle),
                        systemImage: category.symbolName
                    )
                    .tag(category)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 185), spacing: 8)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(WinetricksCatalog.items(in: selectedWinetricksCategory)) { item in
                    let installed = installedSet.contains(item.verb.lowercased())
                    Button {
                        Task {
                            _ = await service.runWinetricks(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                preset: nil,
                                verbs: [item.verb]
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Image(systemName: installed ? "checkmark.circle.fill" : "circle")
                                Text(item.title)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(item.verb)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(l10n.t(item.zhSummary, item.enSummary))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .tint(installed ? .green : .secondary)
                }
            }
            .controlSize(.small)

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.t("场景一键预设", "One-Click Scene Presets"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(WinetricksCatalog.presets) { preset in
                            Button {
                                Task {
                                    _ = await service.runWinetricks(
                                        prefixPath: prefix.path,
                                        wineRoot: prefix.wineRoot,
                                        preset: preset.id,
                                        verbs: []
                                    )
                                }
                            } label: {
                                Text(l10n.t(preset.zhTitle, preset.enTitle))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(l10n.t(preset.zhSummary, preset.enSummary))
                        }
                    }
                }
            }

            DisclosureGroup(l10n.t("手动 Winetricks verbs", "Manual Winetricks Verbs")) {
                HStack {
                    TextField(
                        l10n.t("逗号分隔的 verbs", "Comma-separated verbs"),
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
                                wineRoot: prefix.wineRoot,
                                preset: nil,
                                verbs: verbs
                            )
                        }
                    }
                    .controlSize(.small)
                    .disabled(selectedVerbs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 4)
            }
            .font(.caption)
        }

        Section(l10n.t("DLL 覆写", "DLL Overrides")) {
            HStack {
                TextField("d3dcompiler_47=n,b; winmm=native,builtin", text: $dllOverrides)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                Button(l10n.t("应用", "Apply")) {
                    Task {
                        _ = await service.applyPrefixDLLOverrides(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot,
                            specifications: dllOverrides
                        )
                    }
                }
                .controlSize(.small)
                .disabled(dllOverrides.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

        Section(l10n.t("维护与危险操作", "Maintenance")) {
            HStack {
                Button(l10n.t("Kill Wineserver", "Kill Wineserver"), role: .destructive) {
                    Task {
                        await service.launchPrefixTool(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot,
                            crossoverBottle: nil,
                            tool: "kill"
                        )
                    }
                }
                Spacer()
                Button(l10n.t("删除容器", "Delete Container"), role: .destructive) {
                    showDeletePrefix = true
                }
            }
            .controlSize(.small)
        }
    }

    private func crossOverDetail(_ bottle: BottleInfo) -> some View {
        let linked = store.items.filter {
            $0.runnerMode == .crossoverBottle && $0.selectedBottle == bottle.bottle
        }
        return Form {
            Section {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: bottle.installed ? "checkmark.seal.fill" : "shippingbox")
                        .font(.title2)
                        .foregroundStyle(bottle.installed ? Color.green : Color.secondary)
                        .frame(width: 36, height: 36)
                        .background((bottle.installed ? Color.green : Color.secondary).opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bottle.bottle)
                            .font(.title3.weight(.semibold))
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

                HStack(spacing: 8) {
                    if let backend = bottle.cxGraphicsBackend, !backend.isEmpty {
                        BadgeChip(text: backend.uppercased(), tint: .blue)
                    }
                    if bottle.checksumOk == false {
                        BadgeChip(text: l10n.t("校验异常", "Checksum Mismatch"), tint: .red)
                    }
                    Button(l10n.t("打开容器", "Open Container")) {
                        service.revealInFinder(path: bottle.bottlePath)
                    }
                    Button(l10n.t("在终端中打开", "Open in Terminal")) {
                        Task {
                            await service.launchPrefixTool(
                                prefixPath: nil,
                                wineRoot: nil,
                                crossoverBottle: bottle.bottle,
                                tool: "terminal"
                            )
                        }
                    }
                    if let overlay = bottle.cxRoot {
                        Button(l10n.t("打开叠加层", "Open Overlay")) {
                            service.revealInFinder(path: overlay)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
            }

            linkedItemsFormSection(linked)

            Section(l10n.t("图形与补丁选项", "Graphics & Patch Options")) {
                SettingToggleRow(
                    title: "Metal HUD",
                    subtitle: "MTL_HUD_ENABLED",
                    isOn: $service.editedOptions.hud
                )
                SettingToggleRow(
                    title: "MetalFX",
                    subtitle: "MULLION_ENABLE_NVEXT",
                    isOn: $service.editedOptions.metalfx
                )
                SettingToggleRow(
                    title: "DXR",
                    subtitle: "MULLION_D3D12_RAYTRACING",
                    isOn: $service.editedOptions.dxrEnabled
                )
                SettingToggleRow(
                    title: "Metal Validation",
                    subtitle: "MTL_DEBUG_LAYER",
                    isOn: $service.editedOptions.debugMetal
                )
            }

            Section {
                HStack {
                    Button(bottle.installed
                           ? l10n.t("应用补丁与配置", "Apply Patch & Settings")
                           : l10n.t("安装 D3DMetal-x86", "Install D3DMetal-x86")) {
                        Task {
                            await service.applyPatch(
                                bottleName: bottle.bottle,
                                options: service.editedOptions
                            )
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(service.isBusy)
                    Button(l10n.t("恢复原生容器", "Restore Stock"), role: .destructive) {
                        Task { await service.restoreBottle(bottleName: bottle.bottle) }
                    }
                    .disabled(service.isBusy)
                    Spacer()
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func linkedItemsFormSection(_ items: [LibraryItem]) -> some View {
        Section(l10n.t("关联应用 (\(items.count))", "Linked Apps (\(items.count))")) {
            if items.isEmpty {
                Text(l10n.t("此容器暂无关联应用。", "No apps use this container yet."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        LibraryItemIcon(item: item, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text(item.graphicsBackend.title(l10n))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if service.isItemRunning(item.id) {
                            Button(l10n.t("停止", "Stop"), role: .destructive) {
                                Task { await service.forceStopLibraryItem(item) }
                            }
                        } else {
                            Button(l10n.t("启动", "Launch")) {
                                service.launchLibraryItem(item, store: store)
                            }
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func fontStatusFormSection(_ prefix: PrefixSummary) -> some View {
        let custom = Set(prefix.customFonts)
        let builtin = prefix.cjkFontsFiles.filter { !custom.contains($0) }
        let inventory = ContainerFontInventory(
            mode: prefix.fontMode,
            smooth: prefix.fontSmooth,
            builtinFiles: builtin,
            customFiles: prefix.customFonts
        )
        let statusText: String
        let modeBadgeText: String
        let modeBadgeTint: Color
        let statusDotColor: Color
        let modeHint: String
        if inventory.usesGalgameCNOverride {
            statusText = l10n.t(
                "已启用汉化视觉小说强覆写（Galgame-CN）",
                "Galgame-CN Forced Font Override Enabled"
            )
            modeBadgeText = "Galgame-CN"
            modeBadgeTint = .accentColor
            statusDotColor = .green
            modeHint = l10n.t(
                "通过 HKCU\\Software\\Wine\\Fonts\\Replacements 强制将 MS Gothic / MS PGothic / MS Mincho / Meiryo / Yu Gothic / ＭＳ ゴシック 指向泛 CJK 静态字库，并启用 ,128 → ,134 映射与首顺位 FontLink。",
                "Forces MS Gothic / MS PGothic / MS Mincho / Meiryo / Yu Gothic to the pan-CJK static TrueType font via Wine Replacements, with ,128 -> ,134 charset substitutes and first-priority SystemLink."
            )
        } else if inventory.usesOpenSourceCJK {
            statusText = l10n.t(
                "已启用开源中/日文 TrueType 字库（霞鹜新晰黑）",
                "Open-Source Chinese/Japanese TrueType fonts enabled"
            )
            modeBadgeText = l10n.t("标准泛 CJK", "Standard Pan-CJK")
            modeBadgeTint = .green
            statusDotColor = .green
            modeHint = l10n.t(
                "已配置 ,128 → ,134 字符集映射并将泛 CJK 静态 TTF 置于 FontLink 首位；若容器已安装 cjkfonts 日文字体导致汉化视觉小说缺字，请切换至 Galgame-CN 强覆写。",
                "Configured ,128 -> ,134 charset substitutes with pan-CJK static TTF first in SystemLink; switch to Galgame-CN Forced Override if installed cjkfonts bypass FontSubstitutes."
            )
        } else if inventory.usesWindowsNativeFonts {
            statusText = l10n.t("Windows 原生字体模式", "Windows Native Font Mode")
            modeBadgeText = l10n.t("原生字体", "Native")
            modeBadgeTint = .secondary
            statusDotColor = .secondary
            modeHint = l10n.t(
                "已清空强制字体替换与映射；如需兼容原生日语汉化视觉小说，可一键应用 Galgame-CN 强覆写模式。",
                "Forced substitutions and replacements are cleared; apply Galgame-CN Forced Override for Chinese-translated Japanese visual novels."
            )
        } else {
            statusText = l10n.t("字体状态待确认", "Font status needs review")
            modeBadgeText = prefix.fontMode
            modeBadgeTint = .orange
            statusDotColor = .orange
            modeHint = l10n.t(
                "建议应用开源字库或汉化视觉小说强覆写（Galgame-CN）以补全字库注册与映射。",
                "Apply Open-Source CJK or Galgame-CN Forced Override to complete font registration and mappings."
            )
        }

        let activeScript = FontCatalog.scriptPacks.first(where: { $0.id == selectedFontScriptID }) ?? FontCatalog.scriptPacks[0]
        return Section(l10n.t("多语种字库（简中 / 繁中 / 日文 / 韩文）", "Multi-Language Fonts (SC / TC / JP / KR)")) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(statusText)
                            .font(.subheadline.weight(.medium))
                        BadgeChip(text: modeBadgeText, tint: modeBadgeTint)
                    }
                    Text(l10n.t(
                        "平滑：\(inventory.smooth.uppercased()) · 内置 \(inventory.builtinCount) · 自定义 \(inventory.customCount) · 33 项核心系统字体自动注册",
                        "Smoothing: \(inventory.smooth.uppercased()) · Built-in \(inventory.builtinCount) · Custom \(inventory.customCount) · 33 core system fonts registered"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(modeHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            Picker(l10n.t("语言预览", "Script Preview"), selection: $selectedFontScriptID) {
                ForEach(FontCatalog.scriptPacks) { pack in
                    Text(l10n.t(pack.zhTitle, pack.enTitle)).tag(pack.id)
                }
            }
            .pickerStyle(.segmented)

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

            Picker(l10n.t("字体平滑", "Font Smoothing"), selection: $selectedFontSmooth) {
                ForEach(FontSmoothMode.allCases) { mode in
                    Text(l10n.t(mode.labelZh, mode.labelEn)).tag(mode)
                }
            }

            Picker(l10n.t("兼容模式", "Compatibility Mode"), selection: $selectedFontMode) {
                Text(l10n.t("标准开源泛 CJK（霞鹜新晰黑）", "Standard Pan-CJK (LXGW Neo XiHei)")).tag(FontPolicyMode.noto)
                Text(l10n.t("汉化视觉小说强覆写（Galgame-CN）", "Galgame-CN Forced Override (JP → Pan-CJK)")).tag(FontPolicyMode.galgameCN)
                Text(l10n.t("Windows 原生字体（清空覆写）", "Windows Native (Clear Overrides)")).tag(FontPolicyMode.reset)
            }

            HStack(spacing: 8) {
                Button(
                    selectedFontMode == .galgameCN
                        ? l10n.t("应用 Galgame-CN 强覆写", "Apply Galgame-CN Override")
                        : (selectedFontMode == .reset
                            ? l10n.t("恢复原生字体", "Reset to Native")
                            : l10n.t("应用开源字库", "Apply Open-Source Fonts"))
                ) {
                    Task {
                        _ = await service.applyCJKFonts(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot,
                            crossoverBottle: nil,
                            mode: selectedFontMode.rawValue,
                            smooth: selectedFontSmooth.rawValue,
                            dpi: selectedDPI
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                Button(l10n.t("导入字体文件…", "Add Font File…")) {
                    importCustomFontFiles(for: prefix)
                }
                Button(l10n.t("导入 Windows 字体…", "Import Windows Fonts…")) {
                    importWindowsFonts(for: prefix)
                }
                if activeScript.id == "kr" {
                    Button(l10n.t("安装韩文字体包", "Install KR Pack")) {
                        Task {
                            _ = await service.runWinetricks(
                                prefixPath: prefix.path,
                                wineRoot: prefix.wineRoot,
                                preset: nil,
                                verbs: ["cjkfonts"]
                            )
                        }
                    }
                }
                Button(l10n.t("恢复默认", "Reset")) {
                    Task {
                        _ = await service.applyCJKFonts(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot,
                            crossoverBottle: nil,
                            mode: "reset",
                            smooth: selectedFontSmooth.rawValue
                        )
                    }
                }
                Button(l10n.t("清理冲突字库", "Clean Conflicts")) {
                    Task {
                        _ = await service.cleanConflictingFonts(
                            prefixPath: prefix.path,
                            wineRoot: prefix.wineRoot
                        )
                    }
                }
                Spacer(minLength: 0)
            }
            .controlSize(.small)

            if !prefix.cjkFontsFiles.isEmpty || !prefix.customFonts.isEmpty {
                DisclosureGroup(
                    l10n.t(
                        "查看已安装字体（\(prefix.cjkFontsFiles.count + prefix.customFonts.count)）",
                        "Installed fonts (\(prefix.cjkFontsFiles.count + prefix.customFonts.count))"
                    )
                ) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(Set(prefix.cjkFontsFiles + prefix.customFonts)).sorted(), id: \.self) { file in
                            Text(file)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
            }
        }
    }

    private func shortEngineName(_ rawPath: String) -> String {
        let url = URL(fileURLWithPath: rawPath)
        if url.lastPathComponent == "engine" {
            return url.deletingLastPathComponent().lastPathComponent
        }
        return url.lastPathComponent
    }

    private func launchTool(
        _ tool: String,
        prefix: PrefixSummary?,
        bottle: BottleInfo?
    ) {
        Task {
            await service.launchPrefixTool(
                prefixPath: prefix?.path,
                wineRoot: prefix?.wineRoot,
                crossoverBottle: bottle?.bottle,
                tool: tool
            )
        }
    }

    private var commonRuntimeVerbs: [String] {
        [
            "corefonts",
            "vcrun2022",
            "d3dcompiler_47",
            "d3dcompiler_43",
            "d3dx11_43",
            "faudio",
        ]
    }

    private func ensureSelection() {
        if selection != nil {
            let stillExists: Bool
            switch selection {
            case let .wine(path):
                stillExists = service.prefixes.contains(where: { $0.path == path })
            case let .crossover(name):
                stillExists = service.bottlesResponse?.bottles.contains(where: { $0.bottle == name }) ?? false
            case nil:
                stillExists = false
            }
            if stillExists {
                loadSelectedConfiguration()
                return
            }
        }
        if let prefix = service.prefixes.first {
            selection = .wine(prefix.path)
            service.selectedPrefixPath = prefix.path
        } else if let bottle = service.bottlesResponse?.bottles.first {
            selection = .crossover(bottle.bottle)
            service.selectBottle(bottle)
        } else {
            selection = nil
        }
        loadSelectedConfiguration()
    }

    private func applyRequestedContainer() {
        guard let requested = service.requestedContainerID else { return }
        if requested.rawValue.hasPrefix("wine:") {
            selection = .wine(String(requested.rawValue.dropFirst("wine:".count)))
        } else if requested.rawValue.hasPrefix("crossover:") {
            selection = .crossover(String(requested.rawValue.dropFirst("crossover:".count)))
        }
        service.requestedContainerID = nil
    }

    private func loadSelectedConfiguration() {
        guard let prefix = selectedPrefix else { return }
        selectedDPI = prefix.dpi
        selectedWinver = prefix.resolvedWinver
        selectedFontMode = prefix.resolvedFontMode == .windowsNative ? .reset : prefix.resolvedFontMode
        selectedFontSmooth = prefix.resolvedFontSmooth
        newDriveLetter = availableDriveLetters(for: prefix).first ?? "D"
    }

    private func availableDriveLetters(for prefix: PrefixSummary) -> [String] {
        let used = Set(prefix.drives.map { $0.letter.uppercased() })
        return (68...89)
            .compactMap { UnicodeScalar($0).map(String.init) }
            .filter { !used.contains($0) }
    }

    private func addDriveMapping(for prefix: PrefixSummary) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = l10n.t("选择要映射进容器的目录", "Choose a folder to map into the container")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            _ = await service.managePrefixDrives(
                prefixPath: prefix.path,
                setMapping: (newDriveLetter, url)
            )
        }
    }

    private func importWindowsFonts(for prefix: PrefixSummary) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = l10n.t("选择 Windows Fonts 文件夹", "Choose the Windows Fonts folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            _ = await service.importWindowsFontsDirectory(
                prefixPath: prefix.path,
                wineRoot: prefix.wineRoot,
                crossoverBottle: nil,
                directoryURL: url,
                smooth: selectedFontSmooth.rawValue
            )
        }
    }

    private func importCustomFontFiles(for prefix: PrefixSummary) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.font]
        panel.prompt = l10n.t("校验并导入", "Validate & Import")
        panel.message = l10n.t(
            "选择 .ttf / .otf / .ttc 字体文件（导入前自动校验字体文件头）",
            "Select .ttf / .otf / .ttc font files (binary header validated before import)"
        )
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        Task {
            _ = await service.addCustomFonts(
                prefixPath: prefix.path,
                crossoverBottle: nil,
                urls: panel.urls
            )
        }
    }
}
