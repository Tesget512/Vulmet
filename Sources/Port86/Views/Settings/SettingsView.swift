import Port86Kit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    @EnvironmentObject var l10n: L10n

    @State private var section: SettingsSection = .general

    var body: some View {
        Group {
            switch section {
            case .general:
                GeneralSettingsView(service: service, store: store) { next in
                    section = next
                }
            case .engines:
                EngineSettingsView(service: service)
            case .layers:
                LayerSettingsView(service: service, store: store)
            case .cache:
                CacheView(service: service)
            case .diagnostics:
                DoctorView(service: service)
            }
        }
        .navigationTitle(l10n.t("设置", "Settings"))
        .navigationSubtitle(sectionTitle(section))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $section) {
                    Text(l10n.t("通用", "General")).tag(SettingsSection.general)
                    Text(l10n.t("Wine 引擎", "Wine Engines")).tag(SettingsSection.engines)
                    Text(l10n.t("图形转译层", "Graphics Layers")).tag(SettingsSection.layers)
                    Text(l10n.t("着色器缓存", "Shader Cache")).tag(SettingsSection.cache)
                    Text(l10n.t("硬件诊断", "Diagnostics")).tag(SettingsSection.diagnostics)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 560)
            }
        }
        .onChange(of: service.requestedSettingsSection) { _, requested in
            if let requested {
                section = requested
                service.requestedSettingsSection = nil
            }
        }
        .onAppear {
            if let requested = service.requestedSettingsSection {
                section = requested
                service.requestedSettingsSection = nil
            }
        }
    }

    private func sectionTitle(_ section: SettingsSection) -> String {
        switch section {
        case .general: l10n.t("通用", "General")
        case .engines: l10n.t("Wine 引擎", "Wine Engines")
        case .layers: l10n.t("图形转译层", "Graphics Layers")
        case .cache: l10n.t("着色器缓存", "Shader Cache")
        case .diagnostics: l10n.t("硬件诊断", "Diagnostics")
        }
    }
}
