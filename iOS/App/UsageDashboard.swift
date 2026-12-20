import AVFoundation
import SwiftUI

/// The phone's one screen: the Mac's notch hanging from the top of the glass,
/// the selected provider's card hanging from its ring, and a dock at the
/// bottom that says where the reading came from and how fresh it is.
///
/// Laid out against the whole screen, not the safe area: the notch and the
/// card are centred on the glass, so an inset on one side only — the iPhone
/// Duo's open screen has one — never pushes them off the middle.
struct UsageDashboard: View {
    @Bindable var model: UsageModel
    @AppStorage("usageNotchEdge") private var notchEdge = UsageNotchEdge.top
    @AppStorage(IslandTrailing.storageKey) private var islandTrailing = IslandTrailing.secondRing
    @AppStorage(IslandProvider.storageKey) private var islandProvider = ""
    @State private var showingPairing = false
    @State private var showingSettings = false
    @State private var pairFromSettings = false
    @State private var detailsVisible = true
    /// The first provider whose card is up when several fit side by side.
    @State private var cardStart = 0
    /// How far a sideways swipe has pulled the card track, while it's held.
    /// Lets go back to nothing on its own if the scroll view takes the touch.
    @GestureState(resetTransaction: Transaction(animation: UsageDashboard.cardSlide))
    private var cardDrag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The cards gliding to a new selection: a little quicker and springier
    /// than `NotchMotion.glide`, as the track can be flicked.
    static let cardSlide = Animation.spring(response: 0.46, dampingFraction: 0.8)
    private var slide: Animation { reduceMotion ? NotchMotion.crossfade : Self.cardSlide }

