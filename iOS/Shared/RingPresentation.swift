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
        let weekly = ring.liveReading(settings).weekly.map { ", \(ring.weekly?.label ?? "Weekly") \($0)" } ?? ""
        return "\(ring.name), \(reading)\(weekly)\(isStale || ring.stale ? ", stale" : "")"
    }

}

/// A percentage with the weekly one under it, smaller and grey: the Live
/// Activity's reading beside each ring, and the dashboard's under it.
///
/// Set by their figures rather than their line boxes. A percentage has no
/// descenders, so `gap` is the space between the two rows of figures, and
/// trimmed, the pair takes only the height its figures do.
struct ReadingStack: View {
    let headline: String
    let weekly: String?
    let headlineSize: CGFloat
    let weeklySize: CGFloat
    let gap: CGFloat
    var headlineColor: Color = .white
    var alignment: HorizontalAlignment = .leading
    /// Cut to its figures above and below, to be centred beside a ring.
    var trimmed = false

    static let weeklyColor = LiveFreshness.ageColor

    static func font(_ size: CGFloat) -> UIFont {
        .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    }

    /// Its figures' height: the headline's capitals, and with a weekly line
    /// the gap and its capitals under them.
    static func figureHeight(headlineSize: CGFloat, weeklySize: CGFloat?, gap: CGFloat) -> CGFloat {
        font(headlineSize).capHeight + (weeklySize.map { gap + font($0).capHeight } ?? 0)
    }

