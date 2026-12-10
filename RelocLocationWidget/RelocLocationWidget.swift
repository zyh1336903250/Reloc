import ActivityKit
import SwiftUI
import WidgetKit

@main
struct RelocLocationWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LocationActivityAttributes.self) { context in
            let presentation = LocationPresentation(context)
            HStack(spacing: 12) {
                presentation.icon
                    .padding(8)
                    .background(.black, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Reloc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: presentation.title)
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .widgetURL(statusURL)
        } dynamicIsland: { context in
            let presentation = LocationPresentation(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        presentation.icon.accessibilityHidden(true)
                        Text(verbatim: presentation.title)
                            .font(.headline)
                            .foregroundStyle(presentation.color)
                    }
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                presentation.icon.accessibilityLabel(Text(verbatim: presentation.title))
            } compactTrailing: {
                Image(systemName: presentation.detailSymbol)
                    .foregroundStyle(presentation.color)
                    .accessibilityHidden(true)
            } minimal: {
                presentation.icon.accessibilityLabel(Text(verbatim: presentation.title))
            }
            .keylineTint(presentation.color)
            .widgetURL(statusURL)
        }
    }

    private let statusURL = URL(string: "reloc://status")
}

private struct LocationPresentation {
    private let status: LocationActivityAttributes.ContentState.Status
    let title: String

    init(_ context: ActivityViewContext<LocationActivityAttributes>) {
        status = context.state.status
        title = context.state.statusText
    }

    var color: Color { status == .unavailable ? .yellow : .cyan }

    var icon: some View {
        Image(systemName: status == .unavailable ? "exclamationmark.triangle.fill" : "location.fill")
            .foregroundStyle(color)
    }

    var detailSymbol: String {
        switch status {
        case .acquiring: return "ellipsis"
        case .active: return "checkmark"
        case .unavailable: return "exclamationmark"
        }
    }
}
