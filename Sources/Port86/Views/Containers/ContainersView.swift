import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

struct ContainersView: View {
    @ObservedObject var service: BackendService
    let store: LibraryStore
    @EnvironmentObject var l10n: L10n

    @State private var selection: ContainerSelection?
    @State private var lastFontRefreshedPrefixPath: String?
    @State private var showCreatePrefix = false
    @State private var showClonePrefix = false
    @State private var showDeletePrefix = false
    @State private var showRenamePrefix = false
    @State private var showImportArchive = false
    @State private var dropTargetedPrefixPath: String?

    init(service: BackendService, store: LibraryStore) {
        self.service = service
        self.store = store
        _selection = State(initialValue: Self.initialSelection(from: service))
    }

    private static func initialSelection(from service: BackendService) -> ContainerSelection? {
        if let requested = service.requestedContainerID {
            if requested.rawValue.hasPrefix("wine:") {
                return .wine(String(requested.rawValue.dropFirst("wine:".count)))
            }
            if requested.rawValue.hasPrefix("crossover:") {
                return .crossover(String(requested.rawValue.dropFirst("crossover:".count)))
            }
        }
        if !service.selectedPrefixPath.isEmpty,
           service.prefixes.contains(where: { $0.path == service.selectedPrefixPath }) {
            return .wine(service.selectedPrefixPath)
        }
        if let prefix = service.prefixes.first {
            return .wine(prefix.path)
        }
        if let bottle = service.bottlesResponse?.bottles.first {
            return .crossover(bottle.bottle)
        }
        return nil
    }

    private var selectedPrefix: PrefixSummary? {
        guard case let .wine(path) = selection else { return nil }
        return service.prefixes.first(where: { $0.path == path })
    }

    private var selectedBottle: BottleInfo? {
        guard case let .crossover(name) = selection else { return nil }
        return service.bottlesResponse?.bottles.first(where: { $0.bottle == name })
    }

