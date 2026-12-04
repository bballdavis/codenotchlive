import ActivityKit
import SwiftUI
import WidgetKit

@main
struct CodeNotchLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RingActivity.self) { context in
            LiveRingCard(state: context.state, stale: context.isStale)
                .padding(14)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(RingActivity.destination(for: context.state.compact?.id))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    LiveRingCard(state: context.state, stale: context.isStale)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 4)
                }
            } compactLeading: {
                compactRing(context, size: 20)
            } compactTrailing: {
                if let percent = context.state.compact?.window?.percent(remaining: context.state.settings.showsRemaining),
                   context.state.settings.showsReading {
                    Text(percent).font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .opacity(context.isStale ? 0.55 : 1)
                } else {
                    Image(systemName: context.isStale ? "clock" : "circle.dotted")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } minimal: {
                compactRing(context, size: 19)
            }
            .widgetURL(RingActivity.destination(for: context.state.compact?.id))
        }
    }

    @ViewBuilder
    private func compactRing(_ context: ActivityViewContext<RingActivity>, size: CGFloat) -> some View {
        if let ring = context.state.compact {
            PhoneProviderRing(ring: ring, settings: context.state.settings, size: size, isStale: context.isStale)
                .environment(\.colorScheme, .dark)
        } else {
            Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        }
    }
}