    var body: some View {
        let top = Self.font(headlineSize)
        let bottom = Self.font(weeklySize)
        let last = weekly == nil ? top : bottom
        // The headline's baseline to the weekly's capitals is the gap.
        let spacing = gap - (top.lineHeight - top.ascender) - (bottom.ascender - bottom.capHeight)
        VStack(alignment: alignment, spacing: spacing) {
            Text(headline)
                .font(.system(size: headlineSize, weight: .semibold).monospacedDigit())
                .foregroundStyle(headlineColor)
            if let weekly {
                Text(weekly)
                    .font(.system(size: weeklySize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Self.weeklyColor)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .contentTransition(.numericText())
        .padding(.top, trimmed ? -(top.ascender - top.capHeight) : 0)
        .padding(.bottom, trimmed ? -(last.lineHeight - last.ascender) : 0)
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
    /// What sits beside the ring on a Live Activity: the headline percentage,
    /// with the weekly one under it whenever there's one apart from the
    /// headline; dimmed once the window is spent and the ring counts down.
    func liveReading(_ settings: PhoneLinkRingSettings) -> (headline: String, weekly: String?, isDimmed: Bool) {
        let weeklyText = window?.fraction != nil && weekly != window
            ? weekly?.percent(remaining: settings.showsRemaining) : nil
        let headline = window?.percent(remaining: settings.showsRemaining) ?? reading ?? "—"
        let dimmed = settings.showsRemaining && fullness >= 1
        return (headline, weeklyText, dimmed)
    }

    /// How near a limit: the fuller of its two windows.
    var fullness: Double { max(window?.fraction ?? 0, weekly?.fraction ?? 0) }
}

/// How fresh a Live Activity's reading is. While it's live, the dock's green
/// dot; once it's older than `RingActivity.freshFor`, its age in grey.
///
/// A Live Activity is drawn again only when an update arrives or it goes
/// stale, so the age is counted by the system's own self-updating text.
struct LiveFreshness: View {
    let updatedAt: Date
    let isLive: Bool
    var ageSize: CGFloat = LiveNotchMetrics.age

    static let ageColor = Color(red: 0x8E / 255, green: 0x91 / 255, blue: 0x96 / 255)

    var body: some View {
        Group {
            if isLive {
                Circle()
                    .fill(Palette.ample)
                    .frame(width: LiveNotchMetrics.dot, height: LiveNotchMetrics.dot)
                    .shadow(color: Palette.ample.opacity(0.8), radius: 3)
            } else {
                Self.age(since: updatedAt)
                    .font(.system(size: ageSize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Self.ageColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isLive ? Text("Live, updated at \(updatedAt, style: .time)")
                                   : Text("Last reading at \(updatedAt, style: .time)"))
    }

    /// "6 minutes", "1 hour": one unit, counting up from the reading.
    @ViewBuilder
    static func age(since date: Date) -> some View {
        if #available(iOS 18, *) {
            Text(.currentDate, format: .offset(to: date, allowedFields: [.hour, .minute], maxFieldCount: 1,
                                               sign: .never))
        } else {
            Text(date, style: .relative)
        }
    }

    /// The widest the age gets in a Live Activity's twelve hours, in this
    /// locale's words: the room it's given, so the notch keeps its width while
    /// the age counts up without the card being drawn again.
    static func ageSamples() -> [String] {
        if #available(iOS 18, *) {
            let origin = Date(timeIntervalSinceReferenceDate: 0)
            let style = SystemFormatStyle.DateOffset(to: origin, allowedFields: [.hour, .minute], maxFieldCount: 1,
                                                     sign: .never)
            return [59 * 60, 12 * 3600].map { String(style.format(origin.addingTimeInterval($0)).characters) }
        }
        return ["59 min, 59 sec"]
    }
}

/// The Live Activity's measurements, in points at full size. The rings and
/// their readings sit in a row in the notch, centred in the part that hangs
/// below the band, with how fresh they are at its end.
enum LiveNotchMetrics {
    static let ring: CGFloat = 28
    /// The notch's black above and below the rings.
    static let inset: CGFloat = 7
    /// The surface under the notch.
    static let below: CGFloat = 6
    /// A ring to its reading.
    static let readingGap: CGFloat = 5
    /// One provider to the next.
    static let spacing: CGFloat = 11
    /// The last provider to the count of the rest.
    static let chipSpacing: CGFloat = 8
    /// The notch's ends to what's in it.
    static let edge: CGFloat = 14
    /// The last provider to how fresh the reading is.
    static let between: CGFloat = 12
    static let dot: CGFloat = 7
    /// Font sizes: the percentage, the weekly one under it, the count of the
    /// rest, and the age. The two percentages' figures, with `weeklyGap`
    /// between them, stand 23pt tall, inside the ring's 28.
    static let headline: CGFloat = 17
    static let weekly: CGFloat = 11
    static let weeklyGap: CGFloat = 3
    static let chip: CGFloat = 13
    static let age: CGFloat = 13
    /// The flare out of the band and the end corners: the app's curve, cut to
    /// a notch this shallow.
    static let flare: CGFloat = 18.9
    static let corner: CGFloat = 16
    /// Kept clear between the flare and the card's edge.
    static let margin: CGFloat = 5
    /// Past this many providers, the fullest three show and a count stands
    /// for the rest.
    static let shown = 3

    static func textWidth(_ text: String, size: CGFloat) -> CGFloat {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// The Live Activity, on the lock screen and in the expanded Dynamic Island
/// alike: the top of the dashboard in miniature. A black band along the top
/// edge, and the notch hanging from it in the app's own curve. In the notch,
/// centred in the part below the band, each ring with its percentage beside
/// it and the weekly one under that, then a green dot while the reading is
/// live, or its age once it isn't.
///
/// The island draws the same card, always on the backdrop. Its band is the
/// island's own black above the region it gives this: its rim and the
/// camera's row, so the camera stays out of the notch and the notch hangs
/// no deeper than on the lock screen. Where the island holds no camera, its
/// band is a rim like the lock screen's, and the notch hangs from that.
struct LiveNotchCard: View {
    enum Place {
        case lockScreen
        case island
        /// The expanded island where no camera sits above the region: the
        /// iPhone Duo's. That row is black for nothing, so the backdrop
        /// takes it up to a band as deep as the rim, the notch hangs from that,
        /// and the rings grow into the depth. The notch's bottom edge stays
        /// where the island's is. The large lock screen card's notch is as
        /// deep.
        case bareIsland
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

    private typealias Metrics = LiveNotchMetrics

    /// Where the lock screen and the island differ: on the island the band
    /// is above the region this is drawn in, and the system's rim runs down
    /// its sides and along its bottom.
    private struct Geometry {
        /// The band's top edge, above the region this is drawn in.
        var above: CGFloat = 0
        /// The band's bottom edge, where the flare starts: below the region's
        /// top, or above it on the bare island.
        var bandBottom: CGFloat
        /// The island's rim, kept clear at either side and along the bottom.
        var rim: CGFloat = 0
        /// The notch's depth below the band: a full-size ring and its inset
        /// above and below, or more on the bare island.
        var depth: CGFloat = fullDepth
        var fallbackWidth: CGFloat

        static let fullDepth = Metrics.inset + Metrics.ring + Metrics.inset
        /// The bare island's: down from a band as deep as the rim to where the
        /// island's notch ends, under the camera's row.
        static let deepDepth = fullDepth + cameraRow - band

        /// The notch's bottom edge.
        var notchBottom: CGFloat { bandBottom + depth }
        /// The notch's bottom edge to the card's: a strip of the surface, and
        /// the rim under it.
        var bottomPad: CGFloat { Metrics.below + rim }
        /// The most the rings grow: until they and their insets fill the depth.
        var largest: CGFloat { depth / Self.fullDepth }
        /// Where the surface starts: the region's top, or the band's bottom
        /// where that is higher.
        var surfaceTop: CGFloat { min(0, bandBottom) }
    }

    /// `size` is the lock screen card's; the island has one size.
    private static func geometry(_ place: Place, size: LiveSize) -> Geometry {
        switch place {
        case .lockScreen, .preview:
            return Geometry(bandBottom: band, depth: size == .large ? Geometry.deepDepth : Geometry.fullDepth,
                            fallbackWidth: 360)
        case .island:
            // The island's rim and the camera's row are black already: they
            // are the band, and the notch hangs from the region's top.
            return Geometry(above: cameraRow, bandBottom: 0, rim: band, fallbackWidth: 400)
        case .bareIsland:
            // A band as deep as the rim, in the row above the region; the
            // notch's bottom edge where the island's is.
            let bandBottom = band - cameraRow
            return Geometry(above: cameraRow, bandBottom: bandBottom, rim: band,
                            depth: Geometry.deepDepth, fallbackWidth: 400)
        }
    }

    /// The height, which the lock screen and the island size the card to: the
    /// notch keeps its depth at any width, and the rings shrink inside it.
    /// Without rings, the word sits where they would.
    static func height(_ state: RingActivity.ContentState, width: CGFloat, place: Place) -> CGFloat {
        let geometry = geometry(place, size: state.lockScreenSize)
        return geometry.notchBottom + geometry.bottomPad
    }

    /// The providers in the notch, in the user's order: all of them up to
    /// three, then the fullest three, always with the one the island leads
    /// with, and a count of the rest.
    static func shown(_ state: RingActivity.ContentState) -> (rings: [RingReading], more: Int) {
        guard state.rings.count > Metrics.shown else { return (state.rings, state.remainingCount) }
        let order = state.rings.indices.sorted { a, b in
            let lead = state.compact?.id
            return (state.rings[a].id == lead ? 1 : 0, state.rings[a].fullness, -a)
                > (state.rings[b].id == lead ? 1 : 0, state.rings[b].fullness, -b)
        }
        let kept = Set(order.prefix(Metrics.shown))
        let rings = state.rings.indices.filter(kept.contains).map { state.rings[$0] }
        return (rings, state.rings.count - rings.count + state.remainingCount)
    }

    /// The green dot, rather than the reading's age: neither stale nor older
    /// than `RingActivity.freshFor`, as a push can carry a reading the Mac took
    /// a while ago.
    static func isLive(_ state: RingActivity.ContentState, stale: Bool, now: Date = .now) -> Bool {
        !stale && now.timeIntervalSince(state.updatedAt) < RingActivity.freshFor
    }

    /// The row at full size, then the scale that fits it in the width.
    private struct Row {
        struct Cell: Identifiable {
            let reading: RingReading
            let headline: String
            let weekly: String?
            let isDimmed: Bool
            /// The reading's column beside the ring; zero without readings.
            let textWidth: CGFloat
            var id: String { reading.id }
        }

        var cells: [Cell]
        var more: Int
        var chipWidth: CGFloat
        var cellsWidth: CGFloat
        var isLive: Bool
        var statusWidth: CGFloat
        var scale: CGFloat
        var bodyWidth: CGFloat
    }

    private static func row(_ state: RingActivity.ContentState, stale: Bool, width: CGFloat, place: Place,
                            now: Date = .now) -> Row {
        let geometry = geometry(place, size: state.lockScreenSize)
        let shown = shown(state)
        let readings = state.settings.showsReading
        let cells = shown.rings.map { reading -> Row.Cell in
            let text = reading.liveReading(state.settings)
            var textWidth: CGFloat = 0
            if readings {
                let headline = Metrics.textWidth(text.headline, size: Metrics.headline)
                let weekly = text.weekly.map { Metrics.textWidth($0, size: Metrics.weekly) } ?? 0
                textWidth = max(headline, weekly)
            }
            return Row.Cell(reading: reading, headline: text.headline, weekly: text.weekly,
                            isDimmed: text.isDimmed, textWidth: textWidth)
        }
        let chipWidth = shown.more > 0 ? Metrics.textWidth("+\(shown.more)", size: Metrics.chip) + 2 : 0
        var cellsWidth = cells.reduce(0) { total, cell in
            total + Metrics.ring + (cell.textWidth > 0 ? Metrics.readingGap + cell.textWidth : 0)
        }
        cellsWidth += CGFloat(max(0, cells.count - 1)) * Metrics.spacing
        if shown.more > 0 { cellsWidth += Metrics.chipSpacing + chipWidth }

        let isLive = isLive(state, stale: stale, now: now)
        let statusWidth = isLive
            ? Metrics.dot
            : LiveFreshness.ageSamples().map { Metrics.textWidth($0, size: Metrics.age) }.max() ?? 0
        let fixed = 2 * Metrics.edge + Metrics.between + statusWidth
        let room = width - 2 * (geometry.rim + Metrics.flare + Metrics.margin)
        let scale = min(geometry.largest, max(0.5, (room - fixed) / max(cellsWidth, 1)))
        return Row(cells: cells, more: shown.more, chipWidth: chipWidth, cellsWidth: cellsWidth, isLive: isLive,
                   statusWidth: statusWidth, scale: scale, bodyWidth: fixed + cellsWidth * scale)
    }

    var body: some View {
        // One view, sized from the width it's offered.
        WidthDrivenLayout(height: { Self.height(state, width: $0, place: place) },
                          fallbackWidth: Self.geometry(place, size: state.lockScreenSize).fallbackWidth) {
            GeometryReader { proxy in
                card(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private func card(width: CGFloat, height: CGFloat) -> some View {
        let geometry = Self.geometry(place, size: state.lockScreenSize)
        let row = Self.row(state, stale: stale, width: width, place: place)
        let ring = Metrics.ring * row.scale
        let bandTop = -(geometry.above + NotchLayout.bezelBleed)
        return ZStack(alignment: .top) {
            LiveSurface(background: state.surface, place: place)
                .frame(width: width, height: height - geometry.surfaceTop)
                .offset(y: geometry.surfaceTop)
            Palette.notch
                .frame(width: width, height: geometry.bandBottom - bandTop)
                .offset(y: bandTop)
            if state.rings.isEmpty {
                LiveEmptyReading()
                    .frame(width: width, height: height - geometry.bandBottom - geometry.rim)
                    .offset(y: geometry.bandBottom)
            } else {
                notch(bodyWidth: row.bodyWidth, geometry: geometry)
                contents(row, ring: ring)
                    .frame(width: row.bodyWidth, height: ring, alignment: .leading)
                    .offset(y: geometry.bandBottom + (geometry.depth - ring) / 2)
            }
        }
        .frame(width: width, height: height, alignment: .top)
    }

    /// The row in the notch: each ring with its reading, the count of the
    /// rest, and how fresh it all is.
    private func contents(_ row: Row, ring: CGFloat) -> some View {
        let scale = row.scale
        return HStack(spacing: 0) {
            Color.clear.frame(width: Metrics.edge, height: 1)
            HStack(spacing: Metrics.spacing * scale) {
                ForEach(row.cells) { cell in
                    HStack(spacing: Metrics.readingGap * scale) {
                        PhoneProviderRing(ring: cell.reading, settings: state.settings, size: ring, isStale: stale,
                                          glows: cell.reading.id == state.compact?.id)
                        if cell.textWidth > 0 {
                            reading(cell, scale: scale)
                        }
                    }
                }
            }
            if row.more > 0 {
                Text("+\(row.more)")
                    .font(.system(size: Metrics.chip * scale, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: row.chipWidth * scale)
                    .padding(.leading, Metrics.chipSpacing * scale)
                    .accessibilityLabel("\(row.more) more")
            }
            LiveFreshness(updatedAt: state.updatedAt, isLive: row.isLive)
                .frame(width: row.statusWidth, alignment: .leading)
                .padding(.leading, Metrics.between)
        }
    }

    /// The percentage beside its ring, and the weekly one under it, their
    /// figures centred on the ring.
    private func reading(_ cell: Row.Cell, scale: CGFloat) -> some View {
        ReadingStack(headline: cell.headline, weekly: cell.weekly, headlineSize: Metrics.headline * scale,
                     weeklySize: Metrics.weekly * scale, gap: Metrics.weeklyGap * scale,
                     headlineColor: cell.isDimmed ? Color.white.opacity(0.7) : .white, trimmed: true)
            .frame(width: cell.textWidth * scale, alignment: .leading)
            // The ring says it already.
            .accessibilityHidden(true)
    }

    /// `UsageNotch`'s outline, hanging from the band just deep enough to hold
    /// the rings: straight down through the band, then the app's flare from
    /// the band's bottom edge, where the black above ends, as the app's starts
    /// where the bezel does.
    private func notch(bodyWidth: CGFloat, geometry: Geometry) -> some View {
        let top = -(geometry.above + NotchLayout.bezelBleed)
        var shape = SideNotchShape(edge: .top)
        shape.curlRadius = Metrics.flare
        shape.cornerRadius = Metrics.corner
        shape.bezelHidden = geometry.bandBottom - top
        return shape.fill(Palette.notch)
            .frame(width: bodyWidth + 2 * Metrics.flare, height: geometry.notchBottom - top)
            .offset(y: top)
    }
}

/// What shows either side of the notch: the app's backdrop, or glass on the
/// lock screen. The island is always black, with nothing behind it for glass
/// to show, so it keeps the backdrop.
private struct LiveSurface: View {
    let background: LiveBackground
    let place: LiveNotchCard.Place

    var body: some View {
        switch (background, place) {
        case (.backdrop, _), (_, .island), (_, .bareIsland):
            DashboardBackdrop()
        case (.glass, .lockScreen):
            // The system's own glass, behind a clear card.
            Color.clear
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

