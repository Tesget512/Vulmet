import Port86Kit
import SwiftUI

struct ContainerProcessesSheet: View {
    @ObservedObject var service: BackendService
    let prefix: PrefixSummary
    let onKillWineserver: () -> Void

    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var processes: [WineRunningProcess] = []
    @State private var isLoading = false
    @State private var autoRefresh = true
    @State private var showWineServices = false
    @State private var lastRefreshedAt: Date? = nil
    @State private var terminatingPIDs: Set<Int32> = []
    @State private var statusBanner: String? = nil

    private var visibleProcesses: [WineRunningProcess] {
        showWineServices ? processes : processes.filter { !$0.isWineService }
    }

    private var hiddenServiceCount: Int {
        processes.filter(\.isWineService).count
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            toolbar
            Divider()
            if let statusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(statusBanner)
                        .font(.caption)
                    Spacer()
                    Button {
                        self.statusBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }
            processListBody
            Divider()
            footer
        }
        .frame(width: 700, height: 500)
        // Polling strictly tied to sheet lifecycle; dismissed sheet cancels this task immediately (0 Hz).
        .task(id: autoRefresh) {
            await refreshProcesses()
            guard autoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                await refreshProcesses()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label(
                l10n.t("容器运行中进程 · \(prefix.name)", "Running Processes · \(prefix.name)"),
                systemImage: "list.bullet.rectangle"
            )
            .font(.headline)
            Text("\(processes.count)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(processes.isEmpty ? Color.secondary.opacity(0.15) : Color.green.opacity(0.18)))
                .foregroundStyle(processes.isEmpty ? Color.secondary : Color.green)
            Spacer()
            Button(l10n.t("关闭", "Close")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(14)
        .background(.bar)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Toggle(
                l10n.t("定时刷新 (2s)", "Auto-Refresh (2s)"),
                isOn: $autoRefresh
            )
            .toggleStyle(.checkbox)
            .font(.caption)

            Toggle(
                l10n.t("显示 Wine 系统服务 (\(hiddenServiceCount))", "Show Wine Services (\(hiddenServiceCount))"),
                isOn: $showWineServices
            )
            .toggleStyle(.checkbox)
            .font(.caption)

            Spacer()

            if isLoading {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                Task { await refreshProcesses() }
            } label: {
                Label(l10n.t("立即刷新", "Refresh"), systemImage: "arrow.clockwise")
            }
            .controlSize(.small)
            .disabled(isLoading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var processListBody: some View {
        if visibleProcesses.isEmpty {
            ContentUnavailableView(
                processes.isEmpty
                    ? l10n.t("当前容器没有运行中的 Windows 进程", "No Running Windows Processes")
                    : l10n.t("仅有 \(hiddenServiceCount) 个 Wine 后台服务进程", "Only \(hiddenServiceCount) Wine Background Service(s) Running"),
                systemImage: "checkmark.circle",
                description: Text(
                    processes.isEmpty
                        ? l10n.t("按当前容器 WINEPREFIX 精准过滤，不包含宿主机进程。", "Filtered strictly by this container's WINEPREFIX; host processes are excluded.")
                        : l10n.t("勾选上方「显示 Wine 系统服务」可查看 wineserver / services.exe 等后台进程。", "Enable 'Show Wine Services' above to inspect background Wine services.")
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(visibleProcesses) { proc in
                        processRow(proc)
                    }
                }
                .padding(14)
            }
        }
    }

    private func processRow(_ proc: WineRunningProcess) -> some View {
        let isStopping = terminatingPIDs.contains(proc.pid)
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: proc.isSteamProcess ? "gamecontroller.fill" : (proc.isWineService ? "gearshape.2.fill" : "app.fill"))
                .foregroundStyle(proc.isSteamProcess ? Color.blue : (proc.isWineService ? Color.secondary : Color.accentColor))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(proc.windowsExecutableName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    Text("PID \(proc.pid)")
                        .font(.caption2.monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))

                    Text(ContainerProcessMonitor.formatElapsedDuration(proc.elapsedSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    if proc.isSteamProcess {
                        Text("Steam")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.blue.opacity(0.14)))
                    } else if proc.isWineService {
                        Text(l10n.t("系统服务", "Service"))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    }
                }

                Text(proc.commandSummary)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(proc.fullCommandLine)
            }

            Spacer(minLength: 8)

            Button(role: .destructive) {
                terminateSingle(proc)
            } label: {
                if isStopping {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Label(l10n.t("结束进程", "End Process"), systemImage: "xmark.circle")
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(isStopping)
            .help(l10n.t(
                "仅结束 PID \(proc.pid)，不影响同容器内其他程序或 Steam。",
                "Terminate only PID \(proc.pid) without affecting sibling apps or Steam."
            ))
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

    private var footer: some View {
        HStack {
            if let lastRefreshedAt {
                Text(l10n.t(
                    "上次刷新：\(lastRefreshedAt.formatted(date: .omitted, time: .standard))",
                    "Updated: \(lastRefreshedAt.formatted(date: .omitted, time: .standard))"
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) {
                onKillWineserver()
                Task {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    await refreshProcesses()
                }
            } label: {
                Label(l10n.t("Kill Wineserver（全部停止）", "Kill Wineserver (Stop All)"), systemImage: "xmark.octagon")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .padding(14)
        .background(.bar)
    }

    private func refreshProcesses() async {
        isLoading = true
        let targetPrefix = prefix.path
        let list = await Task.detached(priority: .userInitiated) {
            ContainerProcessMonitor.runningProcesses(forPrefix: targetPrefix)
        }.value
        processes = list
        lastRefreshedAt = Date()
        isLoading = false
    }

    private func terminateSingle(_ proc: WineRunningProcess) {
        terminatingPIDs.insert(proc.pid)
        let targetPrefix = prefix.path
        Task {
            let result = await ContainerProcessMonitor.terminateSingleProcess(
                pid: proc.pid,
                expectedPrefixPath: targetPrefix
            )
            terminatingPIDs.remove(proc.pid)
            switch result {
            case .terminatedGracefully:
                statusBanner = l10n.t(
                    "已结束进程 \(proc.windowsExecutableName) (PID \(proc.pid))。",
                    "Terminated \(proc.windowsExecutableName) (PID \(proc.pid))."
                )
            case .forceKilled:
                statusBanner = l10n.t(
                    "已强制结束无响应进程 \(proc.windowsExecutableName) (PID \(proc.pid))。",
                    "Force killed unresponsive process \(proc.windowsExecutableName) (PID \(proc.pid))."
                )
            case .alreadyExited:
                statusBanner = l10n.t(
                    "进程 \(proc.windowsExecutableName) (PID \(proc.pid)) 已退出。",
                    "Process \(proc.windowsExecutableName) (PID \(proc.pid)) already exited."
                )
            case .prefixMismatch:
                statusBanner = l10n.t(
                    "已跳过：PID \(proc.pid) 不再属于当前容器。",
                    "Skipped: PID \(proc.pid) no longer belongs to this container."
                )
            case .failed(let code):
                statusBanner = l10n.t(
                    "结束 PID \(proc.pid) 失败（errno \(code)）。",
                    "Failed to terminate PID \(proc.pid) (errno \(code))."
                )
            }
            await refreshProcesses()
        }
    }
}
