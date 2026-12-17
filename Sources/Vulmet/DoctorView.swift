import AppKit
import VulmetKit
import SwiftUI

/// Host hardware, Wine runtime, and live Win64 graphics/audio capability diagnostics view.
struct DoctorView: View {
    @ObservedObject var service: BackendService
    @EnvironmentObject var l10n: L10n

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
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
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()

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
                            let badge = graphicsBadge(for: doc)
                            HStack(spacing: 10) {
                                StatusPill(
                                    label: l10n.t(badge.zhLabel, badge.enLabel),
                                    ok: badge.ok
                                )
                                Text(l10n.t(badge.zhSubtitle, badge.enSubtitle))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }

                        win64ContainerProbeSection()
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
        }
        .onAppear {
            syncProbePrefixAndRefreshAudio()
        }
        .onRouteActiveChange { isActive in
            if isActive {
                syncProbePrefixAndRefreshAudio()
            }
        }
        .onChange(of: service.prefixes.map(\.path)) { _, _ in
            syncProbePrefixAndRefreshAudio()
        }
    }

    private func syncProbePrefixAndRefreshAudio() {
        let validPaths = Set(service.prefixes.map(\.path))
        let current = service.win64ProbePrefixPath
        if current.isEmpty || !validPaths.contains(current) {
            let fallback: String
            if !service.selectedPrefixPath.isEmpty && validPaths.contains(service.selectedPrefixPath) {
                fallback = service.selectedPrefixPath
            } else {
                fallback = service.prefixes.first?.path ?? ""
            }
            if service.win64ProbePrefixPath != fallback {
                service.win64ProbePrefixPath = fallback
            }
        }
        service.refreshPrefixAudioHealth(prefixPath: service.win64ProbePrefixPath)
    }

    @ViewBuilder
    // MARK: - Live Win64 Container Probe

    private func win64ContainerProbeSection() -> some View {
        Section(l10n.t("容器图形与音频实测探针（Win64 内部回读）", "Container Graphics & Audio Probe (Win64 In-Prefix)")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Picker(l10n.t("目标容器", "Container"), selection: Binding(
                        get: { service.win64ProbePrefixPath },
                        set: { newPath in
                            guard service.win64ProbePrefixPath != newPath else { return }
                            service.win64ProbePrefixPath = newPath
                            service.refreshPrefixAudioHealth(prefixPath: newPath)
                        }
                    )) {
                        if service.prefixes.isEmpty {
                            Text(l10n.t("暂无 Wine 容器", "No Wine Containers")).tag("")
                        }
                        ForEach(service.prefixes) { p in
                            Text(p.name).tag(p.path)
                        }
                    }
                    .frame(minWidth: 165, idealWidth: 220, maxWidth: 260)

                    Picker(l10n.t("图形后端", "Backend"), selection: $service.win64ProbeBackend) {
                        ForEach([GraphicsBackend.accelvk, .wineNative, .dxvk, .d3dmetal], id: \.self) { b in
                            Text(b.title(l10n)).tag(b)
                        }
                    }
                    .frame(minWidth: 215, idealWidth: 235, maxWidth: 270)

                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    Spacer(minLength: 0)

                    if !service.win64ProbeRawJSON.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(service.win64ProbeRawJSON, forType: .string)
                        } label: {
                            Label(l10n.t("复制探针 JSON", "Copy Probe JSON"), systemImage: "doc.on.doc")
                        }
                        .controlSize(.small)
                    }

                    Button {
                        Task {
                            await service.runWin64GraphicsProbe(
                                prefixPath: service.win64ProbePrefixPath,
                                backend: service.win64ProbeBackend
                            )
                        }
                    } label: {
                        if service.isRunningWin64Probe {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(l10n.t("探测中…", "Probing…"))
                            }
                        } else {
                            Label(l10n.t("运行 Win64 探针", "Run Win64 Probe"), systemImage: "waveform.path.ecg")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(service.isRunningWin64Probe || service.win64ProbePrefixPath.isEmpty)
                }

                if let audioHealth = service.prefixAudioHealth, !audioHealth.isHealthy {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: "speaker.slash.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t(
                                "检测到容器音频配置异常（可能导致无声）",
                                "Container audio configuration issue detected (may cause silence)"
                            ))
                            .font(.caption.bold())
                            Text(audioHealthSummaryText(audioHealth))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await service.repairPrefixAudio(prefixPath: audioHealth.prefixPath) }
                        } label: {
                            Label(l10n.t("修复音频", "Repair Audio"), systemImage: "wrench.and.screwdriver")
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                }

                if let msg = service.audioRepairStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let err = service.win64ProbeError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                }

                if let report = service.win64ProbeReport {
                    Divider()
                    win64ProbeResultBody(report)
                }
            }
        }
    }

    @ViewBuilder
    private func win64ProbeResultBody(_ report: Win64GraphicsProbeReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusPill(
                    label: report.d3d12.available
                        ? "D3D12 FL \(report.d3d12.maxSupportedFeatureLevel ?? "?") · SM \(report.d3d12.highestShaderModel ?? "?")"
                        : l10n.t("D3D12 不可用", "D3D12 Unavailable"),
                    ok: report.d3d12.available
                )
                if report.vulkan.available {
                    StatusPill(
                        label: "Vulkan \(report.vulkan.apiVersion ?? "?") · \(report.vulkan.driverName ?? "?") (\(report.vulkan.deviceExtensionCount ?? 0) ext)",
                        ok: true
                    )
                }
                let xaudioHealthy = (report.audio.xaudio29Ok ?? true) && (report.audio.xaudio27Ok ?? true) && report.audio.mmdevapiOk
                StatusPill(
                    label: xaudioHealthy
                        ? l10n.t("音频就绪", "Audio Ready")
                        : l10n.t("XAudio2 异常", "XAudio2 Broken"),
                    ok: xaudioHealthy
                )
                Spacer()
            }

            CompactInfoRow(
                label: l10n.t("Windows / Wine 版本", "Windows / Wine"),
                value: "\(report.os.major).\(report.os.minor).\(report.os.build) · Wine \(report.os.wineVersion ?? "?")"
            )

            if report.d3d12.available {
                CompactInfoRow(
                    label: "D3D12 Core",
                    value: "FL=\(report.d3d12.maxSupportedFeatureLevel ?? "?") · SM \(report.d3d12.highestShaderModel ?? "?") · ResBind=\(report.d3d12.resourceBindingTier ?? 0) · Tiled=\(report.d3d12.tiledResourcesTier ?? 0) · ROV=\(yn(report.d3d12.rovsSupported ?? false))",
                    monospaced: true
                )
                CompactInfoRow(
                    label: "D3D12 Tiers",
                    value: "ConsRast=\(report.d3d12.conservativeRasterizationTier ?? 0) · VSR=\(report.d3d12.variableShadingRateTier ?? 0)(tile=\(report.d3d12.shadingRateImageTileSize ?? 0)) · Mesh=\(report.d3d12.meshShaderTier ?? 0) · RT=\(report.d3d12.raytracingTier ?? 0)",
                    monospaced: true
                )
                if let cacheText = report.d3d12.shaderCacheFlagsText {
                    CompactInfoRow(
                        label: "D3D12 ShaderCache",
                        value: cacheText,
                        monospaced: true
                    )
                }
            } else if let err = report.d3d12.error {
                CompactInfoRow(label: "D3D12", value: err)
            }

            if report.vulkan.available {
                CompactInfoRow(
                    label: "Vulkan Driver",
                    value: "\(report.vulkan.deviceName ?? "?") · \(report.vulkan.driverName ?? "?") (\(report.vulkan.driverInfo ?? "?"))"
                )
                CompactInfoRow(
                    label: l10n.t("Vulkan 过滤后扩展", "Wine Vulkan Caps"),
                    value: "ext=\(report.vulkan.deviceExtensionCount ?? 0) · sparse=\(yn(report.vulkan.sparseBinding ?? false)) · mesh/task=\(yn(report.vulkan.meshShader ?? false))/\(yn(report.vulkan.taskShader ?? false)) · VSR=\(yn(report.vulkan.fragmentShadingRate ?? false)) · ROV=\(yn(report.vulkan.fragmentShaderInterlock ?? false)) · RT=\(yn(report.vulkan.rayTracingPipeline ?? false))",
                    monospaced: true
                )
            }

            CompactInfoRow(
                label: "D3D11 / OpenGL",
                value: "D3D11=\(report.d3d11.maxFeatureLevel ?? "N/A") · GL=\(report.opengl.version ?? "N/A") (\(report.opengl.renderer ?? "N/A"))"
            )

            CompactInfoRow(
                label: l10n.t("音频链路", "Audio Pipeline"),
                value: "WinMM=\(report.audio.waveOutNumDevs) · MMDevAPI=\(report.audio.activeRenderEndpoints) (\(report.audio.defaultRenderEndpoint ?? "none")) · XAudio2_9=\(report.audio.xaudio29Ok == true ? "OK" : "BROKEN") · XAudio2_7=\(report.audio.xaudio27Ok == true ? "OK" : "FAILED")"
            )

            DisclosureGroup(l10n.t("已加载 DLL 与生效环境变量", "Loaded Modules & Active Environment")) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.modules) { mod in
                        CompactInfoRow(
                            label: mod.name,
                            value: formatModuleDetail(mod),
                            monospaced: true
                        )
                    }
                    Divider()
                    ForEach(["VKD3D_CONFIG", "VKD3D_FEATURE_LEVEL", "MESA_SHADER_CACHE_DIR", "VKD3D_SHADER_CACHE_PATH", "DRIRC_CONFIGDIR", "WINEDLLOVERRIDES"], id: \.self) { key in
                        let val = report.environment[key] ?? nil
                        CompactInfoRow(
                            label: key,
                            value: val ?? "<unset>",
                            monospaced: true
                        )
                    }
                }
                .padding(.top, 4)
            }
            .font(.caption)
        }
    }

    private func formatModuleDetail(_ mod: Win64ProbeModuleInfo) -> String {
        guard mod.loaded else { return "NOT LOADED" }
        var tags: [String] = []
        if mod.isVkd3dProton { tags.append("vkd3d-proton") }
        if mod.hasAllowFlWithoutSparse { tags.append("vulmet:allow_fl_without_sparse") }
        if mod.isDxvk { tags.append("DXVK") }
        if mod.isWineBuiltin { tags.append("Wine-builtin") }
        let tagSuffix = tags.isEmpty ? "" : " [\(tags.joined(separator: ", "))]"
        return "\(mod.path ?? "?") (\(formatByteCount(mod.fileSize)))\(tagSuffix)"
    }

    private func audioHealthSummaryText(_ health: PrefixAudioHealth) -> String {
        var parts: [String] = []
        if health.hasDisabledOrInvalidDriver {
            parts.append(l10n.t(
                "Wine Audio 驱动被设为 \"\(health.driverSetting ?? "")\"（非 coreaudio）",
                "Wine Audio driver is set to \"\(health.driverSetting ?? "")\" (not coreaudio)"
            ))
        }
        if !health.brokenNativeAudioOverrides.isEmpty {
            parts.append(l10n.t(
                "检测到 \(health.brokenNativeAudioOverrides.count) 条 winetricks faudio 强制 native 覆写（破坏 XAudio2_9 与 32 位音频）",
                "Found \(health.brokenNativeAudioOverrides.count) winetricks faudio strict-native override(s) breaking XAudio2_9 & 32-bit audio"
            ))
        }
        return parts.joined(separator: "；")
    }

    // MARK: - Host Environment & GPU Capabilities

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
            LabeledContent(l10n.t("独立 Wine 引擎", "Standalone Wine")) {
                Text(doc.wineEngines.isEmpty
                     ? l10n.t("未检测到", "None detected")
                     : doc.wineEngines.map { engine in
                         let formatted = DoctorPresentation.formatEngineVersion(engine.version)
                         return formatted.isEmpty ? engine.name : "\(engine.name) (\(formatted))"
                     }.joined(separator: ", "))
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent(l10n.t("D3DMetal-x86 运行时", "D3DMetal-x86 Runtime")) {
                Text(doc.runtime.ok
                     ? "\(doc.runtime.runtimeDir ?? "") [\(l10n.t("校验通过", "Verified"))]"
                     : l10n.t("未安装（可选，可在图形转译层下载）", "Not installed (optional — download in Graphics Layers)"))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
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

    private func graphicsBadge(for doc: DoctorResponse) -> DoctorGraphicsBadge {
        let d3dMetalInstalled = doc.runtime.ok
            || doc.graphicsLayers.first(where: { $0.kind == "d3dmetal" })?.installed == true
        let accelVKInstalled = doc.graphicsLayers.first(where: { $0.kind == ManagedLayerKind.accelvk.rawValue })?.installed == true
        let nvidiaNVKReady = doc.graphicsLayers.first(where: { $0.kind == ManagedLayerKind.nvidiaNVK.rawValue })?.installed == true
        let dxvkInstalled = doc.graphicsLayers.first(where: { $0.kind == "dxvk" })?.installed == true
        let dxmtInstalled = doc.graphicsLayers.first(where: { $0.kind == "dxmt" })?.installed == true
        return DoctorPresentation.graphicsBadge(
            hardwareD3D12Ready: doc.hardware.d3d12Ready,
            d3dMetalInstalled: d3dMetalInstalled,
            accelVKInstalled: accelVKInstalled,
            dxvkInstalled: dxvkInstalled,
            dxmtInstalled: dxmtInstalled,
            toolVersion: doc.toolVersion,
            airconvVersion: doc.airconvVersion,
            nvidiaNVKReady: nvidiaNVKReady
        )
    }

    private func hostToolsSection(_ doc: DoctorResponse) -> some View {
        let rows = DoctorPresentation.capabilityRows(
            winetricksPath: doc.hostTools?.winetricks.path,
            cabextractPath: doc.hostTools?.cabextract.path
        )
        return Section(l10n.t("运行库与环境能力体检", "Runtime & Host Tool Capabilities")) {
            ForEach(rows) { row in
                HStack(spacing: 8) {
                    StatusPill(
                        label: l10n.t(row.zhStatus, row.enStatus),
                        ok: row.ok || !row.isOptional
                    )
                    Text(row.name)
                        .font(.caption.weight(.semibold))
                        .frame(width: 112, alignment: .leading)
                    Text(l10n.t(row.zhDetail, row.enDetail))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer()
                    if let cmd = row.copyCommand, !cmd.isEmpty {
                        Button(l10n.t("复制命令", "Copy Cmd")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(cmd, forType: .string)
                        }
                        .controlSize(.mini)
                    }
                }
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