    var body: some View {
        // The insets are read where the safe area still applies: a reader
        // that ignores it is told they're all zero, which put the rings under
        // the Dynamic Island and the dock on the home indicator. The layout
        // inside then takes the whole glass.
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            GeometryReader { proxy in
                Group {
                    if let snapshot = model.snapshot, !snapshot.providers.isEmpty {
                        dashboard(snapshot, size: proxy.size, insets: insets)
                    } else {
                        waiting(size: proxy.size, insets: insets)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea(.container)
        }
        .background { DashboardBackdrop().ignoresSafeArea() }
        .foregroundStyle(Palette.textPrimary)
        .tint(Palette.textPrimary)
        .onChange(of: model.detailsRequest) {
            withAnimation(NotchMotion.reading) { detailsVisible = true }
        }
        .sheet(isPresented: $showingSettings, onDismiss: {
            if pairFromSettings {
                pairFromSettings = false
                showingPairing = true
            }
        }) {
            SettingsSheet(model: model, notchEdge: $notchEdge, islandTrailing: $islandTrailing,
                          islandProvider: $islandProvider) {
                pairFromSettings = true
                showingSettings = false
            }
        }
        .sheet(isPresented: $showingPairing) { PairingSheet(model: model) }
    }

    // MARK: - Readings

    private func dashboard(_ snapshot: UsageSnapshot, size: CGSize, insets: EdgeInsets) -> some View {
        let providers = snapshot.providers
        let selected = providers.firstIndex { $0.id == model.selectedID } ?? 0
        let atTop = notchEdge == .top
        let beside = UsageDashboardLayout.docksBeside(size)
        let layout = UsageNotchLayout(count: providers.count, selected: selected, screenWidth: size.width,
                                      edge: notchEdge,
                                      bezelInset: atTop ? UsageDashboardLayout.topBand(topInset: insets.top)
                                          : insets.bottom,
                                      cutoutWidth: atTop ? UsageDashboardLayout.cutoutWidth(topInset: insets.top) : 0,
                                      clearance: atTop ? UsageDashboardLayout.statusBarClearance(
                                          topInset: insets.top, screenWidth: size.width) : 0,
                                      weeklyLine: snapshot.settings.showsReading
                                          && providers.contains { $0.weeklyReading(snapshot.settings) != nil },
                                      readingLine: snapshot.settings.showsReading,
                                      outerRing: WeeklyRing(rawValue: snapshot.settings.weeklyRing) == .outside
                                          && providers.contains { $0.weekly?.fraction != nil })
        let strip = UsageDashboardLayout.cardStrip(screenWidth: size.width, docksBeside: beside,
                                                   leadingInset: insets.leading, trailingInset: insets.trailing)
        let columns = UsageDashboardLayout.columns(stripWidth: strip.width, count: providers.count)
        let direction = notchEdge.notchEdge.tooltipDirection
        let shown = UsageDashboardLayout.cardWindow(count: providers.count, columns: columns, selected: selected,
                                                    previousStart: cardStart)
        let row = UsageDashboardLayout.cardRow(strip: strip, screenWidth: size.width, columns: shown.count,
                                               selectedColumn: selected - shown.lowerBound,
                                               ringOffset: layout.cellOffset(for: selected), direction: direction)
        // A lone card hangs from its ring by its tail. Each card on the track
        // wears the tail it will rest with, aimed at its own ring, so the one
        // gliding in arrives already pointing home.
        let tails: [CGFloat?] = providers.indices.map { index in
            guard shown.count == 1 else { return nil }
            return UsageDashboardLayout.cardRow(strip: strip, screenWidth: size.width, columns: 1, selectedColumn: 0,
                                                ringOffset: layout.cellOffset(for: index),
                                                direction: direction).tailOffset
        }
        let notch = UsageNotch(layout: layout, providers: providers, settings: snapshot.settings,
                               selectedIndex: selected, detailsVisible: detailsVisible,
                               sessions: snapshot.sessions) { id in
            withAnimation(NotchMotion.reading) {
                detailsVisible = providers[selected].id != id || !detailsVisible
            }
            model.selectedID = id
        }
        let status = statusArea(snapshot)
            .padding(.horizontal, 12)
            .padding(atTop ? .bottom : .top, atTop ? Self.dockInset(insets.bottom) : max(insets.top, 14))
        // With the dock at the bottom the cards stop short of it; with it
        // beside them they run to the bezel's own inset.
        let farEnd = beside ? (atTop ? insets.bottom : insets.top) : Self.dockGap

        return VStack(spacing: 0) {
            if atTop { notch } else if !beside { status }
            ScrollViewReader { scroll in
                ScrollView {
                    if detailsVisible {
                        cards(snapshot, shown: shown, selected: selected, row: row, tails: tails,
                              direction: direction)
                            .contentShape(Rectangle())
                            // A sideways swipe drags the track under the
                            // finger and lets go onto the neighbouring card.
                            .simultaneousGesture(cardSwipe(providers: providers, selected: selected,
                                                           shown: shown, step: row.cardWidth + UsageDashboardLayout.cardGap))
                            .padding(.top, atTop ? UsageDashboardLayout.tailGap : 16)
                            .padding(.bottom, atTop ? 16 : UsageDashboardLayout.tailGap)
                            .id("usage-card")
                            .transition(.opacity)
                    }
                }
                .defaultScrollAnchor(atTop ? .top : .bottom)
                .scrollIndicators(.hidden)
                .softScrollEdges(notchAtTop: atTop)
                // The mark sits midway in the space the pull opens above the
                // card: under a notch, down to the card itself, not its tail.
                .markRefreshable(midwayAbove: atTop
                                    ? UsageDashboardLayout.tailGap + UsageDashboardLayout.tailSize(for: direction).height
                                    : 16) {
                    await model.refresh(refreshProviders: true)
                }
                .onChange(of: model.selectedID) {
                    scroll.scrollTo("usage-card", anchor: atTop ? .top : .bottom)
                }
            }
            .padding(atTop ? .bottom : .top, farEnd)
            if atTop { if !beside { status } } else { notch }
        }
        // Remember where the cards are, so the next selection moves them as
        // little as it can.
        .onChange(of: shown) { cardStart = shown.lowerBound }
        .overlay(alignment: .trailing) {
            if beside { dockColumn(snapshot, trailingInset: insets.trailing) }
        }
        .overlay(alignment: .bottom) {
            if beside { besideBanner(bottomInset: insets.bottom) }
        }
    }

    /// The cards that are up: one under the notch on a phone, hanging from
    /// the selected ring by its tail; side by side on a wide screen, centred
    /// on the glass. A tap on a card selects it.
    ///
    /// Every card rides one track, the window's cards under the notch and the
    /// rest waiting in line past either end — on a phone, just off the glass.
    /// Selecting a card that isn't up, by its ring or by a swipe, slides the
    /// track along; the cards leaving swing away on their inner edge, shrink
    /// and fade, and the ones arriving swing in the same way.
    private func cards(_ snapshot: UsageSnapshot, shown: Range<Int>, selected: Int, row: UsageCardRow,
                       tails: [CGFloat?], direction: NotchEdge.TooltipDirection) -> some View {
        let providers = snapshot.providers
        let step = row.cardWidth + UsageDashboardLayout.cardGap
        // How far through a step the finger has pulled the track.
        let pulled = step > 0 ? cardDrag / step : 0
        return CardTrack(window: shown, cardWidth: row.cardWidth, gap: UsageDashboardLayout.cardGap,
                         leading: row.minX, offset: cardDrag, alignsBottom: direction == .up) {
            ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                let isUp = shown.contains(index)
                let place = CGFloat(index - shown.lowerBound) + pulled
                selectable(card(provider, snapshot: snapshot, width: row.cardWidth, direction: direction,
                                tailOffset: tails[index]),
                           provider: provider, isSelected: index == selected)
                    .modifier(CardDepth(away: place < 0 ? -place : max(0, place - CGFloat(shown.count - 1)),
                                        side: place < 0 ? .leading : .trailing,
                                        receded: shown.count > 1 && index != selected,
                                        reduceMotion: reduceMotion))
                    .zIndex(index == selected ? 1 : 0)
                    .allowsHitTesting(isUp)
                    .accessibilityHidden(!isUp)
            }
        }
        .animation(slide, value: shown)
        .animation(slide, value: selected)
        .animation(slide, value: row)
        .sensoryFeedback(.selection, trigger: selected)
    }

    /// The sideways swipe across the cards. The track follows the finger,
    /// stiffening past the last card or where there's no card to bring on,
    /// and a flick or a pull past a third of a card lets go onto the next.
    private func cardSwipe(providers: [UsageSnapshot.Provider], selected: Int, shown: Range<Int>,
                           step: CGFloat) -> some Gesture {
        func sideways(_ drag: DragGesture.Value) -> Bool {
            abs(drag.translation.width) > abs(drag.translation.height) * 1.2
        }
        func target(_ across: CGFloat) -> Int? {
            let target = selected + (across < 0 ? 1 : -1)
            return providers.indices.contains(target) ? target : nil
        }
        return DragGesture(minimumDistance: 12)
            .updating($cardDrag) { drag, pull, _ in
                guard sideways(drag) || pull != 0 else { return }
                let across = drag.translation.width
                // Side by side, a neighbour already up only takes the glow:
                // the track barely gives, as it has nowhere to go.
                let moves = target(across).map {
                    UsageDashboardLayout.cardWindow(count: providers.count, columns: shown.count, selected: $0,
                                                    previousStart: shown.lowerBound) != shown
                } ?? false
                pull = moves ? Self.rubberBand(across, free: step, limit: step * 0.2)
                    : Self.rubberBand(across, free: 0, limit: step * 0.12)
            }
            .onEnded { drag in
                guard sideways(drag) else { return }
                let flung = drag.predictedEndTranslation.width
                let across = abs(flung) > abs(drag.translation.width) ? flung : drag.translation.width
                guard abs(across) > step / 3, let next = target(across) else { return }
                withAnimation(slide) { model.selectedID = providers[next].id }
            }
    }

    /// Follows the finger freely for `free` points either way, then gives
    /// less and less, never more than `limit` further.
    private static func rubberBand(_ offset: CGFloat, free: CGFloat, limit: CGFloat) -> CGFloat {
        let past = abs(offset) - free
        guard past > 0, limit > 0 else { return offset }
        let give = limit * (1 - 1 / (past / limit * 0.55 + 1))
        return (free + give) * (offset < 0 ? -1 : 1)
    }

    private func selectable(_ card: some View, provider: UsageSnapshot.Provider, isSelected: Bool) -> some View {
        card
            .contentShape(Rectangle())
            .onTapGesture { if !isSelected { model.selectedID = provider.id } }
            .accessibilityAction(named: "Select") { model.selectedID = provider.id }
    }

    /// One provider's card on the Mac's solid black. With a `tailOffset` it
    /// is the Mac's tooltip outline, its tail welded on and aimed that far
    /// from the card's middle; without one it is the same card, tail-less,
    /// standing where it would with one.
    private func card(_ provider: UsageSnapshot.Provider, snapshot: UsageSnapshot, width: CGFloat,
                      direction: NotchEdge.TooltipDirection, tailOffset: CGFloat?) -> some View {
        let tail = UsageDashboardLayout.tailSize(for: direction)
        let tailEdge: Edge.Set = direction == .up ? .bottom : .top
        return PhoneProviderDetails(provider: provider, settings: snapshot.settings,
                                    sessions: snapshot.sessions, width: width)
            .padding(tailEdge, tail.height)
            .background {
                Group {
                    if let tailOffset {
                        TooltipSilhouette(direction: direction, tailOffset: tailOffset,
                                          tailScale: UsageDashboardLayout.tailScale)
                            .fill(Palette.card)
                    } else {
                        RoundedRectangle(cornerRadius: NotchLayout.cardCorner, style: .circular)
                            .fill(Palette.card)
                            .padding(tailEdge, tail.height)
                    }
                }
                .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
            }
    }

    // MARK: - Waiting

    /// Before there is a reading: one black panel — the card's own surface —
    /// centred in the space above the dock, so its words read on any part of
    /// the backdrop.
    private func waiting(size: CGSize, insets: EdgeInsets) -> some View {
        let beside = UsageDashboardLayout.docksBeside(size)
        return VStack(spacing: 0) {
            GeometryReader { area in
                ScrollView {
                    waitingPanel
                        .frame(maxWidth: 420)
                        .padding(.horizontal, 20)
                        .padding(.top, insets.top + 20)
                        .padding(.bottom, (beside ? insets.bottom : 0) + 20)
                        .frame(maxWidth: .infinity, minHeight: area.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                // The panel starts below the status bar; the mark sits there.
                .markRefreshable(markCentre: insets.top + 2) { await model.refresh(refreshProviders: true) }
            }
            if !beside {
                statusArea(nil)
                    .padding(.horizontal, 12)
                    .padding(.bottom, Self.dockInset(insets.bottom))
            }
        }
        .overlay(alignment: .trailing) {
            if beside { dockColumn(nil, trailingInset: insets.trailing) }
        }
        .overlay(alignment: .bottom) {
            if beside { besideBanner(bottomInset: insets.bottom) }
        }
    }

    private var waitingPanel: some View {
        VStack(spacing: 24) {
            if model.snapshot != nil {
                panelHeading("chart.bar", title: Text("No providers are reporting usage"))
                refreshButton
            } else if let connection = model.connection {
                if connection.relayOrigin != nil {
                    panelHeading("laptopcomputer", title: Text("Choose a computer"),
                                 detail: Text("Select a computer linked to this relay to see its rings."))
                    VStack(spacing: 10) { macChoices }
                        .buttonStyle(PanelButtonStyle())
                        .font(.subheadline)
                } else {
                    panelHeading("wifi", title: Text("Waiting for \(connection.name)"),
                                 detail: Text("Connect to the computer’s network and refresh."))
                    refreshButton
                }
            } else {
                VStack(spacing: 10) {
                    Wordmark(size: 30)
                        .accessibilityAddTraits(.isHeader)
                    Text("Scan a code from your relay dashboard or Codenotch on your computer.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.textSecondary)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 10) {
                    Button {
                        showingPairing = true
                    } label: {
                        Label("Pair Device", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    Button("Try demo rings") {
                        detailsVisible = true
                        Task { await model.demo() }
                    }
                    .buttonStyle(PanelButtonStyle())
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: NotchLayout.cardCorner, style: .circular))
        .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
    }

    private func panelHeading(_ symbol: String, title: Text, detail: Text? = nil) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .frame(height: 52)
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            title
                .font(Brand.display(.title3, size: 18))
                .accessibilityAddTraits(.isHeader)
            if let detail {
                detail
                    .font(.subheadline)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var refreshButton: some View {
        Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await model.refresh(refreshProviders: true) }
        }
        .buttonStyle(PanelButtonStyle())
        .disabled(model.isBusy)
    }

    // MARK: - The dock

    /// Off the home indicator by its own inset, less the slack it leaves; a
    /// screen with none still keeps the dock clear of the edge.
    private static func dockInset(_ bottom: CGFloat) -> CGFloat { max(bottom - 8, 14) }

    /// Clear air between the cards and the dock, so a long card fades out
    /// above the dock instead of running into it.
    private static let dockGap: CGFloat = 12

    /// The dock along the bottom of a phone, with the error over it when
    /// there is one.
    private func statusArea(_ snapshot: UsageSnapshot?) -> some View {
        VStack(spacing: 10) {
            if let message = model.message { banner(message) }
            dockBar(snapshot)
                .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
        }
        .frame(maxWidth: 480)
        .animation(NotchMotion.reading, value: model.message)
    }

    /// Settings, where the reading came from, and the Live Activity, in one
    /// black capsule along the bottom, Go Live at the far end.
    private func dockBar(_ snapshot: UsageSnapshot?) -> some View {
        HStack(spacing: 10) {
            settingsButton
            dockStatus(snapshot, upright: false)
            Spacer(minLength: 0)
            if model.canStart || model.liveID != nil { liveButton(upright: false) }
        }
        .padding(10)
        .frame(minHeight: 64)
        .background(Palette.notch, in: Capsule())
    }

    /// The same capsule stood on end on a wide screen: as wide as the bar
    /// along a phone's bottom is tall, centred top to bottom in the slot at
    /// the right edge, so the cards get the screen's whole height. Its words
    /// stay upright, wrapped to its width. Go Live leads at the top and
    /// Settings sits at the foot, each as round as the capsule's ends.
    private func dockColumn(_ snapshot: UsageSnapshot?, trailingInset: CGFloat) -> some View {
        VStack(spacing: 14) {
            if model.canStart || model.liveID != nil { liveButton(upright: true) }
            dockStatus(snapshot, upright: true)
            settingsButton
        }
        .padding(.vertical, 10)
        .frame(width: UsageDashboardLayout.dockColumnWidth)
        .background(Palette.notch, in: Capsule())
        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
        .frame(width: UsageDashboardLayout.dockSlotWidth(trailingInset: trailingInset))
    }

    /// The error, when the dock is stood on end: along the bottom, centred
    /// under the cards, where a phone shows it over its dock.
    private func besideBanner(bottomInset: CGFloat) -> some View {
        VStack {
            if let message = model.message {
                banner(message)
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, UsageDashboardLayout.gutter)
                    .padding(.bottom, Self.dockInset(bottomInset))
            }
        }
        .animation(NotchMotion.reading, value: model.message)
    }

    /// The error that used to sit under the notch: by the dock, with a retry,
    /// or for a pairing error a close button.
    private func banner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(Palette.critical)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let details = model.messageDetails { ErrorDetailsButton(details: details) }
            if model.messageHeld {
                // A pairing error stays until it's closed: Retry would only
                // refresh the pairing already in place.
                Button {
                    model.dismissMessage()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .frame(width: 40, height: 40)
                        .background(Self.chip, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            } else if model.connection != nil || model.isDemo {
                Button("Retry") { Task { await model.refresh(refreshProviders: true) } }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .background(Self.chip, in: Capsule())
                    .buttonStyle(.plain)
                    .disabled(model.isBusy)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("phone-link-status")
    }

    @ViewBuilder
    private func dockStatus(_ snapshot: UsageSnapshot?, upright: Bool) -> some View {
        if let snapshot {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let status = ReadingStatus(readingDate: snapshot.server.readingDate, now: context.date,
                                           refreshFailed: model.refreshFailed)
                dockLines(title: snapshot.server.name,
                          detail: status.text(readingDate: snapshot.server.readingDate, now: context.date),
                          dot: status.color, upright: upright)
            }
        } else if let connection = model.connection {
            dockLines(title: connection.name,
                      detail: model.refreshFailed ? String(localized: "Offline")
                          : connection.relayOrigin != nil && connection.relaySourceID == nil
                          ? String(localized: "Choose a computer") : String(localized: "Waiting for a reading"),
                      dot: model.refreshFailed ? Palette.critical : Palette.watch, upright: upright)
        } else {
            // Upright there is room for the state alone.
            dockLines(title: String(localized: "Not paired"),
                      detail: upright ? String(localized: "Not paired") : String(localized: "Pair to see your computer’s rings"),
                      dot: nil, upright: upright)
        }
    }

    /// Where the reading came from over how fresh it is. Upright, in the
    /// dock stood on end, a Mac's name would wrap even when short, so only
    /// the dot shows, with how fresh the reading is centred beneath it.
    /// VoiceOver still reads the name.
    @ViewBuilder
    private func dockLines(title: String, detail: String, dot: Color?, upright: Bool) -> some View {
        Group {
            if upright {
                VStack(spacing: 6) {
                    if let dot { statusDot(dot) }
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(4)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: UsageDashboardLayout.dockColumnWidth - 10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title == detail ? Text(detail) : Text(verbatim: "\(title), \(detail)"))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let dot { statusDot(dot) }
                        Text(detail).lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("usage-status")
    }

    private func statusDot(_ colour: Color) -> some View {
        Circle()
            .fill(colour)
            .frame(width: 7, height: 7)
            .shadow(color: colour.opacity(0.8), radius: 3)
            .accessibilityHidden(true)
    }

    private static let chip = Color(white: 0.11)

    private var settingsButton: some View {
        Button {
            showingSettings = true
        } label: {
            Image(systemName: "gearshape")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .background(Self.chip, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("usage-settings")
    }

    /// Go Live, or the running activity's End. Upright, it's a capsule on
    /// end, the settings button's width, its words stacked under the glyph.
    private func liveButton(upright: Bool) -> some View {
        let arrangement = upright ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 8))
        let going = model.liveID == nil
        return Button {
            Task { await model.toggleLiveActivity() }
        } label: {
            Group {
                if going {
                    arrangement {
                        LiveGlyph()
                        Text("Go Live")
                            .lineLimit(upright ? 2 : 1)
                            // Narrower than the capsule, so it breaks
                            // between the words rather than at its edges.
                            .frame(width: upright ? 34 : nil)
                    }
                    .foregroundStyle(.black)
                } else {
                    // Built as Go Live is: what's on the air, then the words.
                    arrangement {
                        LiveDot(color: LiveEnd.ink)
                            .frame(width: 16, height: 16)
                        Text("End Live")
                            .lineLimit(upright ? 2 : 1)
                            .frame(width: upright ? 34 : nil)
                    }
                    .foregroundStyle(LiveEnd.ink)
                }
            }
            .font(upright ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.leading, upright ? 0 : 12)
            .padding(.trailing, upright ? 0 : 16)
            .padding(.vertical, upright ? 14 : 0)
            .frame(width: upright ? 44 : nil)
            .frame(minHeight: 44)
            .background(going ? Color.white : LiveEnd.fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: !upright, vertical: true)
        .disabled(!model.canStart && model.liveID == nil)
        .accessibilityLabel(model.liveID == nil ? "Start Live Activity" : "End Live Activity")
        .accessibilityIdentifier("live-activity-toggle")
    }

    @ViewBuilder
    private var macChoices: some View {
        if model.relaySources.isEmpty {
            Text("Link a computer in the relay dashboard, then refresh.")
                .foregroundStyle(.secondary)
            Button("Refresh Computers", systemImage: "arrow.clockwise") {
                Task { await model.refresh() }
            }
            .disabled(model.isBusy)
        } else {
            ForEach(model.relaySources) { source in
                Button(source.name, systemImage: "laptopcomputer") {
                    Task { await model.chooseMac(source) }
                }
                .disabled(model.isBusy)
            }
        }
    }
}

/// How fresh the reading on screen is, for the dock's dot and line.
enum ReadingStatus: Equatable {
    case fresh
    /// No reading for five minutes — the Live Activity's own stale point,
    /// where its green dot gives way to the reading's age.
    case stale
    /// The last refresh failed; what is on screen is the last that arrived.
    case offline

    static let staleAfter = RingActivity.freshFor

    init(readingDate: Date, now: Date, refreshFailed: Bool) {
        if refreshFailed {
            self = .offline
        } else if now.timeIntervalSince(readingDate) >= Self.staleAfter {
            self = .stale
        } else {
            self = .fresh
        }
    }

    var color: Color {
        switch self {
        case .fresh: Palette.ample
        case .stale: Palette.watch
        case .offline: Palette.critical
        }
    }

    func text(readingDate: Date, now: Date) -> String {
        let age = max(0, now.timeIntervalSince(readingDate))
        let minutes = Int(age / 60)
        let ago: String = switch age {
        case ..<60: String(localized: "just now")
        case ..<3_600: String(localized: "\(minutes) min ago")
        default: String(localized: "at \(readingDate.formatted(date: Calendar.current.isDate(readingDate, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened))")
        }
        return switch self {
        case .fresh: String(localized: "Updated \(ago)")
        case .stale: String(localized: "Last reading \(ago)")
        case .offline: String(localized: "Offline · last reading \(ago)")
        }
    }
}

private extension View {
    func softScrollEdges(notchAtTop: Bool) -> some View {
        modifier(SoftScrollEdges(notchAtTop: notchAtTop))
    }
}

/// Softens the cards' scroll view at both ends rather than cutting a card off
/// square. Toward the dock the edge always fades, and the card's own padding
/// there is as deep, so its end scrolls clear. At the notch the fade comes in
/// only as a card runs on under it: at rest the tail meets the notch whole.
private struct SoftScrollEdges: ViewModifier {
    let notchAtTop: Bool
    /// How far the card has run on under the notch, up to the fade's depth.
    @State private var underNotch: CGFloat = 0

    static let farDepth: CGFloat = 16
    static let notchDepth: CGFloat = 32

    func body(content: Content) -> some View {
        tracking(content).mask {
            VStack(spacing: 0) {
                if notchAtTop { notchFade } else { farFade }
                Rectangle()
                if notchAtTop { farFade } else { notchFade }
            }
        }
    }

    private var farFade: some View {
        LinearGradient(colors: [.black, .clear], startPoint: notchAtTop ? .top : .bottom,
                       endPoint: notchAtTop ? .bottom : .top)
            .frame(height: Self.farDepth)
    }

    /// Eased, so the card dissolves into the notch without a line where the
    /// fade begins.
    private var notchFade: some View {
        let strength = underNotch / Self.notchDepth
        let stops = [(0, 0.0), (0.35, 0.55), (0.7, 0.9), (1, 1.0)].map { location, opacity in
            Gradient.Stop(color: .black.opacity(1 - strength * (1 - opacity)), location: location)
        }
        return LinearGradient(stops: stops, startPoint: notchAtTop ? .top : .bottom,
                              endPoint: notchAtTop ? .bottom : .top)
            .frame(height: Self.notchDepth)
    }

    @ViewBuilder private func tracking(_ content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                let under = notchAtTop
                    ? geometry.contentOffset.y + geometry.contentInsets.top
                    : geometry.contentSize.height + geometry.contentInsets.bottom
                        - geometry.containerSize.height - geometry.contentOffset.y
                return min(max(under, 0), Self.notchDepth)
            } action: { _, under in
                underNotch = under
            }
        } else {
            content
        }
    }
}

/// Cards side by side on one track: the window's cards from `leading`, the
/// rest in line past either end of them. Only the window's cards set its
/// height, so a long card waiting off to one side leaves nothing to scroll.
private struct CardTrack: Layout {
    var window: Range<Int>
    var cardWidth: CGFloat
    var gap: CGFloat
    var leading: CGFloat
    /// How far a swipe has pulled the whole track along.
    var offset: CGFloat = 0
    /// Under a notch at the bottom, the cards stand on the track's floor.
    var alignsBottom: Bool

    private var card: ProposedViewSize { ProposedViewSize(width: cardWidth, height: nil) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let up = window.clamped(to: subviews.indices)
        let height = up.map { subviews[$0].sizeThatFits(card).height }.max() ?? 0
        let span = CGFloat(up.count) * (cardWidth + gap) - gap
        return CGSize(width: proposal.width ?? leading + max(0, span), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for index in subviews.indices {
            let height = subviews[index].sizeThatFits(card).height
            let x = bounds.minX + leading + offset + CGFloat(index - window.lowerBound) * (cardWidth + gap)
            subviews[index].place(at: CGPoint(x: x, y: alignsBottom ? bounds.maxY - height : bounds.minY),
                                  anchor: .topLeading, proposal: card)
        }
    }
}

/// A card's depth on the track, by how many card-widths it is `away` from the
/// cards that are up. Leaving, it swings away on the edge nearest them like
/// a door closing, shrinks toward that edge, softens and fades, gone a whole
/// card out. Side by side, the cards that aren't selected sit a
/// touch back and dimmer, so the selected one stands forward under its ring.
private struct CardDepth: ViewModifier {
    var away: CGFloat
    var side: HorizontalEdge
    var receded: Bool
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        let near = min(away, 1)
        let hinge: UnitPoint = side == .leading ? .trailing : .leading
        // Gone by the time it's a whole card out: on a phone the next card
        // waits just past the edge, and none of it may show at rest.
        // Held mostly solid until it's well on its way, so halfway through a
        // swipe neither card has gone to mist.
        let fade = max(0, 1 - pow(near, 1.8))
        if reduceMotion {
            content.opacity(fade * (receded ? 0.85 : 1))
        } else {
            content
                .scaleEffect((1 - 0.14 * near) * (receded ? 0.97 : 1), anchor: hinge)
                .rotation3DEffect(.degrees(Double(near) * 34 * (side == .leading ? -1 : 1)),
                                  axis: (x: 0, y: 1, z: 0), anchor: hinge, perspective: 0.5)
                .blur(radius: 4 * near * near)
                .opacity(fade * (receded ? 0.85 : 1))
        }
    }
}

/// The pair page's buttons: a white capsule for the one to press, the dock's
/// dark chip for the rest. Full width in the panel, a comfortable target.
struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    /// Red words on the dark chip, for Disconnect.
    var destructive = false
    /// Red words on a red-tinted chip, for End Live.
    var ending = false
    @Environment(\.isEnabled) private var isEnabled

    private var ink: Color {
        prominent ? .black : ending ? LiveEnd.ink : destructive ? Palette.critical : Palette.textPrimary
    }

    private var fill: Color {
        prominent ? .white : ending ? LiveEnd.fill : Color(white: 0.15)
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(ink)
            // Two to a row on a narrow phone: shrink a little rather than wrap.
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// A small ring on the white Go Live button: what the island will show.
struct LiveGlyph: View {
    var body: some View {
        ZStack {
            Circle().stroke(.black.opacity(0.15), lineWidth: 2.6)
            Circle()
                .trim(from: 0, to: 0.62)
                .stroke(Color(hex: Palette.amplePair.light), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// End Live's colours: the critical red lifted to read on the dark, over a
/// chip tinted with it — 5.3:1.
enum LiveEnd {
    static let ink = Color(hex: 0xFF6A3D)
    static let fill = Color(hex: 0x4A1405)
}

/// The running Live Activity's dot, breathing unless motion is reduced.
struct LiveDot: View {
    var color: Color = Palette.ample
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .background {
                Circle()
                    .stroke(color.opacity(pulsing ? 0 : 0.7), lineWidth: 2)
                    .scaleEffect(pulsing ? 2.4 : 1)
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulsing = true }
            }
            .accessibilityHidden(true)
    }
}

/// Pairing, dressed like settings: the backdrop, one black panel, the scan
/// to press first and a link to paste for when there's no camera to hand.
private struct PairingSheet: View {
    @Bindable var model: UsageModel
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var scanning = false
    @FocusState private var linkFocused: Bool

    private var canScan: Bool { QRScanner.isAvailable }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SheetHeader(title: "Pair Device") { dismiss() }
                VStack(spacing: 22) {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 40))
                            .frame(height: 52)
                            .padding(.bottom, 4)
                            .accessibilityHidden(true)
                        Text("Scan a pairing code")
                            .font(Brand.display(.title3, size: 18))
                            .accessibilityAddTraits(.isHeader)
                        Text("For remote access, choose Add phone in your relay dashboard. For a direct connection, use Connect a Phone in Codenotch.")
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                    Button {
                        scanning = true
                    } label: {
                        Label("Scan QR Code", systemImage: "camera.viewfinder")
                    }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .disabled(!canScan)

                    HStack(spacing: 10) {
                        Rectangle().fill(SettingsStyle.rule).frame(height: 1)
                        Text("or paste a link")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize()
                        Rectangle().fill(SettingsStyle.rule).frame(height: 1)
                    }

                    VStack(spacing: 10) {
                        TextField("", text: $link, prompt: Text("Pairing link").foregroundStyle(Palette.textSecondary))
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .focused($linkFocused)
                            .onSubmit { submit(link) }
                            .padding(.horizontal, 18)
                            .frame(minHeight: 48)
                            .background(SettingsStyle.chip, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(linkFocused ? Color.white.opacity(0.6) : .clear, lineWidth: 1.5)
                            }
                            .accessibilityLabel("Pairing link")
                        Button("Connect") { submit(link) }
                            .buttonStyle(PanelButtonStyle())
                            .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.isBusy)
                    }

                    if let message = model.message {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(Palette.critical)
                                .accessibilityHidden(true)
                            Text(message)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let details = model.messageDetails {
                                ErrorDetailsButton(details: details)
                                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                            }
                        }
                        .font(.footnote)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 26)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: NotchLayout.cardCorner, style: .circular))
                .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background { DashboardBackdrop().ignoresSafeArea() }
        .foregroundStyle(Palette.textPrimary)
        .tint(Palette.textPrimary)
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $scanning) {
            QRScanner { code in
                scanning = false
                submit(code)
            }
            .ignoresSafeArea()
        }
    }

    private func submit(_ value: String) {
        Task {
            await model.pair(value)
            if model.connection != nil, model.message == nil { dismiss() }
        }
    }
}

/// Reads a pairing QR code with the back camera. The iPhone Duo's inner
/// screen runs this portrait-only app in landscape too, so the preview fills
/// whatever space it gets and a rotation coordinator keeps the picture level.
private struct QRScanner: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    static var isAvailable: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        return AVCaptureDevice.default(for: .video) != nil && status != .denied && status != .restricted
    }

    func makeUIViewController(context: Context) -> QRScannerController { QRScannerController(onCode: onCode) }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {}
}

private final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onCode: (String) -> Void
    private let session = AVCaptureSession()
    /// Shared, so a scanner closing and the next one opening start and stop
    /// their sessions in order.
    private static let sessionQueue = DispatchQueue(label: "com.bballdavis.codenotchlive.scanner")
    private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
    private var output: AVCaptureMetadataOutput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var visible = false
    private var handled = false

