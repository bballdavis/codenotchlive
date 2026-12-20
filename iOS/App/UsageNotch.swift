import SwiftUI

enum UsageNotchEdge: String, CaseIterable {
    case top, bottom

    var title: LocalizedStringKey { self == .top ? "Top" : "Bottom" }
    var notchEdge: NotchEdge { self == .top ? .top : .bottom }
}

enum UsageDashboardLayout {
    static let gutter: CGFloat = 16
    /// Between cards side by side, and between the cards and the dock.
    static let cardGap: CGFloat = 16
    /// The dock stood on end at the right edge: as wide as the phone's dock
    /// along the bottom is tall.
    static let dockColumnWidth: CGFloat = 64
    /// The upright dock off the edge, when the bezel leaves no inset there.
    static let dockMargin: CGFloat = 12

    /// The slot at the right edge the upright dock is centred in: the bezel's
    /// own inset there, where it has one wide enough (the open Duo keeps its
    /// status bar in it), or else the dock and a margin either side.
    static func dockSlotWidth(trailingInset: CGFloat) -> CGFloat {
        max(trailingInset, dockColumnWidth + 2 * dockMargin)
    }
    private static let maximumCardWidth: CGFloat = 500
    /// Narrower than this, a card's reset times start to crowd its labels.
    private static let minimumCardWidth: CGFloat = 290
    private static let maximumColumns = 3

    /// The card's tail on the phone: the Mac's shape at two-thirds the size,
    /// its tip close under the ring. The Mac has height to spare between its
    /// notch and its card; a phone's card wants every point of it.
    static let tailScale: CGFloat = 0.65
    /// Tail tip to the notch's edge: the Mac's `NotchLayout.tailGap` is 10pt.
    static let tailGap: CGFloat = 4

    static func tailSize(for direction: NotchEdge.TooltipDirection) -> CGSize {
        let full = TooltipTail.size(for: direction)
        return CGSize(width: full.width * tailScale, height: full.height * tailScale)
    }

    /// A screen wider than it is tall and roomy enough for two cards — the
    /// open Duo, an iPad on its side — stands the dock up at the right edge,
    /// so the cards get the full height. Anything taller keeps it at the
    /// bottom, where there's height to spare.
    static func docksBeside(_ size: CGSize) -> Bool {
        size.width > size.height && size.width >= 700
    }

    /// The strip the cards may use, from the screen's leading edge.
    ///
    /// With the dock at the bottom it is the whole width less a gutter each
    /// side, or less that side's safe-area inset where it is wider: the closed
    /// Duo keeps its camera and status bar in a column down the right edge,
    /// and a card under it can't be read. The card still hangs from its ring,
    /// sliding off the middle only as far as the inset makes it. With the dock
    /// beside them it runs from the left gutter to a gap short of the dock:
    /// the furthest the cards may go before they'd meet it.
    static func cardStrip(screenWidth: CGFloat, docksBeside: Bool,
                          leadingInset: CGFloat = 0, trailingInset: CGFloat = 0) -> (minX: CGFloat, width: CGFloat) {
        let minX = max(gutter, leadingInset)
        guard docksBeside else {
            return (minX, max(0, screenWidth - minX - max(gutter, trailingInset)))
        }
        let dock = dockSlotWidth(trailingInset: trailingInset) / 2 + dockColumnWidth / 2 + cardGap
        return (minX, max(0, screenWidth - minX - dock))
    }

    /// How many cards fit side by side: one on a phone, two on the open Duo,
    /// three on a wide iPad — never more than there are providers.
    static func columns(stripWidth: CGFloat, count: Int) -> Int {
        let fit = Int((stripWidth + cardGap) / (minimumCardWidth + cardGap))
        return max(1, min(maximumColumns, count, fit))
    }

    /// Each card's width: the strip shared out, never wider than reads well.
    /// Side by side they stop a phone card wide, short of filling the strip,
    /// so the row can sit centred on the glass rather than against the dock.
    static func cardWidth(stripWidth: CGFloat, columns: Int) -> CGFloat {
        let cap = columns > 1 ? sideBySideCardWidth : maximumCardWidth
        let columns = CGFloat(max(1, columns))
        return max(0, min(cap, (stripWidth - (columns - 1) * cardGap) / columns))
    }

