import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

/// Sheet for launching a one-off `.exe`/`.msi`/`.bat`/`.cmd` inside a selected Wine prefix,
/// with automatic Electron/Chromium compatibility detection and optional Home library registration.
struct RunCommandSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    let request: RunCommandRequest

    @State private var selectedPrefixPath: String = ""
    @State private var exePath: String = ""
    @State private var arguments: String = ""
    @State private var workingDir: String = ""
    @State private var backend: GraphicsBackend = .wineNative
    @State private var chromiumCompatMode: ChromiumCompatMode = .off
    @State private var detectedElectronMarkers: [String] = []
    @State private var addToLibrary: Bool = false
    @State private var customTitle: String = ""
    @State private var category: AppCategory = .app
    @State private var isDropTargeted: Bool = false
    @State private var validationError: String? = nil
    @State private var immediateInspectionPath: String? = nil
    @State private var isSubmitting: Bool = false

    private var trimmedExePath: String {
        exePath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var detectedKind: WindowsExecutableKind? {
        WindowsExecutableKind.classify(path: trimmedExePath)
    }

    private var selectedPrefix: PrefixSummary? {
        service.prefixes.first(where: { $0.path == selectedPrefixPath })
    }

    private var canRun: Bool {
        !selectedPrefixPath.isEmpty
            && !trimmedExePath.isEmpty
            && !service.detectedWineEngines.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if service.prefixes.isEmpty {
                        noContainerBanner
                    }
                    containerSection
                    commandSection
                    argumentsSection
                    graphicsSection
                    persistenceSection
                    if let validationError {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(validationError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .padding(16)
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(Color.accentColor.opacity(0.06))
                        .padding(8)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleFileDrop(providers:))
            Divider()
            footer
        }
        .frame(width: 640, height: 590)
        .onAppear {
            initializeState()
        }
        .task(id: trimmedExePath) {
            await runDebouncedFileInspection(for: trimmedExePath)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label(
                l10n.t("运行命令 / 临时运行…", "Run Command…"),
                systemImage: "play.rectangle.fill"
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

    private var noContainerBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(l10n.t(
                "当前没有可用的 Wine 容器，请先创建一个容器再运行命令。",
                "No Wine container is available yet. Create a container first."
            ))
            .font(.caption)
            Spacer()
            Button(l10n.t("前往容器", "Go to Containers")) {
                dismiss()
                service.navigateToPrefixes()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
    }

    private var containerSection: some View {
        GroupBox(l10n.t("1. 目标容器", "1. Target Container")) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(l10n.t("Wine 容器：", "Container:"), selection: $selectedPrefixPath) {
                    ForEach(service.prefixes) { prefix in
                        Text("\(prefix.name) (\(prefix.resolvedWinver.rawValue))").tag(prefix.path)
                    }
                }
                .disabled(service.prefixes.isEmpty)

                if let selectedPrefix {
                    Text(selectedPrefix.path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(6)
        }
    }

    private var commandSection: some View {
        GroupBox(l10n.t("2. 选择要运行的文件（.exe / .msi / .bat / .cmd）", "2. Executable or Script (.exe / .msi / .bat / .cmd)")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField(
                        l10n.t("/path/to/program.exe 或拖放文件到此处", "/path/to/program.exe or drop a file here"),
                        text: $exePath
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())

                    if let detectedKind {
                        Text(detectedKind.badgeText)
                            .font(.caption2.monospaced().weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                    }

                    Button(l10n.t("浏览…", "Browse…")) {
                        pickExecutable()
                    }
                    .controlSize(.small)
                }

                if !detectedElectronMarkers.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "cpu.fill")
                            .foregroundStyle(.blue)
                        Text(l10n.t(
                            "检测到 Electron/Chromium 程序，已自动切换为兼容模式与推荐后端。",
                            "Electron/Chromium app detected; compatibility mode and recommended backend applied."
                        ))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(6)
        }
    }

    private var argumentsSection: some View {
        GroupBox(l10n.t("3. 参数与工作目录（可选）", "3. Arguments & Working Directory (Optional)")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(l10n.t("启动参数：", "Arguments:"))
                        .font(.caption)
                        .frame(width: 74, alignment: .leading)
                    TextField(
                        l10n.t("例如 -windowed /S", "e.g. -windowed /S"),
                        text: $arguments
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                }

                HStack(spacing: 8) {
                    Text(l10n.t("工作目录：", "Working Dir:"))
                        .font(.caption)
                        .frame(width: 74, alignment: .leading)
                    TextField(
                        WineCommandInvocation.defaultWorkingDirectory(forPath: trimmedExePath).isEmpty
                            ? l10n.t("留空默认使用目标文件所在目录", "Defaults to executable parent directory")
                            : WineCommandInvocation.defaultWorkingDirectory(forPath: trimmedExePath),
                        text: $workingDir
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    Button(l10n.t("选择…", "Choose…")) {
                        pickWorkingDirectory()
                    }
                    .controlSize(.small)
                }
            }
            .padding(6)
        }
    }

    private var graphicsSection: some View {
        GroupBox(l10n.t("4. 图形后端", "4. Graphics Backend")) {
            GraphicsBackendPickerView(
                selection: $backend,
                service: service,
                onNavigateToLayers: { dismiss() }
            )
            .padding(6)
        }
    }

    private var persistenceSection: some View {
        GroupBox(l10n.t("5. 主页记录", "5. Home Persistence")) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(
                    l10n.t("同时添加到主页（未勾选时仅临时运行，不写入主页）", "Also add to Home (unchecked runs once without adding to Home)"),
                    isOn: $addToLibrary
                )
                .font(.caption)

                if addToLibrary {
                    HStack(spacing: 10) {
                        Text(l10n.t("显示名称：", "Title:"))
                            .font(.caption)
                            .frame(width: 74, alignment: .leading)
                        TextField(WineCommandInvocation.defaultTitle(forPath: trimmedExePath), text: $customTitle)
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
                }
            }
            .padding(6)
        }
    }

    private var footer: some View {
        HStack {
            Text(addToLibrary
                 ? l10n.t("将写入主页并立即启动", "Will persist to Home and launch")
                 : l10n.t("临时运行模式：复用完整 DirectWine 链路，不写入主页", "Temporary run: full DirectWine pipeline, no Home entry created"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            Button(l10n.t("取消", "Cancel")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            Button {
                runNow()
            } label: {
                Label(
                    addToLibrary
                        ? l10n.t("添加并立即运行", "Add & Run Now")
                        : l10n.t("立即运行", "Run Now"),
                    systemImage: "play.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canRun || isSubmitting)
        }
        .padding(14)
        .background(.bar)
    }

    // MARK: - File Inspection, Picker & Launch Execution

    private func initializeState() {
        if let pre = request.preselectedPrefixPath,
           service.prefixes.contains(where: { $0.path == pre }) {
            selectedPrefixPath = pre
        } else if !service.selectedPrefixPath.isEmpty,
                  service.prefixes.contains(where: { $0.path == service.selectedPrefixPath }) {
            selectedPrefixPath = service.selectedPrefixPath
        } else {
            selectedPrefixPath = service.prefixes.first?.path ?? ""
        }

        backend = service.recommendedDefaultBackend(isElectron: false)

        if let initialFileURL = request.initialFileURL {
            immediateInspectionPath = initialFileURL.path
            exePath = initialFileURL.path
            customTitle = WineCommandInvocation.defaultTitle(forPath: initialFileURL.path)
        }
    }

    /// Inspects executable markers so Electron/Chromium apps default to safe software/WineD3D
    /// settings and installers/scripts avoid unnecessary D3D translation layers.
    @MainActor
    private func runDebouncedFileInspection(for path: String) async {
        guard !path.isEmpty else {
            detectedElectronMarkers = []
            return
        }
        if path != immediateInspectionPath {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
        }
        let url = URL(fileURLWithPath: path)
        let inspection = await Task.detached(priority: .utility) {
            ChromiumCompatibility.detectElectronOrChromium(forExecutable: url)
        }.value
        guard !Task.isCancelled else { return }

        detectedElectronMarkers = inspection.markers
        if inspection.detected {
            chromiumCompatMode = inspection.recommendedMode
            backend = service.recommendedDefaultBackend(isElectron: true)
            category = .app
        } else {
            chromiumCompatMode = .off
            let ext = url.pathExtension.lowercased()
            if ext == "msi" || ext == "bat" || ext == "cmd" {
                backend = .wineNative
            } else {
                backend = service.recommendedDefaultBackend(isElectron: false)
            }
        }
    }

    private func pickExecutable() {
        let prefixPath = selectedPrefixPath
        Task { @MainActor in
            let initialDir: URL? = await Task.detached(priority: .userInitiated) {
                guard !prefixPath.isEmpty else { return nil }
                let driveC = URL(fileURLWithPath: prefixPath).appendingPathComponent("drive_c", isDirectory: true)
                return FileManager.default.fileExists(atPath: driveC.path) ? driveC : nil
            }.value

            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            var types: [UTType] = []
            for ext in ["exe", "msi", "bat", "cmd"] {
                if let t = UTType(filenameExtension: ext) {
                    types.append(t)
                }
            }
            if !types.isEmpty {
                panel.allowedContentTypes = types
            }
            if let initialDir {
                panel.directoryURL = initialDir
            }
            if panel.runModal() == .OK, let url = panel.url {
                immediateInspectionPath = url.path
                exePath = url.path
                if customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    customTitle = WineCommandInvocation.defaultTitle(forPath: url.path)
                }
            }
        }
    }

    private func pickWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let defaultDir = WineCommandInvocation.defaultWorkingDirectory(forPath: trimmedExePath)
        if !defaultDir.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: defaultDir, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            workingDir = url.path
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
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
                        immediateInspectionPath = url.path
                        exePath = url.path
                        if customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            customTitle = WineCommandInvocation.defaultTitle(forPath: url.path)
                        }
                    }
                }
                return true
            }
        }
        return false
    }

    private func runNow() {
        guard !isSubmitting else { return }
        validationError = nil
        let targetExe = trimmedExePath
        guard !targetExe.isEmpty else {
            validationError = l10n.t("请选择有效的可执行文件。", "Please choose an executable file.")
            return
        }
        let prefixPath = selectedPrefixPath
        guard !prefixPath.isEmpty else {
            validationError = l10n.t("目标容器目录不存在。", "Target container directory does not exist.")
            return
        }

        isSubmitting = true
        Task { @MainActor in
            let prefixExists = await Task.detached(priority: .userInitiated) {
                FileManager.default.fileExists(atPath: prefixPath)
            }.value
            isSubmitting = false
            guard prefixExists else {
                validationError = l10n.t("目标容器目录不存在。", "Target container directory does not exist.")
                return
            }

            let resolvedTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? WineCommandInvocation.defaultTitle(forPath: targetExe)
                : customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedCwd = workingDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? WineCommandInvocation.defaultWorkingDirectory(forPath: targetExe)
                : workingDir.trimmingCharacters(in: .whitespacesAndNewlines)

            let itemID = UUID()
            var item = LibraryItem(
                id: itemID,
                title: addToLibrary ? resolvedTitle : "\(resolvedTitle) (临时)",
                provider: .manual,
                productID: addToLibrary ? "" : "temp-run:\(itemID.uuidString)",
                productKind: category == .game ? .game : .application,
                containerID: ContainerID.wine(prefixPath).rawValue,
                category: category,
                exePath: targetExe,
                workingDir: resolvedCwd,
                arguments: arguments.trimmingCharacters(in: .whitespacesAndNewlines),
                wineRoot: "",
                winePrefix: prefixPath,
                graphicsBackend: backend,
                chromiumCompatMode: chromiumCompatMode
            )

            let resolution = service.backendResolution(for: item)
            let effectiveBackend = GraphicsBackend(rawValue: resolution.effective.rawValue) ?? item.graphicsBackend

            if addToLibrary {
                item.title = resolvedTitle
                store.add(item)
                if WindowsExecutableKind.classify(path: targetExe) == .exe {
                    let iconsDir = store.iconsDir
                    let targetStore = store
                    Task.detached(priority: .utility) {
                        guard FileManager.default.fileExists(atPath: targetExe) else { return }
                        try? FileManager.default.createDirectory(at: iconsDir, withIntermediateDirectories: true)
                        let iconURL = iconsDir.appendingPathComponent("\(itemID.uuidString).png")
                        if PEIconExtractor.extractIconPNG(
                            from: URL(fileURLWithPath: targetExe),
                            to: iconURL
                        ) {
                            await MainActor.run {
                                targetStore.updateIconPath(id: itemID, iconPath: iconURL.path, forceRefresh: true)
                            }
                        }
                    }
                }
                service.launchDirectWineItem(item, store: store, effectiveBackend: effectiveBackend)
            } else {
                service.launchDirectWineItem(item, store: nil, effectiveBackend: effectiveBackend)
            }
            dismiss()
        }
    }
}
