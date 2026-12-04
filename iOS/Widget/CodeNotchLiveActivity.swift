import ActivityKit
import SwiftUI
import WidgetKit

@main
struct CodeNotchLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RingActivity.self) { context in
            // The same card as the expanded island: the notch hanging from a
            // black band along the top, on the backdrop or on glass. Glass is
            // the lock screen's own, through a clear tint.
            LiveNotchCard(state: context.state, stale: context.isStale, place: .lockScreen)
                .activityBackgroundTint(context.state.surface == .glass ? .clear : .black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(RingActivity.destination(for: context.state.compact?.id))
        } dynamicIsland: { context in
            DynamicIsland {
                // The lock screen's card, filling the island: the notch hangs
                // from the island's rim with the camera in its top.
                DynamicIslandExpandedRegion(.bottom) {
                    LiveNotchCard(state: context.state, stale: context.isStale, place: .island)
                }
            } compactLeading: {
                compactRing(context.state.compact, context, size: Self.islandRing)
            } compactTrailing: {
                if let secondary = context.state.secondary {
                    compactRing(secondary, context, size: Self.islandRing)
                } else if let percent = context.state.compact?.window?.percent(remaining: context.state.settings.showsRemaining),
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
                compactRing(context.state.compact, context, size: 24)
            }
            .contentMargins(.horizontal, 0, for: .expanded)
            .contentMargins(.bottom, 0, for: .expanded)
            .widgetURL(RingActivity.destination(for: context.state.compact?.id))
        }
    }

    /// Most of the island's height, as a ring in the notch fills its depth.
    private static let islandRing: CGFloat = 28

    @ViewBuilder
    private func compactRing(_ ring: RingReading?, _ context: ActivityViewContext<RingActivity>,
                             size: CGFloat) -> some View {
        if let ring {
            PhoneProviderRing(ring: ring, settings: context.state.settings, size: size, isStale: context.isStale)
                .environment(\.colorScheme, .dark)
        } else {
            Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        }
    }
}
