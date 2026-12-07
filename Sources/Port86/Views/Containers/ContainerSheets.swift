import SwiftUI

struct CreatePrefixSheet: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var name = "DailyApps"
    @State private var wineRoot = ""
    @State private var cjkFonts = true
    @State private var fontSmooth: FontSmoothMode = .rgb
    @State private var dpi = 96
    @State private var retinaMode = false
    @State private var preset = "app"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(l10n.t("新建 Wine 容器", "New Wine Container"))
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            Form {
                Section(l10n.t("基本设置", "General")) {
                    TextField(l10n.t("容器名称", "Container Name"), text: $name)
                    Picker(l10n.t("Wine 引擎", "Wine Engine"), selection: $wineRoot) {
                        ForEach(service.detectedWineEngines) { engine in
                            Text(engine.pickerLabel(l10n)).tag(engine.wineRoot)
                        }
                    }
                    Picker(l10n.t("运行库预设", "Runtime Preset"), selection: $preset) {
                        Text(l10n.t("日常软件", "Daily Apps")).tag("app")
                        Text(l10n.t("3D 游戏", "3D Games")).tag("game")
                        Text(l10n.t("不安装附加运行库", "No Additional Runtimes")).tag("none")
                    }
                }

                Section(l10n.t("字体与显示", "Fonts & Display")) {
                    Toggle(
                        l10n.t("开源中/日文 TrueType 字库（霞鹜新晰黑）", "Open-Source Chinese/Japanese TrueType Font"),
                        isOn: $cjkFonts
                    )
                    Picker(l10n.t("字体平滑", "Font Smoothing"), selection: $fontSmooth) {
                        ForEach(FontSmoothMode.allCases) { mode in
                            Text(l10n.t(mode.labelZh, mode.labelEn)).tag(mode)
                        }
                    }
                    Picker("DPI", selection: $dpi) {
                        Text("96").tag(96)
                        Text("120").tag(120)
                        Text("144").tag(144)
                        Text("192").tag(192)
                    }
                    Toggle(
                        l10n.t("Retina 高清模式 (RetinaMode=Y + DPI 144)", "Retina HiDPI Mode (RetinaMode=Y + DPI 144)"),
                        isOn: $retinaMode
                    )
                    .onChange(of: retinaMode) { _, enabled in
                        if enabled && dpi <= 96 {
                            dpi = 144
                        } else if !enabled && dpi == 144 {
                            dpi = 96
                        }
                    }
                }

                if let operation = service.activeOperation {
                    Section(l10n.t("初始化进度", "Initialization Progress")) {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: operation.progress, total: 1)
                            Text(operation.phase)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !operation.log.isEmpty {
                            ScrollView {
                                Text(operation.log)
                                    .font(.system(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                            }
                            .scrollContentBackground(.hidden)
                            .frame(height: 110)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()

            HStack {
                Spacer()
                Button(l10n.t("取消", "Cancel")) {
                    if let operation = service.activeOperation, operation.isCancellable {
                        service.cancelActivePrefixTask()
                    }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(l10n.t("创建", "Create")) {
                    Task {
                        let created = await service.createPrefix(
                            name: name,
                            wineRoot: wineRoot,
                            cjkFonts: cjkFonts,
                            fontMode: "noto",
                            fontSmooth: fontSmooth.rawValue,
                            dpi: dpi,
                            preset: preset,
                            noWinetricks: preset == "none",
                            retinaMode: retinaMode
                        )
                        if created != nil { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || service.isBusy
                )
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 500)
        .onAppear {
            if wineRoot.isEmpty {
                wineRoot = service.preferredWineRoot
            }
            let isRetinaDisplay = (NSScreen.main?.backingScaleFactor ?? 1.0) >= 2.0
            retinaMode = isRetinaDisplay
            dpi = isRetinaDisplay ? 144 : 96
        }
    }
}

struct ClonePrefixSheet: View {
    @ObservedObject var service: BackendService
    let sourcePrefix: PrefixSummary
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss
    @State private var cloneName = ""
    @State private var isCloning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n.t("克隆 Wine 容器", "Clone Wine Container"))
                .font(.headline)
            Text(sourcePrefix.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            TextField(l10n.t("新容器名称", "New Container Name"), text: $cloneName)
                .textFieldStyle(.roundedBorder)
                .disabled(isCloning)
            if isCloning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l10n.t("正在通过 APFS 克隆容器…", "Cloning the container with APFS…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button(l10n.t("取消", "Cancel")) { dismiss() }
                    .disabled(isCloning)
                Button(l10n.t("克隆", "Clone")) {
                    isCloning = true
                    service.lastError = nil
                    Task {
                        let cloned = await service.clonePrefix(
                            sourcePath: sourcePrefix.path,
                            newName: cloneName
                        )
                        isCloning = false
                        if cloned {
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    isCloning
                        || cloneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear {
            cloneName = "\(sourcePrefix.name)-Backup"
        }
    }
}

struct DeletePrefixConfirmSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let prefix: PrefixSummary
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss
    @State private var removeLinkedItems = true
    @State private var isDeleting = false

    private var linkedItems: [LibraryItem] {
        store.items(forPrefixPath: prefix.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n.t("删除 Wine 容器？", "Delete Wine Container?"))
                .font(.headline)
            Text(prefix.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if !linkedItems.isEmpty {
                Toggle(
                    l10n.t(
                        "同时移除 \(linkedItems.count) 个关联应用",
                        "Also remove \(linkedItems.count) linked apps"
                    ),
                    isOn: $removeLinkedItems
                )
            }
            HStack {
                Spacer()
                Button(l10n.t("取消", "Cancel")) { dismiss() }
                    .disabled(isDeleting)
                Button(l10n.t("删除", "Delete"), role: .destructive) {
                    isDeleting = true
                    Task {
                        for item in linkedItems where service.isItemRunning(item.id) {
                            await service.forceStopLibraryItem(item, killWineserver: false)
                        }
                        let deleted = await service.deletePrefixDirectory(path: prefix.path)
                        if deleted && removeLinkedItems {
                            store.deleteItems(forPrefixPath: prefix.path)
                        }
                        isDeleting = false
                        if deleted { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isDeleting)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}