    private static let sideBySideCardWidth: CGFloat = 340

    /// A card's centre, from the middle of its row of `columns` cards.
    static func cardCentre(column: Int, columns: Int, width: CGFloat) -> CGFloat {
        let span = CGFloat(columns) * width + CGFloat(columns - 1) * cardGap
        return -span / 2 + width / 2 + CGFloat(column) * (width + cardGap)
    }

    /// Where a row of cards sits in its strip, and where the selected card's
    /// tail goes.
    ///
    /// Side by side, the row is centred on the glass, under the notch, as
    /// far as the strip lets it, and no card wears a tail: the selected ring's
    /// glow marks it, and the row never drifts off the middle chasing a ring.
    /// A lone card hangs from its ring by its tail, as the Mac's does: slid
    /// within the strip until the tail, which only drops straight down, lands
    /// on the ring, or pinned to the end nearest it when no slide gets there.
    static func cardRow(strip: (minX: CGFloat, width: CGFloat), screenWidth: CGFloat, columns: Int,
                        selectedColumn: Int, ringOffset: CGFloat,
                        direction: NotchEdge.TooltipDirection) -> UsageCardRow {
        let columns = max(1, columns)
        let width = cardWidth(stripWidth: strip.width, columns: columns)
        let span = CGFloat(columns) * width + CGFloat(columns - 1) * cardGap
        func inStrip(_ lead: CGFloat) -> CGFloat {
            min(max(lead, strip.minX), strip.minX + max(0, strip.width - span))
        }
        let centred = screenWidth / 2 - span / 2
        guard columns == 1 else {
            return UsageCardRow(minX: inStrip(centred), cardWidth: width, span: span, tailOffset: nil)
        }
        let ring = screenWidth / 2 + ringOffset
        let centre = width / 2
        let reach = max(0, width / 2 - NotchLayout.cardCorner - tailSize(for: direction).width / 2)
        let lead = inStrip(min(max(centred, ring - reach - centre), ring + reach - centre))
        return UsageCardRow(minX: lead, cardWidth: width, span: span, tailOffset: ring - (lead + centre))
    }

    /// A lone card's tail on the scrolling track, where every card stands at
    /// the same `lead`: slid along the card to land on its ring, or as far as
    /// it can go without leaving the card's straight edge.
    static func trackTailOffset(lead: CGFloat, cardWidth: CGFloat, screenWidth: CGFloat, ringOffset: CGFloat,
                                direction: NotchEdge.TooltipDirection) -> CGFloat {
        let reach = max(0, cardWidth / 2 - NotchLayout.cardCorner - tailSize(for: direction).width / 2)
        let offset = screenWidth / 2 + ringOffset - (lead + cardWidth / 2)
        return min(max(offset, -reach), reach)
    }

    /// Which providers' cards are up. The selected one always is; the rest
    /// hold still while it's among them, and when it isn't the row moves on
    /// only as far as it must, so the card at the far end slides off.
    static func cardWindow(count: Int, columns: Int, selected: Int, previousStart: Int) -> Range<Int> {
        let size = max(0, min(count, columns))
        guard size > 0 else { return 0..<0 }
        let lowest = max(0, selected - size + 1)
        let highest = max(lowest, min(max(0, selected), count - size))
        let start = min(max(previousStart, lowest), highest)
        return start..<(start + size)
    }

    // Keep items in provider order and include the selected provider when only
    // part of the ordered list can fit.
    static func visibleRange(count: Int, capacity: Int, selected: Int) -> Range<Int> {
        let size = min(count, max(1, capacity))
        let start = min(max(0, selected - size + 1), count - size)
        return start..<(start + size)
    }

    /// How wide the hardware at the top of the screen is, which the notch has
    /// to swallow. iOS says only where the safe area starts, so the width is
    /// read off that: a Dynamic Island's phones start it 59–68pt down, a
    /// notched phone's 44–50pt. Deeper is a status bar of its own, and
    /// shallower a plain status bar, with nothing up there either way.
    static func cutoutWidth(topInset: CGFloat) -> CGFloat {
        switch topInset {
        case statusBarOfItsOwn...: return 0
        case 58...: return 126
        case 44..<58: return 210
        default: return 0
        }
    }

