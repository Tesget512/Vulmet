import AppKit
import Port86Kit
import SwiftUI

struct DoctorView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n

    var body: some View {
        Group {
            switch service.doctorState {
            case .loading:
                ProgressView(l10n.t("正在执行硬件探测…", "Running hardware probe…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(message):
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption)
                        .textSelection(.enabled)
                    Button(l10n.t("重新探测", "Retry")) {
                        Task { await service.refreshDoctor() }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                if let doc = service.doctorResponse {
                    Form {
                        Section {
                            HStack(spacing: 10) {
                                StatusPill(
                                    label: doc.hardware.d3d12Ready
                                        ? l10n.t("D3D12 Metal 3 就绪", "D3D12 Metal 3 Ready")
                                        : l10n.t("未就绪", "Not Ready"),
                                    ok: doc.hardware.d3d12Ready
                                )
                                Text(l10n.t(
                                    "工具 \(doc.toolVersion) · AIRCONV v\(doc.airconvVersion)",
                                    "Tool \(doc.toolVersion) · AIRCONV v\(doc.airconvVersion)"
                                ))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }

                        hostAndRuntimeSection(doc)
                        hostToolsSection(doc)
                        ForEach(doc.hardware.gpus) { gpu in
                            gpuSection(gpu)
                        }
                    }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(service.rawDoctorJSON, forType: .string)
                } label: {
                    Label(l10n.t("复制 JSON", "Copy JSON"), systemImage: "doc.on.doc")
                }
                .disabled(service.rawDoctorJSON.isEmpty)
                .help(l10n.t("复制诊断 JSON", "Copy Diagnostics JSON"))

                Button {
                    Task { await service.refreshDoctor() }
                } label: {
                    Label(l10n.t("重新探测", "Re-run Probe"), systemImage: "arrow.clockwise")
                }
                .disabled(service.isBusy)
                .help(l10n.t("重新探测硬件与依赖", "Re-run Hardware Probe"))
            }
        }
    }

    private func hostAndRuntimeSection(_ doc: DoctorResponse) -> some View {
        Section(l10n.t("主机平台、Wine 引擎与内置运行时", "Host Platform, Wine Engines & Embedded Runtime")) {
            LabeledContent(l10n.t("处理器 / 架构", "CPU / Arch")) {
                Text("\(doc.hardware.host.cpuBrand) (\(doc.hardware.host.arch)) · \(hostExecutionLabel(doc.hardware.host.procTranslated))")
                    .font(.caption)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent(l10n.t("macOS 版本", "macOS")) {
                Text(doc.hardware.host.osVersionString)
                    .font(.caption)
            }
            LabeledContent("CrossOver") {
                Text(doc.crossover.installed
                     ? "\(doc.crossover.path ?? "") (v\(doc.crossover.version ?? "?"), \(l10n.t("本体未修改", "untouched")))"
                     : l10n.t("未检测到", "Not detected"))
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent(l10n.t("独立 Wine 引擎", "Standalone Wine")) {
                Text(doc.wineEngines.isEmpty
                     ? l10n.t("未检测到", "None detected")
                     : doc.wineEngines.map { "\($0.name) (v\($0.version))" }.joined(separator: ", "))
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent(l10n.t("内置运行时", "Embedded Runtime")) {
                Text(doc.runtime.ok
                     ? "\(doc.runtime.runtimeDir ?? "") [\(l10n.t("校验通过", "Verified"))]"
                     : (doc.runtime.error ?? l10n.t("无效", "Invalid")))
                    .font(.caption2.monospaced())
                    .foregroundStyle(doc.runtime.ok ? Color.secondary : Color.red)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            LabeledContent(l10n.t("着色器缓存", "Shader Cache")) {
                Text(l10n.t(
                    "\(doc.shaderCache.exeCount) 个目标 · 共 \(formatByteCount(doc.shaderCache.totalBytes))",
                    "\(doc.shaderCache.exeCount) targets · \(formatByteCount(doc.shaderCache.totalBytes))"
                ))
                .font(.caption)
            }
        }
    }

    private func hostToolsSection(_ doc: DoctorResponse) -> some View {
        Section(l10n.t("环境工具依赖体检 (Homebrew / Winetricks)", "Host CLI Dependencies (Homebrew / Winetricks)")) {
            if let tools = doc.hostTools {
                ForEach(tools.all) { tool in
                    HStack(spacing: 8) {
                        StatusPill(
                            label: tool.found ? l10n.t("就绪", "Ready") : l10n.t("缺失", "Missing"),
                            ok: tool.found
                        )
                        Text(tool.name)
                            .font(.caption.weight(.semibold))
                            .frame(width: 90, alignment: .leading)
                        if let p = tool.path, !p.isEmpty {
                            Text(p)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text(l10n.t("未安装，建议终端执行：\(tool.installHint)", "Not installed. Run: \(tool.installHint)"))
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Spacer()
                        if !tool.found {
                            Button(l10n.t("复制命令", "Copy Cmd")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(tool.installHint, forType: .string)
                            }
                            .controlSize(.mini)
                        }
                    }
                }
            } else {
                Text(l10n.t("当前内置 gptk-x86 未返回工具依赖详情，请尝试重新探测。", "Host tool probe details unavailable."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func gpuSection(_ gpu: GPUInfo) -> some View {
        Section {
            HStack(spacing: 8) {
                Text(gpu.name)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(gpu.vendorIdHex):\(gpu.deviceIdHex)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                StatusPill(
                    label: gpu.d3d12Summary.ready ? gpu.d3d12Summary.metalPath : l10n.t("不兼容", "Incompatible"),
                    ok: gpu.d3d12Summary.ready
                )
            }

            DisclosureGroup(
                l10n.t("查看技术细节与驱动约束", "Technical Details & Driver Constraints")
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    CompactInfoRow(
                        label: l10n.t("显存模型", "Memory Model"),
                        value: "\(gpu.d3d12Summary.memoryModel) · \(l10n.t("工作集", "Working Set")) \(formatByteCount(gpu.recommendedMaxWorkingSetSize)) · \(l10n.t("单缓冲区上限", "Max Buffer")) \(formatByteCount(gpu.maxBufferLength))"
                    )
                    CompactInfoRow(
                        label: l10n.t("常驻策略", "Residency Strategy"),
                        value: gpu.d3d12Summary.residencyStrategy
                    )
                    CompactInfoRow(
                        label: l10n.t("DXR 光追层级", "DXR Tier"),
                        value: gpu.d3d12Summary.dxrTier
                    )
                    CompactInfoRow(
                        label: "MetalFX",
                        value: l10n.t(
                            "空间超分 (Spatial): \(yn(gpu.metalfx.spatialScaler)) · 时序超分 (Temporal): \(yn(gpu.metalfx.temporalScaler))",
                            "Spatial: \(yn(gpu.metalfx.spatialScaler)) · Temporal: \(yn(gpu.metalfx.temporalScaler))"
                        )
                    )
                    CompactInfoRow(
                        label: "MTLBinaryArchive",
                        value: gpu.binaryArchive.supported
                            ? l10n.t("支持", "Supported")
                            : gpu.binaryArchive.error
                    )
                    CompactInfoRow(
                        label: l10n.t("Metal 家族特性", "Metal Families"),
                        value: "Mac2=\(yn(gpu.families.mac2)) Metal3=\(yn(gpu.families.metal3)) Common3=\(yn(gpu.families.common3)) Apple7=\(yn(gpu.families.apple7)) Metal4=\(yn(gpu.families.metal4))",
                        monospaced: true
                    )

                    if !gpu.d3d12Summary.advisories.isEmpty {
                        Divider()
                        Text(l10n.t("已验证的驱动约束与适配说明：", "Verified Driver Constraints & Workarounds:"))
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ForEach(gpu.d3d12Summary.advisories, id: \.self) { note in
                            Text("• \(note)")
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption)
        }
    }

    private func yn(_ b: Bool) -> String {
        b ? l10n.t("是", "Yes") : l10n.t("否", "No")
    }

    private func hostExecutionLabel(_ procTranslated: Int) -> String {
        switch HostExecutionMode(procTranslated: procTranslated) {
        case .native:
            return l10n.t("原生 x86_64", "Native x86_64")
        case .translated:
            return l10n.t("Rosetta 转译", "Rosetta translated")
        }
    }
}
