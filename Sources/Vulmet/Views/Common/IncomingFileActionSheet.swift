import AppKit
import VulmetKit
import SwiftUI

struct IncomingFileActionSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    let request: IncomingFileRequest

    @State private var selectedPrefixPath: String = ""
    @State private var selectedAction: IncomingFileActionKind = .temporaryRun
    @State private var arguments: String = ""
    @State private var backend: GraphicsBackend = .wineNative
    @State private var chromiumCompatMode: ChromiumCompatMode = .off
    @State private var customTitle: String = ""
    @State private var category: AppCategory = .game
    @State private var launchAfterAdd: Bool = false
    @State private var initialDefaultBackend: GraphicsBackend = .wineNative
    @State private var initialDefaultCategory: AppCategory = .game

    private var filePath: String { request.fileURL.path }
    private var fileName: String { request.fileURL.lastPathComponent }
    private var selectedPrefix: PrefixSummary? {
        service.prefixes.first(where: { $0.path == selectedPrefixPath })
    }

    private var canProceed: Bool {
        switch selectedAction {
        case .installer:
            return true
        case .temporaryRun, .addToLibrary:
            return !selectedPrefixPath.isEmpty && !service.detectedWineEngines.isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    fileSummaryCard
                    containerPickerCard
                    actionSelectionCard
                    actionDetailCard
                }
                .padding(16)
            }
            .scrollContentBackground(.hidden)
            Divider()
            footer
        }
        .frame(width: 580, height: 540)
        .onAppear {
            initializeState()
        }
        .task(id: request.fileURL) {
            let fileURL = request.fileURL
            let inspection = await Task.detached(priority: .userInitiated) {
                ChromiumCompatibility.detectElectronOrChromium(forExecutable: fileURL)
            }.value
            guard !Task.isCancelled else { return }
            if inspection.detected {
                chromiumCompatMode = inspection.recommendedMode
                if backend == initialDefaultBackend {
                    backend = service.recommendedDefaultBackend(isElectron: true)
                }
                if category == initialDefaultCategory {
                    category = .app
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label(
                l10n.t("使用 Vulmet 打开 Windows 文件", "Open Windows File with Vulmet"),
                systemImage: "arrow.up.forward.app.fill"
            )
            .font(.headline)
            Spacer()
            Button(l10n.t("关闭", "Close")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(14)
        .background(.bar)
    }

    private var fileSummaryCard: some View {
        HStack(spacing: 12) {
            Image(systemName: request.kind == .msi ? "shippingbox.fill" : "terminal.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, height: 38)
                .background(
                    Color.accentColor.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(request.kind.badgeText)
                        .font(.caption2.monospaced().weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                }
                Text(filePath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var containerPickerCard: some View {
        GroupBox(l10n.t("1. 选择目标容器", "1. Select Target Container")) {
            VStack(alignment: .leading, spacing: 6) {
                if service.prefixes.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(l10n.t(
                            "尚无可用 Wine 容器；可选择「走安装器流程」在向导内新建容器。",
                            "No Wine container yet; choose 'Run Installer' to create one in the wizard."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } else {
                    Picker(l10n.t("Wine 容器：", "Container:"), selection: $selectedPrefixPath) {
                        ForEach(service.prefixes) { prefix in
                            Text("\(prefix.name) (\(prefix.resolvedWinver.rawValue))").tag(prefix.path)
                        }
                    }
                    if let selectedPrefix {
                        Text(selectedPrefix.path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .padding(6)
        }
    }

    private var actionSelectionCard: some View {
        GroupBox(l10n.t("2. 选择执行方式", "2. Choose Action")) {
            VStack(spacing: 8) {
                actionRow(
                    kind: .temporaryRun,
                    icon: "play.circle.fill",
                    title: l10n.t("临时运行", "Run Once (Temporary)"),
                    subtitle: l10n.t(
                        "直接使用所选容器运行该文件，完整支持 Mod 代理探测，不添加到主页。",
                        "Launch directly in the selected container without adding an entry to Home."
                    )
                )
                actionRow(
                    kind: .installer,
                    icon: "arrow.down.app.fill",
                    title: l10n.t("走安装器流程", "Run Installer Wizard"),
                    subtitle: l10n.t(
                        "打开安装向导运行安装包，完成后自动扫描新增快捷方式并加入主页。",
                        "Run inside the installer wizard and capture new shortcuts into Home."
                    )
                )
                actionRow(
                    kind: .addToLibrary,
                    icon: "plus.square.on.square",
                    title: l10n.t("添加到主页", "Add to Home"),
                    subtitle: l10n.t(
                        "直接将此程序登记到主页，适合免安装绿色程序或便携工具。",
                        "Register this executable directly in Home for portable apps or games."
                    )
                )
            }
            .padding(6)
        }
    }

    private func actionRow(
        kind: IncomingFileActionKind,
        icon: String,
        title: String,
        subtitle: String
    ) -> some View {
        let isSelected = selectedAction == kind
        return Button {
            selectedAction = kind
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .padding(.top, 2)
                Image(systemName: icon)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 18)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if kind == request.recommendedAction {
                            Text(l10n.t("推荐", "Recommended"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.09) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var actionDetailCard: some View {
        switch selectedAction {
        case .temporaryRun:
            GroupBox(l10n.t("运行选项（可选）", "Run Options (Optional)")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(l10n.t("启动参数：", "Arguments:"))
                            .font(.caption)
                            .frame(width: 72, alignment: .leading)
                        TextField(l10n.t("可选参数，例如 -windowed", "Optional arguments"), text: $arguments)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                    }
                    GraphicsBackendPickerView(
                        selection: $backend,
                        service: service,
                        onNavigateToLayers: { dismiss() }
                    )
                }
                .padding(6)
            }
        case .installer:
            EmptyView()
        case .addToLibrary:
            GroupBox(l10n.t("主页设置", "Home Settings")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(l10n.t("显示名称：", "Title:"))
                            .font(.caption)
                            .frame(width: 72, alignment: .leading)
                        TextField(WineCommandInvocation.defaultTitle(forPath: filePath), text: $customTitle)
                            .textFieldStyle(.roundedBorder)
                        Picker("", selection: $category) {
                            ForEach(AppCategory.allCases) { cat in
                                Text(cat.title(l10n)).tag(cat)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 150)
                    }
                    GraphicsBackendPickerView(
                        selection: $backend,
                        service: service,
                        onNavigateToLayers: { dismiss() }
                    )
                    Toggle(l10n.t("添加到主页后立即启动", "Launch immediately after adding"), isOn: $launchAfterAdd)
                        .font(.caption)
                }
                .padding(6)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button(l10n.t("高级命令选项…", "More Options…")) {
                let fileURL = request.fileURL
                let prefix = selectedPrefixPath.isEmpty ? nil : selectedPrefixPath
                dismiss()
                DispatchQueue.main.async {
                    service.presentRunCommand(initialFileURL: fileURL, preselectedPrefixPath: prefix)
                }
            }
            .controlSize(.small)

            Spacer()

            Button(l10n.t("取消", "Cancel")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button {
                performSelectedAction()
            } label: {
                Text(primaryButtonTitle)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canProceed)
        }
        .padding(14)
        .background(.bar)
    }

    private var primaryButtonTitle: String {
        switch selectedAction {
        case .temporaryRun:
            return l10n.t("立即临时运行", "Run Now")
        case .installer:
            return l10n.t("打开安装向导…", "Open Installer…")
        case .addToLibrary:
            return launchAfterAdd
                ? l10n.t("添加并启动", "Add & Launch")
                : l10n.t("添加到主页", "Add to Home")
        }
    }

    private func initializeState() {
        selectedAction = request.recommendedAction
        customTitle = WineCommandInvocation.defaultTitle(forPath: filePath)

        if let pre = request.preselectedPrefixPath,
           service.prefixes.contains(where: { $0.path == pre }) {
            selectedPrefixPath = pre
        } else if !service.selectedPrefixPath.isEmpty,
                  service.prefixes.contains(where: { $0.path == service.selectedPrefixPath }) {
            selectedPrefixPath = service.selectedPrefixPath
        } else {
            selectedPrefixPath = service.prefixes.first?.path ?? ""
        }

        if service.prefixes.isEmpty {
            selectedAction = .installer
        }

        chromiumCompatMode = .off
        let defaultBackend: GraphicsBackend = (request.kind == .msi || request.kind == .bat || request.kind == .cmd)
            ? .wineNative
            : service.recommendedDefaultBackend(isElectron: false)
        let defaultCategory: AppCategory = request.kind == .exe ? .game : .app
        backend = defaultBackend
        category = defaultCategory
        initialDefaultBackend = defaultBackend
        initialDefaultCategory = defaultCategory
    }

    private func performSelectedAction() {
        switch selectedAction {
        case .temporaryRun:
            let itemID = UUID()
            let item = LibraryItem(
                id: itemID,
                title: "\(WineCommandInvocation.defaultTitle(forPath: filePath)) (临时)",
                provider: .manual,
                productID: "temp-run:\(itemID.uuidString)",
                productKind: .application,
                containerID: ContainerID.wine(selectedPrefixPath).rawValue,
                category: .app,
                exePath: filePath,
                workingDir: WineCommandInvocation.defaultWorkingDirectory(forPath: filePath),
                arguments: arguments.trimmingCharacters(in: .whitespacesAndNewlines),
                wineRoot: "",
                winePrefix: selectedPrefixPath,
                graphicsBackend: backend,
                chromiumCompatMode: chromiumCompatMode
            )
            let resolution = service.backendResolution(for: item)
            let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? item.graphicsBackend
            service.launchDirectWineItem(item, store: nil, effectiveBackend: effectiveBackend)
            dismiss()

        case .installer:
            let url = request.fileURL
            let prefix = selectedPrefixPath.isEmpty ? nil : selectedPrefixPath
            dismiss()
            DispatchQueue.main.async {
                service.presentInstallExecutable(initialURL: url, preselectedPrefixPath: prefix)
            }

        case .addToLibrary:
            let resolvedTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? WineCommandInvocation.defaultTitle(forPath: filePath)
                : customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let itemID = UUID()
            let item = LibraryItem(
                id: itemID,
                title: resolvedTitle,
                provider: .manual,
                productKind: category == .game ? .game : .application,
                containerID: ContainerID.wine(selectedPrefixPath).rawValue,
                category: category,
                exePath: filePath,
                workingDir: WineCommandInvocation.defaultWorkingDirectory(forPath: filePath),
                wineRoot: "",
                winePrefix: selectedPrefixPath,
                graphicsBackend: backend,
                chromiumCompatMode: chromiumCompatMode
            )
            store.add(item)
            if request.kind == .exe {
                let exePath = filePath
                let iconsDir = store.iconsDir
                let targetStore = store
                Task.detached(priority: .utility) {
                    guard FileManager.default.fileExists(atPath: exePath) else { return }
                    try? FileManager.default.createDirectory(at: iconsDir, withIntermediateDirectories: true)
                    let iconURL = iconsDir.appendingPathComponent("\(itemID.uuidString).png")
                    if PEIconExtractor.extractIconPNG(
                        from: URL(fileURLWithPath: exePath),
                        to: iconURL
                    ) {
                        await MainActor.run {
                            targetStore.updateIconPath(id: itemID, iconPath: iconURL.path, forceRefresh: true)
                        }
                    }
                }
            }
            if launchAfterAdd {
                service.launchLibraryItem(item, store: store)
            }
            dismiss()
        }
    }
}