    private var activeWinePrefixPath: String? {
        if case let .wine(path) = selection {
            return path
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            HStack(spacing: 0) {
                containerList
                    .frame(width: 228)
                Divider()
                detail
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            applyRequestedContainer()
            ensureSelection()
            syncSelectionToService(selection)
        }
        .task(id: activeWinePrefixPath) {
            guard let path = activeWinePrefixPath,
                  lastFontRefreshedPrefixPath != path else {
                return
            }
            lastFontRefreshedPrefixPath = path
            await service.refreshPrefixFonts(prefixPath: path)
        }
        .onChange(of: service.prefixes.map(\.path)) { _, _ in
            ensureSelection()
        }
        .onChange(of: service.bottlesResponse?.bottles.map(\.bottle)) { _, _ in
            ensureSelection()
        }
        .onChange(of: service.selectedPrefixPath) { oldPath, path in
            guard oldPath != path,
                  !path.isEmpty,
                  service.prefixes.contains(where: { $0.path == path }) else {
                return
            }
            if oldPath.isEmpty, case .crossover = selection {
                return
            }
            let target = ContainerSelection.wine(path)
            if selection != target {
                selection = target
            }
        }
        .onChange(of: service.requestedContainerID) { _, _ in applyRequestedContainer() }
        .onChange(of: selection) { oldSelection, nextSelection in
            guard oldSelection != nextSelection else { return }
            syncSelectionToService(nextSelection)
        }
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
        .sheet(isPresented: $showRenamePrefix) {
            if let prefix = selectedPrefix {
                RenamePrefixSheet(
                    service: service,
                    store: store,
                    prefix: prefix
                )
                .environmentObject(l10n)
            }
        }
        .sheet(isPresented: $showImportArchive) {
            ImportPrefixArchiveSheet(service: service)
                .environmentObject(l10n)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text(l10n.t(
                "Wine 容器 \(service.prefixes.count) · CrossOver \(service.bottlesResponse?.bottles.count ?? 0)",
                "Wine \(service.prefixes.count) · CrossOver \(service.bottlesResponse?.bottles.count ?? 0)"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            if service.isBusy {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                lastFontRefreshedPrefixPath = nil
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
            .buttonStyle(.borderless)
            .disabled(service.isRefreshing)
            .help(l10n.t("刷新容器", "Refresh Containers"))

            Menu {
                Button {
                    promptMountExternalPrefix()
                } label: {
                    Label(l10n.t("挂载外置容器目录…", "Mount External Prefix…"), systemImage: "externaldrive.badge.plus")
                }
                Button {
                    showImportArchive = true
                } label: {
                    Label(l10n.t("从 .tar.gz 备份恢复…", "Restore from .tar.gz Backup…"), systemImage: "archivebox")
                }
            } label: {
                Label(l10n.t("导入 / 恢复", "Import / Restore"), systemImage: "square.and.arrow.down")
            }
            .controlSize(.small)
            .disabled(service.isBusy)
            .help(l10n.t("挂载外置盘容器或从 .tar.gz 归档恢复", "Mount an external prefix or restore from a .tar.gz archive"))

            Button {
                showCreatePrefix = true
            } label: {
                Label(l10n.t("新建容器", "New Container"), systemImage: "plus")
            }
            .controlSize(.small)
            .help(l10n.t("新建 Wine 容器", "New Wine Container"))
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(.bar)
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
                        let isDropTarget = dropTargetedPrefixPath == prefix.path
                        let isExternal = service.isExternalPrefix(prefix.path)
                        HStack(spacing: 9) {
                            Image(systemName: isExternal ? "externaldrive.fill" : (prefix.initialized ? "shippingbox.fill" : "shippingbox"))
                                .foregroundStyle(prefix.initialized ? Color.accentColor : Color.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(prefix.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(isExternal
                                     ? l10n.t("外置挂载 · \(prefix.resolvedWinver.rawValue)", "External · \(prefix.resolvedWinver.rawValue)")
                                     : "\(prefix.resolvedWinver.rawValue) · DPI \(prefix.dpi)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                        .padding(.horizontal, isDropTarget ? 4 : 0)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isDropTarget ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(isDropTarget ? Color.accentColor : Color.clear, lineWidth: 1.5)
                        )
                        .onDrop(
                            of: [.fileURL],
                            isTargeted: Binding(
                                get: { dropTargetedPrefixPath == prefix.path },
                                set: { targeted in
                                    if targeted {
                                        dropTargetedPrefixPath = prefix.path
                                    } else if dropTargetedPrefixPath == prefix.path {
                                        dropTargetedPrefixPath = nil
                                    }
                                }
                            ),
                            perform: { providers in
                                handleContainerFileDrop(providers: providers, prefixPath: prefix.path)
                            }
                        )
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
    }

    @ViewBuilder
    private var detail: some View {
        if let prefix = selectedPrefix {
            WineContainerDetailView(
                service: service,
                store: store,
                prefix: prefix,
                onRequestClone: { showClonePrefix = true },
                onRequestRename: { showRenamePrefix = true },
                onRequestDelete: { showDeletePrefix = true }
            )
        } else if let bottle = selectedBottle {
            CrossOverContainerDetailView(
                service: service,
                store: store,
                bottle: bottle
            )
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

    private func ensureSelection() {
        if isSelectionValid(selection) {
            return
        }
        let nextSelection: ContainerSelection?
        if !service.selectedPrefixPath.isEmpty,
           service.prefixes.contains(where: { $0.path == service.selectedPrefixPath }) {
            nextSelection = .wine(service.selectedPrefixPath)
        } else if let prefix = service.prefixes.first {
            nextSelection = .wine(prefix.path)
        } else if let bottle = service.bottlesResponse?.bottles.first {
            nextSelection = .crossover(bottle.bottle)
        } else {
            nextSelection = nil
        }
        if selection != nextSelection {
            selection = nextSelection
        }
    }

    private func isSelectionValid(_ candidate: ContainerSelection?) -> Bool {
        switch candidate {
        case let .wine(path):
            return service.prefixes.contains(where: { $0.path == path })
        case let .crossover(name):
            return service.bottlesResponse?.bottles.contains(where: { $0.bottle == name }) ?? false
        case nil:
            return false
        }
    }

    private func applyRequestedContainer() {
        guard let requested = service.requestedContainerID else { return }
        service.requestedContainerID = nil
        let target: ContainerSelection?
        if requested.rawValue.hasPrefix("wine:") {
            target = .wine(String(requested.rawValue.dropFirst("wine:".count)))
        } else if requested.rawValue.hasPrefix("crossover:") {
            target = .crossover(String(requested.rawValue.dropFirst("crossover:".count)))
        } else {
            target = nil
        }
        if let target, selection != target {
            selection = target
        }
    }

    private func syncSelectionToService(_ next: ContainerSelection?) {
        switch next {
        case let .wine(path):
            if service.selectedPrefixPath != path {
                service.selectedPrefixPath = path
            }
        case let .crossover(name):
            if let bottle = service.bottlesResponse?.bottles.first(where: { $0.bottle == name }),
               service.selectedBottleName != bottle.bottle {
                service.selectBottle(bottle)
            }
        case nil:
            break
        }
    }

    private func promptMountExternalPrefix() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = l10n.t("挂载容器", "Mount")
        panel.message = l10n.t(
            "选择外置盘或外部路径下已有的合法 Wine Prefix 目录（包含 drive_c 或 system.reg）",
            "Choose an existing Wine Prefix folder (containing drive_c or system.reg) to mount without copying"
        )
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            _ = await service.mountExternalPrefix(at: url)
        }
    }

    private func handleContainerFileDrop(providers: [NSItemProvider], prefixPath: String) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let u = item as? URL {
                        url = u
                    } else if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let nsurl = item as? NSURL {
                        url = nsurl as URL
                    } else {
                        url = nil
                    }
                    guard let url, WindowsExecutableKind.classify(path: url.path) != nil else { return }
                    DispatchQueue.main.async {
                        selection = .wine(prefixPath)
                        service.routeIncomingURL(url, preselectedPrefixPath: prefixPath)
                    }
                }
                return true
            }
        }
        return false
    }
}
