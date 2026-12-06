import SwiftUI

struct PhoneProviderRing: View {
    let ring: RingReading
    let settings: PhoneLinkRingSettings
    var size: CGFloat = 44
    var isStale = false
    var glows = false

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
                     bandOverride: ring.window?.bandOverride.flatMap(UsageBand.init(rawValue:)),
                     paceMarkerFraction: ring.window?.pace,
                     weeklyPaceMarkerFraction: ring.weekly?.pace,
                     glows: glows)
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

extension RingReading {
    /// What goes under the ring, as `ProviderReading` words it: the headline
    /// percentage, with the weekly one beside it while the weekly ring is
    /// drawn; dimmed once the window is spent and the ring counts down.
    func cellReading(_ settings: PhoneLinkRingSettings) -> (text: String, isPair: Bool, isDimmed: Bool) {
        let weeklyText = settings.showsWeeklyReading && settings.weeklyRing != "off" && window?.fraction != nil
            ? weekly?.percent(remaining: settings.showsRemaining) : nil
        let headline = window?.percent(remaining: settings.showsRemaining) ?? "—"
        let dimmed = settings.showsRemaining && max(window?.fraction ?? 0, weekly?.fraction ?? 0) >= 1
        return (weeklyText.map { "\(headline)/\($0)" } ?? headline, weeklyText != nil, dimmed)
    }
}

/// How fresh a Live Activity's reading is, as an indicator rather than a line
/// of words: the dock's dot, green while the reading is current and amber once
/// it has gone stale, with the time it was read beside it — or under it, where
/// the room is tall rather than wide.
struct LiveFreshness: View {
    let updatedAt: Date
    let stale: Bool
    var showsTime = false
    var axis: Axis = .horizontal

    private var color: Color { stale ? Palette.watch : Palette.ample }

