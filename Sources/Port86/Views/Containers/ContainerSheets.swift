import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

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
                        Text(l10n.t(
                            "跟随全局默认（\(service.preferredWineEngine?.name ?? "默认引擎")）",
                            "Follow Global Default (\(service.preferredWineEngine?.name ?? "Default"))"
                        ))
                        .tag("")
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

            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()

            HStack {
                Spacer()
                Button(l10n.t("取消", "Cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(l10n.t("创建", "Create")) {
                    let targetName = name
                    let targetWineRoot = wineRoot
                    let useCJKFonts = cjkFonts
                    let smoothMode = fontSmooth.rawValue
                    let targetDPI = dpi
                    let targetPreset = preset
                    let targetRetina = retinaMode
                    dismiss()
                    Task {
                        _ = await service.createPrefix(
                            name: targetName,
                            wineRoot: targetWineRoot,
                            followGlobalEngine: targetWineRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            cjkFonts: useCJKFonts,
                            fontMode: "noto",
                            fontSmooth: smoothMode,
                            dpi: targetDPI,
                            preset: targetPreset,
                            noWinetricks: targetPreset == "none",
                            retinaMode: targetRetina
                        )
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
        .frame(width: 540, height: 430)
        .onAppear {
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

    private var isExternal: Bool {
        service.isExternalPrefix(prefix.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isExternal
                 ? l10n.t("解除外置容器挂载？", "Unmount External Container?")
                 : l10n.t("删除 Wine 容器？", "Delete Wine Container?"))
                .font(.headline)
            Text(prefix.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if isExternal {
                Text(l10n.t(
                    "仅解除 Port86 托管关联，绝不会删除或修改您外置盘上的原目录与文件。",
                    "Only removes this container from Port86's list. Your files on disk will NEVER be deleted."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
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
                Button(isExternal ? l10n.t("解除挂载", "Unmount") : l10n.t("删除", "Delete"), role: .destructive) {
                    isDeleting = true
                    Task {
                        for item in linkedItems where service.isItemRunning(item.id) {
                            await service.forceStopLibraryItem(item, killWineserver: false)
                        }
                        let ok = isExternal
                            ? await service.unmountExternalPrefix(path: prefix.path)
                            : await service.deletePrefixDirectory(path: prefix.path)
                        if ok && removeLinkedItems {
                            store.deleteItems(forPrefixPath: prefix.path)
                        }
                        isDeleting = false
                        if ok { dismiss() }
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

struct RenamePrefixSheet: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let prefix: PrefixSummary
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var isRenaming = false

    private var linkedCount: Int {
        store.items(forPrefixPath: prefix.path).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n.t("重命名 Wine 容器", "Rename Wine Container"))
                .font(.headline)
            Text(prefix.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            TextField(l10n.t("新容器名称", "New Container Name"), text: $newName)
                .textFieldStyle(.roundedBorder)
                .disabled(isRenaming)
            if linkedCount > 0 {
                Text(l10n.t(
                    "重命名后将自动同步更新 \(linkedCount) 个关联主页条目的容器路径，绝不失联。",
                    "Will automatically update \(linkedCount) linked Home item(s) to the new path."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(l10n.t("取消", "Cancel")) { dismiss() }
                    .disabled(isRenaming)
                Button(l10n.t("确认重命名", "Rename")) {
                    isRenaming = true
                    Task {
                        let ok = await service.renamePrefix(
                            from: prefix.path,
                            toNewName: newName,
                            store: store
                        )
                        isRenaming = false
                        if ok { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    isRenaming
                        || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || newName.trimmingCharacters(in: .whitespacesAndNewlines) == prefix.name
                )
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear {
            newName = prefix.name
        }
    }
}

struct ImportPrefixArchiveSheet: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var archivePath = ""
    @State private var destinationName = ""
    @State private var isImporting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(
                l10n.t("从 .tar.gz 归档恢复容器", "Restore Container from .tar.gz Archive"),
                systemImage: "archivebox.fill"
            )
            .font(.headline)

            HStack(spacing: 8) {
                TextField("/path/to/container-backup.tar.gz", text: $archivePath)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                    .disabled(isImporting)
                Button(l10n.t("选择备份…", "Browse…")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.allowedContentTypes = [.gzip, UTType(filenameExtension: "tgz") ?? .data]
                    if panel.runModal() == .OK, let url = panel.url {
                        archivePath = url.path
                        var stem = url.deletingPathExtension().lastPathComponent
                        if stem.lowercased().hasSuffix(".tar") {
                            stem = String(stem.dropLast(4))
                        }
                        if destinationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            destinationName = stem.isEmpty ? "RestoredPrefix" : stem
                        }
                    }
                }
                .controlSize(.small)
                .disabled(isImporting)
            }

            TextField(l10n.t("恢复后的容器名称", "Restored Container Name"), text: $destinationName)
                .textFieldStyle(.roundedBorder)
                .disabled(isImporting)

            Text(l10n.t(
                "恢复前会自动拦截路径穿越 (..) 与越界软链，并在完成后重建安全的 dosdevices/c: 与 z:。",
                "Validates archive entries against path traversal (..) and escaping symlinks, then rebuilds dosdevices/c: and z:."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack {
                if isImporting {
                    ProgressView().controlSize(.small)
                    Text(l10n.t("正在校验并恢复…", "Validating & restoring…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(l10n.t("取消", "Cancel")) { dismiss() }
                    .disabled(isImporting)
                Button(l10n.t("开始恢复", "Restore")) {
                    isImporting = true
                    let url = URL(fileURLWithPath: archivePath.trimmingCharacters(in: .whitespacesAndNewlines))
                    let name = destinationName.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        let restored = await service.importPrefixArchive(archiveURL: url, newName: name)
                        isImporting = false
                        if restored != nil {
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    isImporting
                        || archivePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || destinationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}
