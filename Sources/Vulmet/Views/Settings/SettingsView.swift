import VulmetKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var service: BackendService
    let store: LibraryStore
    @Binding var section: SettingsSection
    @EnvironmentObject var l10n: L10n

    @State private var mountState: RouteMountState<SettingsSection>

    init(
        service: BackendService,
        store: LibraryStore,
        section: Binding<SettingsSection>
    ) {
        self.service = service
        self.store = store
        self._section = section
        _mountState = State(initialValue: RouteMountState(initialRoute: section.wrappedValue))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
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
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(.bar)

            Divider()

            AppKitRouteDeck(activeRoute: section, l10n: l10n) { activeSection in
                switch activeSection {
                case .general:
                    AnyView(GeneralSettingsView(service: service, store: store) { next in
                        section = next
                    })
                case .engines:
                    AnyView(EngineSettingsView(service: service, store: store))
                case .layers:
                    AnyView(LayerSettingsView(service: service, store: store))
                case .cache:
                    AnyView(CacheView(service: service))
                case .diagnostics:
                    AnyView(DoctorView(service: service))
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: section) { _, next in
            mountState.select(next)
        }
        .onChange(of: service.requestedSettingsSection) { _, requested in
            if let requested {
                section = requested
                mountState.select(requested)
                service.requestedSettingsSection = nil
            }
        }
        .onAppear {
            if let requested = service.requestedSettingsSection {
                section = requested
                mountState.select(requested)
                service.requestedSettingsSection = nil
            } else {
                mountState.select(section)
            }
        }
    }
}
