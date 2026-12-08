import AppKit
import Port86Kit
import SwiftUI

struct PEDependencySheet: View {
    @ObservedObject var service: BackendService
    let item: LibraryItem

    @EnvironmentObject private var l10n: L10n
    @Environment(\.dismiss) private var dismiss

    @State private var report: PEDependencyScanReport?
    @State private var scanError: String?
    @State private var isScanning = false
    @State private var installingVerb: String?
    @State private var installBanner: String?
    @State private var allImportsExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.t("PE 静态 DLL 依赖诊断", "Static PE DLL Dependency Diagnostics"))
                        .font(.headline)
                    Text(item.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let report {
                    BadgeChip(text: report.architecture.rawValue, tint: .blue)
                }
                Button {
                    runScan()
                } label: {
                    Label(l10n.t("重新扫描", "Rescan"), systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(isScanning)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()

            if let installBanner {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(installBanner)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.09))
                Divider()
            }

            if isScanning {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(l10n.t("正在解析 PE Import Directory 并比对容器系统库…", "Parsing PE Import Directory and comparing container system DLLs…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let scanError {
                ContentUnavailableView(
                    l10n.t("无法解析可执行文件", "Unable to Scan Executable"),
                    systemImage: "exclamationmark.triangle",
                    description: Text(scanError)
                )
            } else if let report {
                Form {
                    Section(l10n.t("扫描概览", "Scan Summary")) {
                        LabeledContent(l10n.t("目标程序", "Executable")) {
                            Text(report.executablePath)
                                .font(.caption2.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        HStack(spacing: 12) {
                            BadgeChip(
                                text: l10n.t("导入 \(report.importedDLLs.count) 个 DLL", "\(report.importedDLLs.count) Imported"),
                                tint: .blue
                            )
                            BadgeChip(
                                text: l10n.t("已就绪 \(report.presentDLLs.count)", "\(report.presentDLLs.count) Present"),
                                tint: .green
                            )
                            BadgeChip(
                                text: l10n.t("需关注 \(report.missingDLLs.count)", "\(report.missingDLLs.count) Missing"),
                                tint: report.missingDLLs.isEmpty ? .secondary : .orange
                            )
                            Spacer()
                        }
                    }

                    Section(l10n.t("运行库建议 (\(report.recommendations.count))", "Runtime Suggestions (\(report.recommendations.count))")) {
                        if report.recommendations.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(.green)
                                Text(l10n.t(
                                    "未检测到缺失的常见运行库依赖，当前容器系统库已覆盖该程序的静态导入项。",
                                    "No missing common runtime libraries were detected in static PE imports."
                                ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        } else {
                            ForEach(report.recommendations) { rec in
                                recommendationRow(rec)
                            }
                        }
                    }

                    Section {
                        DisclosureGroup(
                            l10n.t(
                                "查看全部静态导入 DLL（\(report.importedDLLs.count)）",
                                "All Static Imported DLLs (\(report.importedDLLs.count))"
                            ),
                            isExpanded: $allImportsExpanded
                        ) {
                            let missingSet = Set(report.missingDLLs.map { $0.lowercased() })
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(report.importedDLLs, id: \.self) { dll in
                                    let isMissing = missingSet.contains(dll.lowercased())
                                    HStack(spacing: 8) {
                                        Image(systemName: isMissing ? "exclamationmark.circle.fill" : "checkmark.circle")
                                            .font(.caption2)
                                            .foregroundStyle(isMissing ? .orange : .green)
                                        Text(dll)
                                            .font(.caption2.monospaced())
                                        Spacer()
                                        Text(isMissing ? l10n.t("未命中", "Missing") : l10n.t("已存在", "Present"))
                                            .font(.caption2)
                                            .foregroundStyle(isMissing ? .orange : .secondary)
                                    }
                                }
                            }
                            .padding(.top, 4)
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }

            Divider()
            HStack {
                Spacer()
                Button(l10n.t("关闭", "Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .frame(width: 580, height: 500)
        .task {
            runScan()
        }
    }

    @ViewBuilder
    private func recommendationRow(_ rec: PEDependencyRecommendation) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: rec.isMediaAdvisory ? "film" : "shippingbox.fill")
                .foregroundStyle(rec.isMediaAdvisory ? .blue : .orange)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(l10n.t(rec.titleZH, rec.titleEN))
                        .font(.caption.weight(.semibold))
                    BadgeChip(text: rec.dllName, tint: .secondary)
                }
                Text(l10n.t(rec.detailZH, rec.detailEN))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if let verb = rec.verb, item.runnerMode == .customWine, !item.winePrefix.isEmpty {
                Button {
                    installVerb(verb)
                } label: {
                    if installingVerb == verb {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text(l10n.t("安装中…", "Installing…"))
                        }
                    } else {
                        Label(l10n.t("一键安装", "Install"), systemImage: "arrow.down.circle.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(installingVerb != nil || service.isBusy)
            }
        }
        .padding(.vertical, 3)
    }

    private func runScan() {
        let resolvedHost = service.resolveHostPath(forPath: item.exePath, item: item) ?? item.exePath
        let containerRoot = service.containerRootPath(for: item)
        isScanning = true
        scanError = nil
        Task {
            let result: Result<PEDependencyScanReport, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try PEDependencyScanner.scan(
                        executablePath: resolvedHost,
                        containerRoot: containerRoot.isEmpty ? nil : containerRoot
                    )
                }
            }.value
            isScanning = false
            switch result {
            case .success(let res):
                report = res
            case .failure(let err):
                report = nil
                scanError = err.localizedDescription
            }
        }
    }

    private func installVerb(_ verb: String) {
        installingVerb = verb
        installBanner = nil
        Task {
            let ok = await service.runWinetricks(
                prefixPath: item.winePrefix,
                wineRoot: item.wineRoot.isEmpty ? nil : item.wineRoot,
                preset: nil,
                verbs: [verb]
            )
            installingVerb = nil
            if ok {
                installBanner = l10n.t(
                    "已完成安装 \(verb)，正在刷新依赖状态…",
                    "Installed \(verb). Refreshing dependency check…"
                )
                runScan()
            } else {
                scanError = service.lastError
            }
        }
    }
}