    var body: some View {
        let layout = axis == .vertical ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .shadow(color: color.opacity(0.8), radius: 3)
            if showsTime {
                Text(updatedAt, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(stale ? Palette.watch : Color.white.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stale ? Text("Last reading at \(updatedAt, style: .time)")
                                  : Text("Updated at \(updatedAt, style: .time)"))
    }
}

/// The app's mark: the notched C the relay dashboard and pull to refresh
/// draw, held still and in white.
struct LiveMark: View {
    var size: CGFloat = 20

    var body: some View {
        NotchMarkShape()
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.1, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The notch's measurements on a Live Activity. The flare and the end corners
/// are the app's own, so the notch meets the black above it in the same curve
/// it does on the dashboard. The end padding and the spacing are pulled in: a
/// whole screen can spend that width on black, a card gives it to the rings.
enum LiveNotchMetrics {
    static let flare = NotchLayout.curlRadius
    static let corner = NotchLayout.cornerRadius
    static let pad = NotchLayout.padStart(for: .top) * 0.5
    static let spacing = NotchLayout.cellSpacing * 0.5
    /// The tiles either side: the mark, and the status.
    static let tile: CGFloat = 40
    /// A tile's column, the tile centred in it: as far from the edge as from
    /// the notch.
    static let column: CGFloat = tile + 2 * 11

    static func rowWidth(_ state: RingActivity.ContentState) -> CGFloat {
        let count = CGFloat(state.rings.count + (state.remainingCount > 0 ? 1 : 0))
        return count * NotchLayout.ringDiameter + max(0, count - 1) * spacing
    }
}

/// The Live Activity, on the lock screen and in the expanded Dynamic Island
/// alike: the top of the dashboard in miniature. A black band along the top
/// edge, and the notch hanging from it in the app's own curve with the rings
/// in it. Each ring's reading sits under the notch on the backdrop (or glass),
/// and either side is what a menu bar keeps there: the app's mark on the left,
/// and on the right how fresh the reading is and when it was taken.
///
/// The island draws the same card. Its band is the island's own: the black
/// rim the system keeps inside the island's edge, above the camera's row,
/// which is above the region the island gives this.
struct LiveNotchCard: View {
    enum Place {
        case lockScreen
        case island
        /// In Settings, where there's no wallpaper for glass to show.
        case preview
    }

    let state: RingActivity.ContentState
    var stale = false
    var place: Place = .lockScreen

    /// The black band along the top: as deep as the rim the island keeps, so
    /// the notch hangs from the same black on both.
    static let band: CGFloat = 13
    /// The island's top edge to the region it gives this: the camera's row.
    static let cameraRow: CGFloat = 37
    /// The notch's edge to the readings under it.
    private static let readingGap: CGFloat = 6

    private typealias Metrics = LiveNotchMetrics

    /// Where the lock screen and the island differ: on the island the band
    /// and the camera's row are above the region this is drawn in, and the
    /// system's rim runs down its sides and along its bottom too.
    private struct Geometry {
        /// The card's top edge, above the region this is drawn in.
        var above: CGFloat = 0
        /// The band's bottom edge, where the flare starts.
        var bandBottom: CGFloat = LiveNotchCard.band
        /// Kept clear at either side.
        var sideInset: CGFloat = 0
        /// The region's top to the rings, at a scale.
        var ringTop: (CGFloat) -> CGFloat
        /// The readings to the bottom edge.
        var bottomPad: CGFloat
        /// Rings stop growing here: the lock screen allows a card about 160pt
        /// tall, and the island a little less once its camera's row is in.
        var maximumScale: CGFloat
        /// The island's notch never comes in narrower than the camera it holds.
        var minimumBody: CGFloat = 0
        var emptyHeight: CGFloat
        var fallbackWidth: CGFloat
    }

    private static func geometry(_ place: Place) -> Geometry {
        switch place {
        case .lockScreen, .preview:
            // The rings as far under the band as from the notch's ends.
            return Geometry(ringTop: { band + Metrics.pad * $0 }, bottomPad: 10, maximumScale: 1.4,
                            emptyHeight: 64, fallbackWidth: 360)
        case .island:
            // The camera's row is already black above the rings; the rim
            // covers the last 13pt of the bottom padding.
            return Geometry(above: cameraRow, bandBottom: band - cameraRow, sideInset: band,
                            ringTop: { _ in 4 }, bottomPad: band + 8, maximumScale: 1.3,
                            minimumBody: 150, emptyHeight: 52, fallbackWidth: 400)
        }
    }

    /// As large as the width allows: the notch takes everything between the
    /// tiles' columns, so the rings fill whichever iPhone it's on.
    static func scale(_ state: RingActivity.ContentState, width: CGFloat, place: Place) -> CGFloat {
        let geometry = geometry(place)
        let body = max(width - 2 * (Metrics.column + geometry.sideInset), 1)
        return min(geometry.maximumScale, body / (Metrics.rowWidth(state) + 2 * Metrics.pad))
    }

    /// The height at this width, which the lock screen and the island size
    /// the card to: the rings, the notch's black under them, then the readings.
    static func height(_ state: RingActivity.ContentState, width: CGFloat, place: Place) -> CGFloat {
        let geometry = geometry(place)
        guard !state.rings.isEmpty else { return geometry.emptyHeight }
        let scale = scale(state, width: width, place: place)
        let readings = state.settings.showsReading ? readingGap + NotchLayout.percentLineHeight * scale : 0
        return geometry.ringTop(scale) + (NotchLayout.ringDiameter + Metrics.pad) * scale + readings
            + geometry.bottomPad
    }

    var body: some View {
        // One view, sized from the width it's offered: the height follows the
        // scale, and the scale follows the width.
        WidthDrivenLayout(height: { Self.height(state, width: $0, place: place) },
                          fallbackWidth: Self.geometry(place).fallbackWidth) {
            GeometryReader { proxy in
                card(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func card(width: CGFloat, height: CGFloat) -> some View {
        let geometry = Self.geometry(place)
        let scale = Self.scale(state, width: width, place: place)
        let ring = NotchLayout.ringDiameter * scale
        let spacing = Metrics.spacing * scale
        let bodyWidth = state.rings.isEmpty
            ? 160 : max((Metrics.rowWidth(state) + 2 * Metrics.pad) * scale, geometry.minimumBody)
        // On the island the surface reaches up through the camera's row, and
        // a shade past the edge.
        let reach = geometry.above > 0 ? geometry.above + 8 : 0
        return ZStack(alignment: .top) {
            LiveSurface(background: state.surface, place: place)
                .frame(width: width, height: height + reach)
                .offset(y: -reach)
            if place != .island {
                Palette.notch
                    .frame(width: width, height: Self.band + NotchLayout.bezelBleed)
                    .offset(y: -NotchLayout.bezelBleed)
            }
            if state.rings.isEmpty {
                let top = max(geometry.bandBottom, 0)
                LiveEmptyReading()
                    .frame(width: width, height: height - top)
                    .offset(y: top)
            } else {
                notch(bodyWidth: bodyWidth, scale: scale, geometry: geometry)
                HStack(spacing: spacing) {
                    ForEach(state.rings) { reading in
                        PhoneProviderRing(ring: reading, settings: state.settings, size: ring, isStale: stale,
                                          glows: reading.id == state.compact?.id)
                    }
                    if state.remainingCount > 0 {
                        Text("+\(state.remainingCount)")
                            .font(Typography.percent(scale: scale))
                            .foregroundStyle(Palette.textSecondary)
                            .frame(width: ring, height: ring)
                    }
                }
                .padding(.top, geometry.ringTop(scale))
                if state.settings.showsReading {
                    readings(ring: ring, spacing: spacing, scale: scale)
                        .padding(.top, geometry.ringTop(scale) + ring + Metrics.pad * scale + Self.readingGap)
                }
            }
            // Centred on the whole card, the island's camera row included.
            HStack(spacing: 0) {
                LiveMarkTile().frame(maxWidth: .infinity)
                Color.clear.frame(width: bodyWidth)
                LiveStatusTile(updatedAt: state.updatedAt, stale: stale).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, geometry.sideInset)
            .frame(width: width, height: height + geometry.above)
            .offset(y: -geometry.above)
        }
        .frame(width: width, height: height, alignment: .top)
    }

    /// `UsageNotch`'s outline, hanging from the band just deep enough to hold
    /// the rings: straight down through the band, then the app's flare from
    /// the band's bottom edge, where the black above ends, as the app's starts
    /// where the bezel does.
    private func notch(bodyWidth: CGFloat, scale: CGFloat, geometry: Geometry) -> some View {
        let top = -(geometry.above + NotchLayout.bezelBleed)
        let bottom = geometry.ringTop(scale) + (NotchLayout.ringDiameter + Metrics.pad) * scale
        var shape = SideNotchShape(edge: .top)
        shape.curlRadius = Metrics.flare
        shape.cornerRadius = Metrics.corner
        shape.bezelHidden = geometry.bandBottom - top
        return shape.fill(Palette.notch)
            .frame(width: bodyWidth + 2 * Metrics.flare, height: bottom - top)
            .offset(y: top)
    }

    /// Each ring's reading, under the notch on the backdrop: white, with a
    /// soft shadow so it reads on the light end of the backdrop as well as
    /// the dark one, and on glass.
    private func readings(ring: CGFloat, spacing: CGFloat, scale: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(state.rings) { reading in
                let text = reading.cellReading(state.settings)
                UnderRingReading(text: text.text, isPair: text.isPair,
                                 foreground: text.isDimmed ? Color.white.opacity(0.7) : .white,
                                 typographyScale: scale)
                    .shadow(color: .black.opacity(0.55), radius: 2.5, y: 1)
                    .frame(width: ring, height: NotchLayout.percentLineHeight * scale)
            }
            if state.remainingCount > 0 { Color.clear.frame(width: ring, height: 1) }
        }
    }
}

/// What shows either side of the notch: the app's backdrop, or glass.
private struct LiveSurface: View {
    let background: LiveBackground
    let place: LiveNotchCard.Place

    var body: some View {
        switch (background, place) {
        case (.backdrop, _):
            DashboardBackdrop()
        case (.glass, .lockScreen):
            // The system's own glass, behind a clear card.
            Color.clear
        case (.glass, .island):
            // The island is opaque, so its glass is drawn: a frosted grey.
            LinearGradient(colors: [Color(white: 0.26), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
        case (.glass, .preview):
            // Settings frosts the backdrop, standing in for a wallpaper.
            DashboardBackdrop()
                .overlay(.ultraThinMaterial)
                .overlay(Color.white.opacity(0.08))
        }
    }
}

/// No rings to show: a word on the notch's black.
private struct LiveEmptyReading: View {
    var body: some View {
        Text("No usage readings")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Palette.notch, in: Capsule())
    }
}

/// A black tile on the backdrop, the notch's own black.
private struct LiveTile<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: LiveNotchMetrics.tile, height: LiveNotchMetrics.tile)
            .background(Palette.notch, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct LiveMarkTile: View {
    var body: some View { LiveTile { LiveMark() } }
}

private struct LiveStatusTile: View {
    let updatedAt: Date
    let stale: Bool

    var body: some View {
        LiveTile {
            LiveFreshness(updatedAt: updatedAt, stale: stale, showsTime: true, axis: .vertical)
                .padding(.horizontal, 4)
        }
    }
}

/// Takes the width it's offered and a height worked out from it, so a view
/// that scales to its width still tells its container how tall it is.
private struct WidthDrivenLayout: Layout {
    let height: (CGFloat) -> CGFloat
    let fallbackWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = proposal.width ?? fallbackWidth
        let width = offered.isFinite ? offered : fallbackWidth
        return CGSize(width: width, height: height(width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