    init(onCode: @escaping (String) -> Void) {
        self.onCode = onCode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        Task { @MainActor in
            guard await AVCaptureDevice.requestAccess(for: .video) else { return showUnavailable() }
            configure()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        startIfReady()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = view.bounds
        CATransaction.commit()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        output?.setMetadataObjectsDelegate(nil, queue: nil)
        Self.sessionQueue.async { [session] in session.stopRunning() }
    }

    /// Starts the camera only while the scanner is on screen: permission can
    /// arrive after the sheet has already gone.
    private func startIfReady() {
        guard visible, let output else { return }
        output.setMetadataObjectsDelegate(self, queue: .main)
        Self.sessionQueue.async { [session] in session.startRunning() }
    }

    private func showUnavailable() {
        let label = UILabel()
        label.text = L10n.t("The camera isn’t available. Paste the pairing link instead.")
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24)
        ])
    }

    private func configure() {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera) else { return showUnavailable() }
        let output = AVCaptureMetadataOutput()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            return showUnavailable()
        }
        session.addInput(input)
        session.addOutput(output)
        output.metadataObjectTypes = [.qr]
        session.commitConfiguration()
        self.output = output

        // Follows the preview's window, not the declared orientations, so the
        // picture stays level as the Duo rotates, folds or resizes the scene.
        let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: preview)
        rotation = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview,
                                                  options: [.initial, .new]) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async {
                guard let connection = self?.preview.connection, connection.isVideoRotationAngleSupported(angle) else { return }
                connection.videoRotationAngle = angle
            }
        }
        startIfReady()
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !handled else { return }
        for case let object as AVMetadataMachineReadableCodeObject in metadataObjects {
            guard let code = object.stringValue,
                  (try? PhonePairingLink(code)) != nil || (try? RelayInvite(code)) != nil else { continue }
            handled = true
            Self.sessionQueue.async { [session] in session.stopRunning() }
            onCode(code)
            return
        }
    }
}
