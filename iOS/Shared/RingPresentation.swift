import SwiftUI

struct PhoneProviderRing: View {
    let ring: RingReading
    let settings: PhoneLinkRingSettings
    var size: CGFloat = 44
    var isStale = false

    var body: some View {
        ProviderRing(usedFraction: ring.window?.fraction,
                     glyph: ProviderGlyph(rawValue: ring.glyph),
                     fallbackName: ring.name,
                     showsRemaining: settings.showsRemaining,
                     isStale: isStale || ring.stale,
                     isBlocked: ring.blocked,
                     weeklyExhausted: ring.weeklyExhausted,
                     shutRingsWhenSpent: settings.shutRingsWhenSpent,
                     weeklyFraction: ring.weekly?.fraction,
                     weeklyRing: WeeklyRing(rawValue: settings.weeklyRing) ?? .off,
                     bandOverride: ring.window?.bandOverride.flatMap(UsageBand.init(rawValue:)))
            .phoneLinkedRingAppearance(settings)
            .scaleEffect(size / NotchLayout.ringDiameter)
            .frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityReading)
    }

    private var accessibilityReading: String {
        let term = settings.showsRemaining ? "remaining" : "used"
        let reading = ring.window?.percent(remaining: settings.showsRemaining)
            .map { "\($0) \(term)" } ?? "Usage unavailable"
        return "\(ring.name), \(reading)\(isStale || ring.stale ? ", stale" : "")"
    }

}

extension View {
    func phoneLinkedRingAppearance(_ settings: PhoneLinkRingSettings) -> some View {
        environment(\.usageWatchLimit, settings.watchLimit)
            .environment(\.usageCriticalLimit, settings.criticalLimit)
            .environment(\.colorTransitionStyle, ColorTransitionStyle(rawValue: settings.colorTransitionStyle) ?? .hardStep)
            .environment(\.codenotchAccentColor, settings.accentColor.map { Color(hex: $0) } ?? Palette.ample)
            .environment(\.weeklyRingDashed, settings.weeklyRingDashed)
            .environment(\.busyIndicatorStyle, BusyIndicatorStyle(rawValue: settings.busyIndicatorStyle ?? "") ?? .arc)
    }
}

struct PhoneRingCell: View {
    let ring: RingReading
    let settings: PhoneLinkRingSettings
    var size: CGFloat = 44
    var isStale = false
    var selected = false

    var body: some View {
        VStack(spacing: 7) {
            PhoneProviderRing(ring: ring, settings: settings, size: size, isStale: isStale)
            if settings.showsReading {
                Text(reading)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
            }
            Text(ring.name)
                .font(.caption2)
                .foregroundStyle(selected ? .white : .secondary)
                .lineLimit(1)
        }
        .frame(width: max(size + 12, 56))
        .padding(.vertical, 6)
        .background {
            if selected { RoundedRectangle(cornerRadius: 13).fill(.white.opacity(0.09)) }
        }
        .accessibilityElement(children: .combine)
    }

    private var reading: String {
        let headline = ring.window?.percent(remaining: settings.showsRemaining) ?? "—"
        if settings.showsWeeklyReading, let weekly = ring.weekly?.percent(remaining: settings.showsRemaining) {
            return "\(headline) / \(weekly)"
        }
        return headline
    }
}

struct LiveRingCard: View {
    let state: RingActivity.ContentState
    var stale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                ForEach(state.rings) { ring in
                    PhoneRingCell(ring: ring, settings: state.settings, size: state.rings.count > 4 ? 32 : 40,
                                  isStale: stale)
                }
                if state.remainingCount > 0 {
                    Text("+\(state.remainingCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let compact = state.compact, let window = compact.window {
                HStack(spacing: 5) {
                    Text(window.label).lineLimit(1)
                    if let reset = window.resetsAt, reset > max(Date.now, state.updatedAt) {
                        Text("·")
                        Text(timerInterval: state.updatedAt...reset, countsDown: true, showsHours: true)
                            .monospacedDigit()
                            .fixedSize()
                    }
                    if stale { Text("· Last reading") }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else if state.rings.isEmpty {
                Text("No usage readings").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