    /// A top inset this deep is deeper than any Dynamic Island needs: a status
    /// bar of its own, as the open iPhone Duo's is in portrait (82pt), with its
    /// clock and icons at its end and nothing in the middle.
    static let statusBarOfItsOwn: CGFloat = 76

    /// The black band along the top the notch hangs from: the status bar,
    /// where the Dynamic Island, the notch or a plain status bar's clock sits
    /// in its middle, so the notch hangs below them. A status bar of its own
    /// has nothing there: the notch hangs from the top of the glass, and the
    /// bar shows the backdrop like the rest of the screen.
    static func topBand(topInset: CGFloat) -> CGFloat {
        topInset >= statusBarOfItsOwn ? 0 : topInset
    }

    /// What the notch keeps clear of at either end when it rises into a status
    /// bar of its own: the bar's items, in its outer fifth (the Duo's clock
    /// starts 82% of the way across).
    static func statusBarClearance(topInset: CGFloat, screenWidth: CGFloat) -> CGFloat {
        topInset >= statusBarOfItsOwn ? screenWidth / 5 : 0
    }
}

/// A row of cards placed under the notch: see `UsageDashboardLayout.cardRow`.
struct UsageCardRow: Equatable {
    /// The row's leading edge, from the screen's leading edge.
    let minX: CGFloat
    let cardWidth: CGFloat
    /// The row's whole width, gaps included.
    let span: CGFloat
    /// The selected card's tail, from that card's middle; nil for none.
    let tailOffset: CGFloat?
}

/// Where the notch and its cells land on this screen. Worked out once, so the
/// card can aim its tail at the selected ring.
///
/// The shape and spacing are the Mac's (`NotchLayout`). Only two things are
/// the phone's own: the status bar is the bezel's, black from edge to edge
/// with the notch hanging from it, so `depth` is the bezel's inset plus the
/// Mac's body; and it is never narrower than the hardware above it, so with
/// one provider the Dynamic Island still sits over it. Where the status bar
/// is a bar of its own, there's no band, and the notch rises into the bar
/// between its items.
struct UsageNotchLayout: Equatable {
    let edge: UsageNotchEdge
    let visible: Range<Int>
    let hasOverflow: Bool
    /// Along the bezel, flares included.
    let length: CGFloat
    /// From the glass, through the status bar, to the body's far edge.
    let depth: CGFloat
    /// The black band the notch hangs from runs the screen's whole width.
    let screenWidth: CGFloat
    /// The part of `depth` that is the bezel's, above (or below) the cells.
    let bezelInset: CGFloat
    /// From the shape's leading edge to the first cell.
    let cellsLead: CGFloat
    /// The body's depth: the Mac's. A weekly line fits inside it, each ring
    /// drawn closer to its percentage, rather than making the notch deeper.
    let bodyDepth: CGFloat
    /// A cell's height inside it, from its ring to the body's end.
    let cellExtent: CGFloat
    /// From a ring to its percentage.
    let labelGap: CGFloat
    /// From the body's top to the rings', set so that as much shows above the
    /// outermost ring as under the last figures.
    let cellsTop: CGFloat

