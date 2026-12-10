import AppKit
import Port86Kit
import SwiftUI
import UniformTypeIdentifiers

struct OnboardingView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "shippingbox.and.arrow.backward.fill")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text(l10n.t("准备 Port86", "Set Up Port86"))
                    .font(.title.bold())
                Text(l10n.t(
                    "只需两步即可创建可直接运行 Windows 软件与游戏的标准环境。",
                    "Two short steps create a ready-to-run environment for Windows apps and games."
                ))
                .foregroundStyle(.secondary)
            }

            content
                .frame(maxWidth: 560)

            if let error = service.lastError, !error.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(34)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                title: l10n.t("第 1 步：下载并安装推荐 Wine 引擎", "Step 1: Download & Install Recommended Wine Engine"),
                detail: l10n.t(
                    "当前未检测到可用的独立 Wine 引擎。点击「一键下载并准备」将先拉取开源 WineCX 26.3（内置 SHA-256 校验），就绪后自动创建标准容器 DefaultApps；也可手动导入本地 Wine 目录。",
                    "No usable standalone Wine engine was detected. Click Download & Prepare to install open-source WineCX 26.3 (SHA-256 verified) and automatically create the DefaultApps container, or import a local Wine directory."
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

                    HStack(spacing: 10) {
                        Button {
                            Task { _ = await service.prepareDefaultEnvironmentOneClick() }
                        } label: {
                            Label(
                                l10n.t("一键下载并准备", "Download & Prepare"),
                                systemImage: "arrow.down.circle.fill"
                            )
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

        case .needsContainer:
            setupPanel(
                title: l10n.t("第 2 步：创建标准容器", "Step 2: Create the Standard Container"),
                detail: l10n.t(
                    "将自动完成 wineboot、WoW64 自检、字体、运行库与 VC++ 检测键配置。",
                    "Port86 will configure wineboot, WoW64, fonts, runtimes, and VC++ detection keys."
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

    private func setupPanel<Actions: View>(
        title: String,
        detail: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.title3.bold())
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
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
