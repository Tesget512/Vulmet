import Port86Kit
import SwiftUI

struct GeneralSettingsView: View {
    @ObservedObject var service: BackendService
    let onSelectSection: (SettingsSection) -> Void
    @EnvironmentObject private var l10n: L10n

    private var supportPath: String {
        Port86Paths.supportDirectory().path
    }

    private var airconvLabel: String {
        if let ver = service.doctorResponse?.airconvVersion {
            return "D3DMetal-x86 · AIRCONV v\(ver)"
        }
        return "D3DMetal-x86 · AIRCONV v137"
    }

    var body: some View {
        Form {
            Section(l10n.t("界面与语言", "Interface & Language")) {
                Picker(l10n.t("界面语言", "Interface Language"), selection: $l10n.language) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.segmented)

                Text(l10n.t(
                    "切换界面语言会立即生效，并在启动 Steam 时自动同步客户端显示语言。",
                    "Applies immediately across Port86 and synchronizes Steam client language on launch."
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section(l10n.t("运行环境", "Runtime Environment")) {
                LabeledContent(l10n.t("目标平台", "Platform")) {
                    Text("macOS 26 x86_64 · Metal 3")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                LabeledContent(l10n.t("内置图形运行时", "Built-in Graphics Runtime")) {
                    Text(airconvLabel)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                LabeledContent(l10n.t("默认 Wine 引擎", "Default Wine Engine")) {
                    HStack(spacing: 8) {
                        if let preferred = service.preferredWineEngine {
                            Text("\(preferred.name) v\(preferred.version)")
                                .font(.caption)
                                .foregroundStyle(.primary)
                        } else {
                            Text(l10n.t("未安装", "Not Installed"))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        Button(l10n.t("管理…", "Manage…")) {
                            onSelectSection(.engines)
                        }
                        .controlSize(.small)
                    }
                }

                LabeledContent(l10n.t("APFS 容器模板", "APFS Container Templates")) {
                    Text(l10n.t(
                        "\(service.containerTemplateCount) 个已就绪模板",
                        "\(service.containerTemplateCount) ready template(s)"
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Section(l10n.t("数据目录", "Data Storage")) {
                LabeledContent(l10n.t("Port86 数据根", "Port86 Data Root")) {
                    HStack(spacing: 8) {
                        Text(supportPath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button(l10n.t("在访达中显示", "Reveal")) {
                            service.revealInFinder(path: supportPath)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