    /// `clearance` is kept free at either end of the screen, for a status
    /// bar's items when the notch rises into the bar.
    init(count: Int, selected: Int, screenWidth: CGFloat, edge: UsageNotchEdge,
         bezelInset: CGFloat, cutoutWidth: CGFloat, clearance: CGFloat = 0, weeklyLine: Bool = false,
         readingLine: Bool = true, outerRing: Bool = false) {
        let notchEdge = edge.notchEdge
        let cell = NotchLayout.cellAlong(for: notchEdge)
        let spacing = NotchLayout.cellSpacing
        let room = screenWidth - 2 * clearance
        let capacity = max(1, Int((room - NotchLayout.shapeLength(cellCount: 0, edge: notchEdge) + spacing)
                                  / (cell + spacing)))
        let overflow = count > capacity
        let visible = UsageDashboardLayout.visibleRange(count: count, capacity: capacity - (overflow ? 1 : 0),
                                                        selected: selected)
        let natural = NotchLayout.shapeLength(cellCount: visible.count + (overflow ? 1 : 0), edge: notchEdge)
        let wraps = cutoutWidth > 0
            ? cutoutWidth + 2 * NotchLayout.ringMargin(for: notchEdge) + 2 * NotchLayout.curlRadius
            : 0
        let length = min(room, max(natural, wraps))
        self.edge = edge
        self.visible = visible
        hasOverflow = overflow
        self.length = length
        self.bezelInset = bezelInset
        self.screenWidth = screenWidth
        bodyDepth = NotchLayout.bodyDepth(for: notchEdge)
        depth = bezelInset + bodyDepth
        let labelGap = weeklyLine ? UsageNotchReading.stackedLabelGap : NotchLayout.ringLabelGap
        self.labelGap = labelGap
        // The ring, and the figures under it down to their baseline. The
        // body's end against the bezel is cut off by `bezelBleed`.
        let outset = outerRing ? UsageNotchReading.outerRingOutset : 0
        let figures = NotchLayout.ringDiameter
            + (readingLine ? labelGap + ReadingStack.font(UsageNotchReading.headlineSize).ascender : 0)
            + (weeklyLine ? UsageNotchReading.weeklyDepth : 0)
        let spare = bodyDepth - NotchLayout.bezelBleed - outset - figures
        cellsTop = (notchEdge == .top ? NotchLayout.bezelBleed : 0) + spare / 2 + outset
        cellExtent = bodyDepth - cellsTop
        cellsLead = NotchLayout.curlRadius + NotchLayout.padStart(for: notchEdge) + max(0, length - natural) / 2
    }

    /// A cell's centre, measured from the middle of the notch (and so of the
    /// screen). The overflow menu's cell for a provider it hides.
    func cellOffset(for index: Int) -> CGFloat {
        let pitch = NotchLayout.cellAlong(for: edge.notchEdge) + NotchLayout.cellSpacing
        let slot = visible.contains(index) ? index - visible.lowerBound : visible.count
        return cellsLead + NotchLayout.cellAlong(for: edge.notchEdge) / 2 + CGFloat(slot) * pitch - length / 2
    }
}

struct UsageNotch: View {
    let layout: UsageNotchLayout
    let providers: [UsageSnapshot.Provider]
    let settings: PhoneLinkRingSettings
    let selectedIndex: Int
    let detailsVisible: Bool
    let sessions: [UsageSnapshot.Session]
    let select: (String) -> Void

    var body: some View {
        let notchEdge = layout.edge.notchEdge
        let atTop = notchEdge == .top
        let body = layout.bodyDepth
        // `NotchViewModel.notchShape(for:)` away from the Mac's cutout, at the
        // medium size.
        var shape = SideNotchShape(edge: notchEdge)
        shape.cornerRadius = NotchLayout.cornerRadius
        shape.bezelHidden = NotchLayout.bezelBleed

        // Drawn as the Mac draws one copy: the surface at the copy's size, the
        // cells over it, all clipped by the outline, pushed a shade past the
        // bezel and cut off there. Always the solid black: on the phone the
        // notch grows out of the bezel and the island, which are black.
        return NotchSurface(shape: shape, style: .solid, glassSize: CGSize(width: layout.length, height: body))
            .frame(width: layout.length, height: body)
            .overlay(alignment: .topLeading) {
                cells
                    .padding(.leading, layout.cellsLead)
                    .padding(.top, layout.cellsTop)
            }
            .clipShape(shape)
            .offset(y: notchEdge.outward.y * NotchLayout.bezelBleed)
            .frame(width: layout.length, height: body, alignment: atTop ? .top : .bottom)
            .clipped()
            // The status bar is the bezel's: black from edge to edge, as the
            // island and the bezel are, and the notch hangs from its edge. Its
            // flares meet that edge, not the glass, so they stay the Mac's
            // modest curl rather than sweeping round the clock and battery.
            .padding(atTop ? .top : .bottom, layout.bezelInset)
            .background(alignment: atTop ? .top : .bottom) {
                Palette.notch
                    .frame(width: layout.screenWidth, height: layout.bezelInset)
                    .accessibilityHidden(true)
            }
    }

