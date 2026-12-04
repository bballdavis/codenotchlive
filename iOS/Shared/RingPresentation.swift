import SwiftUI

struct PhoneProviderRing: View {
    let ring: RingReading
    let settings: PhoneLinkRingSettings
    var size: CGFloat = 44
    var isStale = false

    private var accent: Color { settings.accentColor.map { Color(hex: $0) } ?? Palette.ample }
    private var showsShutRings: Bool {
        settings.shutRingsWhenSpent && (ring.weeklyExhausted || (ring.window?.fraction ?? 0) >= 1)
    }

    var body: some View {
        let scale = size / 117
        let mainInset = scale * 7.75
        ZStack {
            Circle().strokeBorder(Palette.ringTrack, lineWidth: scale * 15.5)
            if let value = ring.window?.fraction {
                UsageRingArc(fraction: sweep(value), inset: mainInset,
                             color: color(value, override: ring.window?.bandOverride),
                             style: StrokeStyle(lineWidth: scale * 8, lineCap: .round))
            }
            if let weekly = ring.weekly?.fraction, settings.weeklyRing != "off" {
                let inset = size / 2 - scale * (settings.weeklyRing == "inside" ? 28 : 65)
                let style = StrokeStyle(lineWidth: scale * 5,
                                        lineCap: settings.weeklyRingDashed ? .butt : .round,
                                        dash: settings.weeklyRingDashed ? [scale * 11, scale * 5] : [])
                Circle().inset(by: inset).stroke(Palette.ringTrack, style: style).opacity(0.7)
                UsageRingArc(fraction: sweep(weekly), inset: inset, color: color(weekly),
                             style: style)
                    .opacity(0.8)
            }
            if let glyph = ProviderGlyph(rawValue: ring.glyph) {
                ProviderGlyphView(glyph: glyph, size: scale * 46)
            } else {
                Text(ring.name.prefix(1))
                    .font(.system(size: scale * 41, weight: .semibold))
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(.white.opacity(ring.blocked ? 0.45 : 1))
        .opacity(isStale || ring.stale ? 0.55 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityReading)
    }

    private var accessibilityReading: String {
        let term = settings.showsRemaining ? "remaining" : "used"
        let reading = ring.window?.percent(remaining: settings.showsRemaining)
            .map { "\($0) \(term)" } ?? "Usage unavailable"
        return "\(ring.name), \(reading)\(isStale || ring.stale ? ", stale" : "")"
    }

    private func sweep(_ fraction: Double) -> CGFloat {
        CGFloat(min(max(Percent.metered(fraction, showingRemaining: settings.showsRemaining), 0), 1))
    }

    private func color(_ fraction: Double, override: String? = nil) -> Color {
        if showsShutRings {
            if settings.showsRemaining { return Palette.textSecondary }
            if settings.colorTransitionStyle == "ramp" {
                return UsageBand.rampColor(for: 1, watchLimit: settings.watchLimit, accent: accent)
            }
            return UsageBand.exhausted.color(accent: accent)
        }
        if ring.blocked { return UsageBand.exhausted.color(accent: accent) }
        if let override, let band = UsageBand(rawValue: override) { return band.color(accent: accent) }
        if settings.colorTransitionStyle == "ramp" {
            return UsageBand.rampColor(for: fraction, watchLimit: settings.watchLimit, accent: accent)
        }
        return UsageBand.band(for: fraction, watchLimit: settings.watchLimit,
                              criticalLimit: settings.criticalLimit).color(accent: accent)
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
