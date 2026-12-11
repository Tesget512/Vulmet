import AppKit
import VulmetKit
import SwiftUI
import UniformTypeIdentifiers

struct OnboardingView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n

    @StateObject private var rebasedStore = WineCXRebasedCatalogStore()
    @State private var selectionState = OnboardingWineSelectionState()
    @State private var gcenxFetchError: String?

    private var winecxFOSSOptions: [OnboardingWineVersionOption] {
        OnboardingWineSelectionState.winecxFOSSOptions()
    }

    private var rebasedOptions: [OnboardingWineVersionOption] {
        OnboardingWineSelectionState.rebasedOptions(from: rebasedStore.releases)
    }

    private var gcenxOptions: [OnboardingWineVersionOption] {
        let inputs: [OnboardingGcenxReleaseInput] = service.gcenxReleases.compactMap { rel in
            guard let asset = rel.assets.first else { return nil }
            return OnboardingGcenxReleaseInput(
                tagName: rel.tagName,
                name: rel.name,
                prerelease: rel.prerelease,
                publishedAt: rel.publishedAt,
                assetName: asset.name,
                assetSize: asset.size
            )
        }
        return OnboardingWineSelectionState.gcenxOptions(from: inputs)
    }

    private var activeVersionOptions: [OnboardingWineVersionOption] {
        switch selectionState.selectedFamily {
        case .winecxFOSS:
            return winecxFOSSOptions
        case .winecxRebased:
            return rebasedOptions
        case .gcenx:
            return gcenxOptions
        }
    }

    private var isFetchingSelectedFamily: Bool {
        switch selectionState.selectedFamily {
        case .winecxFOSS:
            return false
        case .winecxRebased:
            return rebasedStore.isFetching
        case .gcenx:
            return service.isFetchingReleases
        }
    }

    private var selectedFamilyFetchError: String? {
        switch selectionState.selectedFamily {
        case .winecxFOSS:
            return nil
        case .winecxRebased:
            return rebasedStore.lastError
        case .gcenx:
            return gcenxFetchError
        }
    }

    private var selectedVersionIDBinding: Binding<String> {
        Binding(
            get: {
                selectionState.selectedVersion(
                    for: selectionState.selectedFamily,
                    options: activeVersionOptions
                )?.id ?? ""
            },
            set: { newValue in
                selectionState.selectVersion(newValue, for: selectionState.selectedFamily)
            }
        )
    }

    private var canStartOneClickPrepare: Bool {
        selectionState.canTriggerDownloadAndPrepare(
            options: activeVersionOptions,
            isFetchingList: isFetchingSelectedFamily,
            isBusy: service.isDownloadingEngine || service.isBusy
        )
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 16) {
                    Image(systemName: "shippingbox.and.arrow.backward.fill")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.tint)

                    VStack(spacing: 4) {
                        Text(l10n.t("准备 Vulmet", "Set Up Vulmet"))
                            .font(.title2.bold())
                        Text(l10n.t(
                            "选择 Wine 引擎并一键创建纯净离线容器，快速运行 Windows 软件与游戏。",
                            "Pick a Wine engine and create a clean offline container in one click."
                        ))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    }

                    content
                        .frame(maxWidth: 580)

                    if let error = service.lastError, !error.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(error)
                                .font(.caption)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .frame(maxWidth: 580)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: selectionState.selectedFamily) { _, family in
            handleFamilySwitch(family)
        }
        .onChange(of: rebasedStore.releases) { _, newReleases in
            let opts = OnboardingWineSelectionState.rebasedOptions(from: newReleases)
            selectionState.syncOptions(opts, for: .winecxRebased)
        }
        .onChange(of: service.gcenxReleases) { _, _ in
            selectionState.syncOptions(gcenxOptions, for: .gcenx)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch service.onboardingState {
        case .loading:
            VStack(spacing: 12) {
                ProgressView()
                Text(l10n.t("正在检测 Wine 引擎、容器与兼容层…", "Detecting Wine engines, containers, and layers…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

        case .needsEngine:
            setupPanel(
                title: l10n.t("第 1 步：下载并安装 Wine 引擎", "Step 1: Download & Install Wine Engine"),
                detail: l10n.t(
                    "请选择要安装的 Wine 引擎系列与版本，点击「一键下载并准备」将完成下载、SHA-256 校验与部署，并自动创建纯净离线容器 DefaultApps。",
                    "Choose a Wine engine family and version, then click Download & Prepare to install (SHA-256 verified) and create a clean offline DefaultApps container."
                )
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    if service.hasReadOnlyCrossOverOnly {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.secondary)
                                .padding(.top, 1)
                            Text(l10n.t(
                                "已检测到本机 CrossOver.app（只读商业版），其内置启动器仅限 CrossOver Bottle 使用，独立容器需先安装开源 Wine 引擎。",
                                "Detected local CrossOver.app (read-only). Its launcher only runs CrossOver bottles, so an open-source Wine engine is needed for standalone containers."
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    engineSelectorSection

                    HStack(spacing: 10) {
                        Button {
                            Task {
                                _ = await service.prepareDefaultEnvironmentOneClick {
                                    await installSelectedEngine()
                                }
                            }
                        } label: {
                            Label(
                                l10n.t("一键下载并准备", "Download & Prepare"),
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStartOneClickPrepare)

                        Button {
                            importWineEngine()
                        } label: {
                            Label(l10n.t("导入本地 Wine", "Import Local Wine"), systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .disabled(service.isDownloadingEngine || service.isBusy)

                        Button {
                            Task { await service.refreshAll() }
                        } label: {
                            Label(l10n.t("重新检测", "Rescan"), systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .disabled(service.isDownloadingEngine || service.isBusy)
                    }
                    .controlSize(.regular)

                    progressSection
                }
            }

        case .needsContainer:
            setupPanel(
                title: l10n.t("第 2 步：创建标准容器", "Step 2: Create the Standard Container"),
                detail: l10n.t(
                    "将执行纯净离线初始化（wineboot --init），秒建 DefaultApps 容器（不自动运行 Winetricks，需要时可在容器页按需安装）。",
                    "Vulmet will initialize a clean offline DefaultApps container via wineboot --init without running Winetricks automatically."
                )
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    if let engine = service.preferredStandaloneWineEngine {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(l10n.t(
                                "已识别可用 Wine 引擎：\(engine.name)",
                                "Detected usable Wine engine: \(engine.name)"
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { _ = await service.prepareDefaultContainer(autoDownloadEngineIfMissing: false) }
                        } label: {
                            Label(l10n.t("一键准备", "Prepare Automatically"), systemImage: "bolt.fill")
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            importWineEngine()
                        } label: {
                            Label(l10n.t("导入本地 Wine", "Import Local Wine"), systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            Task { await service.refreshAll() }
                        } label: {
                            Label(l10n.t("重新检测", "Rescan"), systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                    }
                    .controlSize(.large)
                    .disabled(service.isDownloadingEngine || service.isBusy)

                    progressSection
                }
            }

        case .ready:
            EmptyView()

        case let .failed(message):
            setupPanel(
                title: l10n.t("检测未完成", "Setup Check Failed"),
                detail: message
            ) {
                HStack(spacing: 10) {
                    Button {
                        Task { await service.refreshAll() }
                    } label: {
                        Label(l10n.t("重新检测", "Retry"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        importWineEngine()
                    } label: {
                        Label(l10n.t("导入本地 Wine", "Import Local Wine"), systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .disabled(service.isDownloadingEngine || service.isBusy)
            }
        }
    }

    @ViewBuilder
    private var progressSection: some View {
        if service.isDownloadingEngine {
            VStack(alignment: .leading, spacing: 4) {
                Text(service.downloadStatusText.isEmpty
                     ? l10n.t("正在下载推荐 Wine 引擎…", "Downloading recommended Wine engine…")
                     : service.downloadStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ProgressView(value: service.downloadProgress, total: 1)
            }
        } else if let op = service.activeOperation {
            VStack(alignment: .leading, spacing: 4) {
                let line = op.detail.isEmpty ? op.phase : "\(op.phase) · \(op.detail)"
                Text(line.isEmpty ? op.title : line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ProgressView(value: op.progress, total: 1)
            }
        }
    }

    @ViewBuilder
    private var engineSelectorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(l10n.t("引擎系列", "Engine Family"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker(
                    l10n.t("引擎系列", "Engine Family"),
                    selection: $selectionState.selectedFamily
                ) {
                    ForEach(OnboardingWineEngineFamily.allCases) { family in
                        Text(l10n.t(family.shortTitleZH, family.shortTitleEN))
                            .tag(family)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(service.isDownloadingEngine || service.isBusy)

                Text(l10n.t(
                    selectionState.selectedFamily.fullTitleZH + " · " + selectionState.selectedFamily.summaryZH,
                    selectionState.selectedFamily.fullTitleEN + " · " + selectionState.selectedFamily.summaryEN
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Text(l10n.t("版本", "Version"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)

                if isFetchingSelectedFamily {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(l10n.t("正在拉取在线版本列表…", "Fetching online releases…"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if !activeVersionOptions.isEmpty {
                    Picker(l10n.t("选择版本", "Version"), selection: selectedVersionIDBinding) {
                        ForEach(activeVersionOptions) { option in
                            Text(versionRowLabel(option))
                                .tag(option.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .disabled(service.isDownloadingEngine || service.isBusy)
                } else if let fetchErr = selectedFamilyFetchError, !fetchErr.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Text(fetchErr)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(l10n.t("重试", "Retry")) {
                            Task { await fetchReleasesForSelectedFamily(force: true) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 8) {
                        Text(l10n.t("暂无可用版本列表", "No releases loaded yet"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(l10n.t("拉取列表", "Fetch")) {
                            Task { await fetchReleasesForSelectedFamily(force: true) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if selectionState.selectedFamily.requiresOnlineReleaseList {
                    Button {
                        Task { await fetchReleasesForSelectedFamily(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isFetchingSelectedFamily || service.isDownloadingEngine)
                    .help(l10n.t("刷新在线版本列表", "Refresh online release list"))
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        }
    }

    private func versionRowLabel(_ option: OnboardingWineVersionOption) -> String {
        let sizeText = option.downloadSizeBytes > 0 ? " · \(formatByteCount(option.downloadSizeBytes))" : ""
        return "\(option.displayLabel)\(sizeText)"
    }

    private func handleFamilySwitch(_ family: OnboardingWineEngineFamily) {
        switch family {
        case .winecxFOSS:
            selectionState.syncOptions(winecxFOSSOptions, for: .winecxFOSS)
        case .winecxRebased:
            selectionState.syncOptions(rebasedOptions, for: .winecxRebased)
            if rebasedStore.releases.isEmpty && !rebasedStore.isFetching {
                Task { await fetchReleasesForSelectedFamily(force: false) }
            }
        case .gcenx:
            selectionState.syncOptions(gcenxOptions, for: .gcenx)
            if service.gcenxReleases.isEmpty && !service.isFetchingReleases {
                Task { await fetchReleasesForSelectedFamily(force: false) }
            }
        }
    }

    private func fetchReleasesForSelectedFamily(force: Bool) async {
        switch selectionState.selectedFamily {
        case .winecxFOSS:
            return
        case .winecxRebased:
            if force || rebasedStore.releases.isEmpty {
                await rebasedStore.fetchReleases(using: service)
                selectionState.syncOptions(rebasedOptions, for: .winecxRebased)
            }
        case .gcenx:
            if force || service.gcenxReleases.isEmpty {
                gcenxFetchError = nil
                await service.fetchGcenxReleases()
                if service.gcenxReleases.isEmpty, let err = service.lastError, !err.isEmpty {
                    gcenxFetchError = err
                    service.lastError = nil
                }
                selectionState.syncOptions(gcenxOptions, for: .gcenx)
            }
        }
    }

    private func installSelectedEngine() async -> Bool {
        let family = selectionState.selectedFamily
        switch family {
        case .winecxFOSS:
            let chosenID = selectionState.selectedVersion(
                for: .winecxFOSS,
                options: winecxFOSSOptions
            )?.id
            let release = WineEngineCatalog.curatedWineCX.first(where: { $0.id == chosenID })
                ?? WineEngineCatalog.recommendedWineCX
            return await service.downloadAndInstallWineCX(release, setAsDefault: true)

        case .winecxRebased:
            guard let chosen = selectionState.selectedVersion(
                for: .winecxRebased,
                options: rebasedOptions
            ),
            let release = rebasedStore.releases.first(where: { $0.tagName == chosen.tagName }),
            let asset = release.primaryAsset else {
                service.lastError = l10n.t(
                    "请先拉取并选择 WineCX Rebase 版本。",
                    "Fetch and choose a WineCX Rebased release first."
                )
                return false
            }
            return await rebasedStore.downloadAndInstall(
                release,
                asset: asset,
                backend: service,
                setAsDefault: true
            )

        case .gcenx:
            guard let chosen = selectionState.selectedVersion(
                for: .gcenx,
                options: gcenxOptions
            ),
            let release = service.gcenxReleases.first(where: { $0.tagName == chosen.tagName }),
            let asset = release.assets.first else {
                service.lastError = l10n.t(
                    "请先拉取并选择 Gcenx 版本。",
                    "Fetch and choose a Gcenx release first."
                )
                return false
            }
            return await service.downloadAndInstallGcenxAsset(
                asset,
                tagName: release.tagName,
                setAsDefault: true
            )
        }
    }

    private func setupPanel<Actions: View>(
        title: String,
        detail: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.title3.bold())
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private func importWineEngine() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = l10n.t(
            "选择 Wine .app 或 Wine Staging 压缩包",
            "Choose a Wine .app or Wine Staging archive"
        )
        panel.allowedContentTypes = [
            .folder,
            UTType(filenameExtension: "xz") ?? .data,
            UTType(filenameExtension: "gz") ?? .data,
            UTType(filenameExtension: "tgz") ?? .data,
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { _ = await service.importLocalWineEngine(url: url) }
    }
}
