import SwiftUI
import WidgetKit

@main
struct WherebookWidgets: WidgetBundle {
    var body: some Widget {
        RecordingActivityWidget()
    }
}

/// The Live Activity shown while recording "down to the path taken" (Lock Screen and Dynamic Island)
struct RecordingActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("今日の移動", systemImage: Self.symbol)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    DistanceText(context: context)
                        .font(.title.bold())
                }
                Spacer()
                StatusView(context: context)
            }
            .padding()
            .widgetURL(RecordingActivityLink.today.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("今日の移動")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        DistanceText(context: context)
                            .font(.title2.bold())
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StatusView(context: context)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Link(destination: RecordingActivityLink.today.url) {
                            Label("地図", systemImage: "map")
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(.fill.secondary, in: Capsule())
                        }
                        Link(destination: RecordingActivityLink.settings.url) {
                            Label("設定", systemImage: "gearshape")
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(.fill.secondary, in: Capsule())
                        }
                    }
                    .font(.subheadline)
                }
            } compactLeading: {
                Image(systemName: Self.symbol)
                    .foregroundStyle(.blue)
                    .accessibilityLabel("移動を記録中")
            } compactTrailing: {
                DistanceText(context: context)
                    .font(.caption.bold())
            } minimal: {
                Image(systemName: Self.symbol)
                    .foregroundStyle(.blue)
                    .accessibilityLabel("移動を記録中")
            }
            .widgetURL(RecordingActivityLink.today.url)
        }
    }

    private static let symbol = "point.topleft.down.to.point.bottomright.curvepath"
}

/// Today's distance. The content goes stale at midnight, when nothing has been recorded for the new day yet
private struct DistanceText: View {
    let context: ActivityViewContext<RecordingActivityAttributes>

    var body: some View {
        Text(verbatim: context.isStale ? "0 m" : context.state.distanceText)
            .monospacedDigit()
    }
}

private struct StatusView: View {
    let context: ActivityViewContext<RecordingActivityAttributes>

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(context.state.isStationary ? "止まっています" : "移動中")
                .font(.subheadline)
            if let last = context.state.lastRecorded, !context.isStale {
                Text(last, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("最後の記録 \(Text(last, style: .time))"))
            }
        }
    }
}
