import SwiftUI

enum UsageNotchEdge: String, CaseIterable {
    case top, bottom

    var title: LocalizedStringKey { self == .top ? "Top" : "Bottom" }
    var notchEdge: NotchEdge { self == .top ? .top : .bottom }
}

enum UsageDashboardLayout {
    static let gutter: CGFloat = 20
    static let cardGap: CGFloat = 12
    private static let minimumCardWidth = NotchLayout.cardWidth
    private static let maximumCardWidth: CGFloat = 500

    static func detailColumns(width: CGFloat, count: Int, accessibilitySize: Bool) -> (count: Int, width: CGFloat) {
        let available = max(0, width - 2 * gutter)
        let capacity = max(1, Int((available + cardGap) / (minimumCardWidth + cardGap)))
        let columns = max(1, min(count, accessibilitySize ? 1 : capacity))
        return (columns, min(maximumCardWidth, (available - CGFloat(columns - 1) * cardGap) / CGFloat(columns)))
    }

    // Keep items in provider order and include the selected provider when only
    // part of the ordered list can fit.
    static func visibleRange(count: Int, capacity: Int, selected: Int) -> Range<Int> {
        let size = min(count, max(1, capacity))
        let start = min(max(0, selected - size + 1), count - size)
        return start..<(start + size)
    }
}

struct UsageNotch: View {
    let providers: [UsageSnapshot.Provider]
    let settings: PhoneLinkRingSettings
    let selectedIndex: Int
    let detailsVisible: Bool
    let edge: UsageNotchEdge
    let width: CGFloat
    let sessions: [UsageSnapshot.Session]
    let select: (String) -> Void

    @Environment(\.codenotchReduceTransparency) private var reduceTransparency