    private var cells: some View {
        let cellWidth = NotchLayout.cellAlong(for: layout.edge.notchEdge)
        return HStack(alignment: .top, spacing: NotchLayout.cellSpacing) {
            ForEach(layout.visible, id: \.self) { index in
                let provider = providers[index]
                let isSelected = index == selectedIndex
                Button {
                    select(provider.id)
                } label: {
                    DashboardRingCell(provider: provider, settings: settings,
                                      sessions: sessions.filter { $0.providerId == provider.id },
                                      glows: isSelected && detailsVisible, extent: layout.cellExtent,
                                      labelGap: layout.labelGap)
                        .frame(width: cellWidth)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint(isSelected && detailsVisible ? "Hides usage detail" : "Shows usage detail")
                .accessibilityIdentifier("usage-ring-\(provider.id)")
            }
            if layout.hasOverflow {
                Menu {
                    ForEach(providers.indices.filter { !layout.visible.contains($0) }, id: \.self) { index in
                        Button(providers[index].displayName) { select(providers[index].id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.headline)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(width: cellWidth, height: NotchLayout.cellExtent)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More providers")
            }
        }
    }
}

private struct DashboardRingCell: View {
    let provider: UsageSnapshot.Provider
    let settings: PhoneLinkRingSettings
    let sessions: [UsageSnapshot.Session]
    let glows: Bool

    /// The cell's height, the same for every ring so they stay in a row.
    let extent: CGFloat
    /// Closer when any ring in the notch has a weekly line under it.
    let labelGap: CGFloat

    private var weeklyReading: String? { provider.weeklyReading(settings) }

    private var reading: String {
        provider.headlineReading ?? provider.headline?.percent(remaining: settings.showsRemaining) ?? "—"
    }

    private var spokenReading: String {
        weeklyReading.map { "\(reading), \(provider.weekly?.label ?? "Weekly") \($0)" } ?? reading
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
        VStack(spacing: labelGap) {
            ProviderRing(
                usedFraction: provider.headline?.fraction,
                glyph: ProviderGlyph(rawValue: provider.glyph ?? ""),
                fallbackName: provider.displayName,
                customIconData: provider.customIcon,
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
                weeklyPaceMarkerFraction: provider.weeklyPace,
                glows: glows
            )
            .phoneLinkedRingAppearance(settings)
            .animation(NotchMotion.reading, value: glows)
            if settings.showsReading {
                let dimmed = settings.showsRemaining &&
                    (max(provider.headline?.fraction ?? 0, provider.weekly?.fraction ?? 0) >= 1)
                ReadingStack(headline: reading, weekly: weeklyReading,
                             headlineSize: UsageNotchReading.headlineSize, weeklySize: UsageNotchReading.weeklySize,
                             gap: UsageNotchReading.gap,
                             headlineColor: dimmed ? Palette.textSecondary : Palette.textPrimary,
                             alignment: .center)
                    .animation(NotchMotion.reading, value: spokenReading)
            }
        }
        .frame(height: extent, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(provider.displayName)
        .accessibilityValue(spokenReading)
    }
}

/// The reading under each of the dashboard's rings: the percentage at the
/// Mac's size, and the weekly one under it, smaller and grey.
enum UsageNotchReading {
    static let headlineSize = Typography.fontSize(capPixels: 27)
    static let weeklySize = Typography.fontSize(capPixels: 19)
    /// The percentage's figures to the weekly one's.
    static let gap = Design.px(9)
    /// From a ring to its percentage when the weekly one goes under that,
    /// in place of `NotchLayout.ringLabelGap`.
    static let stackedLabelGap = Design.px(15)
    /// How far a weekly ring drawn outside reaches past the ring itself.
    static var outerRingOutset: CGFloat {
        NotchLayout.weeklyOutsideRadius + NotchLayout.weeklyRingStroke / 2 - NotchLayout.ringDiameter / 2
    }
    /// What the weekly line adds under the percentage: its capitals and the
    /// gap above them.
    static var weeklyDepth: CGFloat { gap + ReadingStack.font(weeklySize).capHeight }
}

extension UsageSnapshot.Provider {
    /// The weekly percentage under the headline, whenever there's a weekly
    /// window apart from the headline and the headline is a percentage too.
    /// The Mac sends its own headline text with every reading, so it's what
    /// that text says that counts, not whether there is one.
    func weeklyReading(_ settings: PhoneLinkRingSettings) -> String? {
        guard headlineReading?.hasSuffix("%") != false,
              headline?.prefersUsedText != true, headline?.fraction != nil,
              let weekly, weekly.id != headline?.id
        else { return nil }
        return weekly.percent(remaining: settings.showsRemaining)
    }
}
