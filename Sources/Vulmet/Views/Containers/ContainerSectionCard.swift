import VulmetKit
import SwiftUI

struct ContainerSectionCard<HeaderAccessory: View, Content: View>: View {
    let title: String?
    let subtitle: String?
    let systemImage: String?
    let isDestructive: Bool
    private let headerAccessory: HeaderAccessory
    private let content: Content

    init(
        title: String? = nil,
        subtitle: String? = nil,
        systemImage: String? = nil,
        isDestructive: Bool = false,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.headerAccessory = headerAccessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || HeaderAccessory.self != EmptyView.self {
                HStack(alignment: .center, spacing: 8) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isDestructive ? Color.red : Color.accentColor)
                            .frame(width: 18, alignment: .center)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if let title {
                            Text(title)
                                .font(.headline)
                                .foregroundStyle(isDestructive ? Color.red : Color.primary)
                        }
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    headerAccessory
                }
            }

            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDestructive ? Color.red.opacity(0.045) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isDestructive ? Color.red.opacity(0.28) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
    }
}

extension ContainerSectionCard where HeaderAccessory == EmptyView {
    init(
        title: String? = nil,
        subtitle: String? = nil,
        systemImage: String? = nil,
        isDestructive: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            systemImage: systemImage,
            isDestructive: isDestructive,
            headerAccessory: { EmptyView() },
            content: content
        )
    }
}

struct ContainerLabeledRow<Content: View>: View {
    let label: String
    let subtitle: String?
    private let content: Content

    init(
        _ label: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.label = label
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)

            content
        }
        .padding(.vertical, 2)
    }
}

/// Plain non-animated disclosure trigger to avoid SwiftUI/AppKit Form & DisclosureGroup layout deadlocks.
struct ContainerDisclosureSection<Content: View>: View {
    let title: String
    let subtitle: String?
    let systemImage: String?
    @Binding var isExpanded: Bool
    private let content: () -> Content

    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self._isExpanded = isExpanded
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12, alignment: .center)
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 16, alignment: .center)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isButton)

            if isExpanded {
                content()
            }
        }
    }
}

/// Wrapping horizontal layout so action bars never clip or overlap on narrower windows.
struct ContainerFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    struct Cache {
        var itemSizes: [FlowItemSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(itemSizes: measure(subviews))
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.itemSizes = measure(subviews)
    }

    private func measure(_ subviews: Subviews) -> [FlowItemSize] {
        subviews.map { subview in
            let size = subview.sizeThatFits(.unspecified)
            return FlowItemSize(width: Double(size.width), height: Double(size.height))
        }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        if cache.itemSizes.count != subviews.count {
            cache.itemSizes = measure(subviews)
        }
        let result = ContainerFlowLayoutPlanner.layout(
            itemSizes: cache.itemSizes,
            maxWidth: proposal.width.map(Double.init),
            horizontalSpacing: Double(horizontalSpacing),
            verticalSpacing: Double(verticalSpacing)
        )
        return CGSize(width: result.totalWidth, height: result.totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        if cache.itemSizes.count != subviews.count {
            cache.itemSizes = measure(subviews)
        }
        let result = ContainerFlowLayoutPlanner.layout(
            itemSizes: cache.itemSizes,
            maxWidth: Double(bounds.width),
            horizontalSpacing: Double(horizontalSpacing),
            verticalSpacing: Double(verticalSpacing)
        )
        for (subview, placement) in zip(subviews, result.placements) {
            subview.place(
                at: CGPoint(
                    x: bounds.minX + CGFloat(placement.x),
                    y: bounds.minY + CGFloat(placement.y)
                ),
                proposal: ProposedViewSize(
                    width: CGFloat(placement.width),
                    height: CGFloat(placement.height)
                )
            )
        }
    }
}

struct ContainerLinkedAppsCard: View {
    @ObservedObject var service: BackendService
    @ObservedObject var store: LibraryStore
    let items: [LibraryItem]
    @EnvironmentObject var l10n: L10n

    var body: some View {
        ContainerSectionCard(
            title: l10n.t("关联应用 (\(items.count))", "Linked Apps (\(items.count))"),
            systemImage: "square.grid.2x2"
        ) {
            if items.isEmpty {
                Text(l10n.t("此容器暂无关联应用。", "No apps use this container yet."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider()
                        }
                        HStack(spacing: 10) {
                            LibraryItemIcon(item: item, size: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(item.graphicsBackend.title(l10n))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            ContainerLinkedAppActionButton(
                                service: service,
                                store: store,
                                sessionStatus: service.sessionLogStore.status,
                                item: item
                            )
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

private struct ContainerLinkedAppActionButton: View {
    let service: BackendService
    let store: LibraryStore
    @ObservedObject var sessionStatus: SessionStatusStore
    let item: LibraryItem
    @EnvironmentObject private var l10n: L10n

    var body: some View {
        if sessionStatus.isItemRunning(item.id) {
            Button(l10n.t("停止", "Stop"), role: .destructive) {
                Task { await service.forceStopLibraryItem(item) }
            }
        } else {
            Button(l10n.t("启动", "Launch")) {
                service.launchLibraryItem(item, store: store)
            }
        }
    }
}