    var body: some View {
        let notchEdge = edge.notchEdge
        let cellWidth = NotchLayout.cellAlong(for: notchEdge)
        let spacing = NotchLayout.cellSpacing
        let flare = NotchLayout.curlRadius
        let end = NotchLayout.padStart(for: notchEdge) + flare
        let available = max(0, width - 2 * end)
        let capacity = max(1, Int((available + spacing) / (cellWidth + spacing)))
        let hasOverflow = providers.count > capacity
        let visible = UsageDashboardLayout.visibleRange(count: providers.count,
                                                        capacity: capacity - (hasOverflow ? 1 : 0),
                                                        selected: selectedIndex)
        let depth = NotchLayout.bodyDepth(for: notchEdge)
        let shape = SideNotchShape(edge: notchEdge, bezelHidden: NotchLayout.bezelBleed)
        let style = (settings.surfaceStyle.flatMap(NotchSurfaceStyle.init(rawValue:)) ?? .darkGlass)
            .resolved(on: notchEdge).effective
        HStack(spacing: spacing) {
            ForEach(visible, id: \.self) { index in
                let provider = providers[index]
                let isSelected = index == selectedIndex
                Button {
                    select(provider.id)
                } label: {
                    DashboardRingCell(provider: provider, settings: settings,
                                      sessions: sessions.filter { $0.providerID == provider.id },
                                      highlighted: isSelected && detailsVisible)
                        .frame(width: cellWidth)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint(isSelected && detailsVisible ? "Hides usage detail" : "Shows usage detail")
                .accessibilityIdentifier("usage-ring-\(provider.id)")
            }
            if hasOverflow {
                Menu {
                    ForEach(providers.indices.filter { !visible.contains($0) }, id: \.self) { index in
                        Button(providers[index].displayName) { select(providers[index].id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.headline)
                        .frame(width: cellWidth, height: NotchLayout.cellExtent)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More providers")
            }
        }
        .padding(.horizontal, end)
        .frame(height: depth)
        .background {
            if #available(iOS 26.0, *), style.isGlass, !reduceTransparency {
                shape.fill(style.glassDim ?? .clear)
                    .glassEffect(style.glass, in: shape)
            } else {
                shape.fill(Palette.notch)
            }
        }
        .overlay {
            if detailsVisible {
                shape.stroke(UsageDashboardTheme.accent.opacity(0.45), lineWidth: 1)
                    .shadow(color: UsageDashboardTheme.accent.opacity(0.55), radius: 5)
                    .mask {
                        HStack(spacing: 0) {
                            Color.white.frame(width: flare + NotchLayout.cornerRadius)
                            Spacer(minLength: 0)
                            Color.white.frame(width: flare + NotchLayout.cornerRadius)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct DashboardRingCell: View {
    let provider: UsageSnapshot.Provider
    let settings: PhoneLinkRingSettings
    let sessions: [UsageSnapshot.Session]
    let highlighted: Bool

    private var weeklyReading: String? {
        guard settings.showsWeeklyReading, settings.weeklyRing != "off",
              provider.headline?.prefersUsedText != true, provider.headline?.fraction != nil
        else { return nil }
        return provider.weekly?.percent(remaining: settings.showsRemaining)
    }

    private var reading: String {
        let primary = provider.headlineReading ?? provider.headline?.percent(remaining: settings.showsRemaining) ?? "—"
        return weeklyReading.map { "\(primary)/\($0)" } ?? primary
    }

    private var activity: ActivitySummary? {
        let active = sessions.map { session in
            let state: AgentSession.State
            switch session.state {
            case "busy": state = .busy
            case "waiting": state = .waiting
            case "success": state = .success
            default: state = .idle
            }
            return AgentSession(id: session.id, name: session.name, detail: session.detail, state: state,
                                waitingFor: session.waitingFor, since: .distantPast)
        }
        return ActivitySummary(sessions: active)
    }

    var body: some View {
        VStack(spacing: NotchLayout.ringLabelGap) {
            ProviderRing(
                usedFraction: provider.headline?.fraction,
                glyph: ProviderGlyph(rawValue: provider.glyph ?? ""),
                fallbackName: provider.displayName,
                showsRemaining: settings.showsRemaining,
                isStale: provider.status.kind == "stale" || provider.windows.isEmpty,
                isBlocked: provider.block != nil,
                weeklyExhausted: provider.weeklyExhausted ?? false,
                shutRingsWhenSpent: settings.shutRingsWhenSpent,
                activity: activity,
                weeklyFraction: provider.weekly?.fraction,
                weeklyRing: WeeklyRing(rawValue: settings.weeklyRing) ?? .off,
                bandOverride: provider.headline?.bandOverride.flatMap { UsageBand(rawValue: $0) },
                paceMarkerFraction: provider.headlinePace,
                weeklyPaceMarkerFraction: provider.weeklyPace
            )
            .environment(\.usageWatchLimit, settings.watchLimit)
            .environment(\.usageCriticalLimit, settings.criticalLimit)
            .environment(\.colorTransitionStyle, ColorTransitionStyle(rawValue: settings.colorTransitionStyle) ?? .hardStep)
            .environment(\.codenotchAccentColor, settings.accentColor.map { Color(hex: $0) } ?? Palette.ample)
            .environment(\.weeklyRingDashed, settings.weeklyRingDashed)
            .environment(\.busyIndicatorStyle, BusyIndicatorStyle(rawValue: settings.busyIndicatorStyle ?? "") ?? .arc)
            .background {
                if highlighted {
                    Circle().fill(UsageDashboardTheme.accent.opacity(0.22)).blur(radius: 9)
                }
            }
            if settings.showsReading {
                let dimmed = settings.showsRemaining &&
                    (max(provider.headline?.fraction ?? 0, provider.weekly?.fraction ?? 0) >= 1)
                UnderRingReading(text: reading, isPair: weeklyReading != nil,
                                 foreground: dimmed ? Palette.textSecondary : Palette.textPrimary)
            }
        }
        .frame(height: NotchLayout.cellExtent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(provider.displayName)
        .accessibilityValue(reading)
    }
}

enum UsageDashboardTheme {
    static let edge = Palette.notch
    static let canvas = Color(uiColor: .secondarySystemBackground)
    static let accent = Color(hex: 0x71C5FF)
}
