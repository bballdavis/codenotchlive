import SwiftUI

/// Settings in the dashboard's own dress: its backdrop behind black panels
/// cut like its cards. Each choice shows what it does — where the notch will
/// hang, the lock screen's card and the island as they'll look — drawn from
/// the reading on screen, or the demo's when there isn't one yet.
struct SettingsSheet: View {
    @Bindable var model: UsageModel
    @Binding var notchEdge: UsageNotchEdge
    @Binding var islandTrailing: IslandTrailing
    /// The provider pinned to the island's left; empty for the fullest ring.
    @Binding var islandProvider: String
    @AppStorage(LiveBackground.storageKey) private var liveBackground = LiveBackground.backdrop
    @AppStorage(LiveSize.storageKey, store: AppGroup.defaults) private var liveSize = LiveSize.compact
    @AppStorage(GoLiveAutomatically.storageKey) private var goLiveAutomatically = false
    /// Closes settings and opens pairing.
    let pair: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var preview: UsageSnapshot { model.snapshot ?? .demo }
    private var pinnedID: String? { islandProvider.isEmpty ? nil : islandProvider }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                SheetHeader(title: "Settings") { dismiss() }
                if let message = model.message { messagePanel(message) }
                connectionPanel
                liveActivityPanel
                notchPanel
                if let snapshot = model.snapshot { ringsPanel(snapshot.settings) }
                footer
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { DashboardBackdrop().ignoresSafeArea() }
        .foregroundStyle(Palette.textPrimary)
        .tint(Palette.textPrimary)
        .presentationDragIndicator(.visible)
        .onChange(of: islandTrailing) { Task { await model.islandChanged() } }
        .onChange(of: islandProvider) { Task { await model.islandChanged() } }
        .onChange(of: liveBackground) { Task { await model.islandChanged() } }
        .onChange(of: liveSize) { Task { await model.lockScreenSizeChanged() } }
    }

    // MARK: - Connection

    private var connectionPanel: some View {
        SettingsPanel("Connection", symbol: "link") {
            HStack(spacing: 14) {
                Image(systemName: connectionSymbol)
                    .font(.title3.weight(.medium))
                    .frame(width: 48, height: 48)
                    .background(SettingsStyle.chip, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(connectionTitle)
                        .font(.headline)
                        .lineLimit(1)
                    connectionDetail
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)

            if model.connection?.relayOrigin != nil { macList }

            HStack(spacing: 10) {
                if model.connection != nil || model.snapshot != nil {
                    Button {
                        Task { await model.refresh(refreshProviders: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PanelButtonStyle())
                    .disabled(model.isBusy)
                }
                Button(action: pair) {
                    Label(model.connection == nil ? "Pair Device" : "Pair Again", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(PanelButtonStyle(prominent: model.connection == nil))
            }
            .font(.subheadline)

            if model.connection != nil || model.isDemo {
                Button(role: .destructive) {
                    Task { await model.disconnect() }
                } label: {
                    Label(model.connection == nil ? "End Demo" : "Disconnect",
                          systemImage: model.connection == nil ? "xmark" : "link.badge.minus")
                }
                .buttonStyle(PanelButtonStyle(destructive: true))
                .font(.subheadline)
                .disabled(model.isBusy)
            }
        }
    }

    private var connectionSymbol: String {
        if model.isDemo { return "sparkles" }
        guard let connection = model.connection else { return "iphone.and.arrow.forward" }
        return connection.relayOrigin == nil ? "laptopcomputer" : "antenna.radiowaves.left.and.right"
    }

    private var connectionTitle: String {
        if model.isDemo { return String(localized: "Demo rings") }
        return model.connection?.name ?? String(localized: "Not paired")
    }

    /// Where the reading came from and how fresh it is: the dock's line.
    @ViewBuilder
    private var connectionDetail: some View {
        if model.isDemo {
            detailLine(String(localized: "Pair to see your own computer’s rings"), dot: nil)
        } else if let snapshot = model.snapshot {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let status = ReadingStatus(readingDate: snapshot.server.readingDate, now: context.date,
                                           refreshFailed: model.refreshFailed)
                let source = model.connection?.relayOrigin != nil ? "\(snapshot.server.name) · " : ""
                detailLine(source + status.text(readingDate: snapshot.server.readingDate, now: context.date),
                           dot: status.color)
            }
        } else if let connection = model.connection {
            detailLine(model.refreshFailed ? String(localized: "Offline")
                       : connection.relayOrigin != nil && connection.relaySourceID == nil
                       ? String(localized: "Choose a computer") : String(localized: "Waiting for a reading"),
                       dot: model.refreshFailed ? Palette.critical : Palette.watch)
        } else {
            detailLine(String(localized: "Scan a code from your relay or Codenotch"), dot: nil)
        }
    }

    private func detailLine(_ text: String, dot: Color?) -> some View {
        HStack(spacing: 6) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 7, height: 7)
                    .shadow(color: dot.opacity(0.8), radius: 3)
            }
            Text(text).lineLimit(2)
        }
        .font(.subheadline)
        .foregroundStyle(Palette.textSecondary)
    }

    /// The computers on this relay, the one showing ticked. A tap switches.
    private var macList: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSubheading("Computers on this relay")
            VStack(spacing: 0) {
                if model.relaySources.isEmpty {
                    Text("Link a computer in the relay dashboard, then refresh.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 14)
                }
                ForEach(Array(model.relaySources.enumerated()), id: \.element.id) { index, source in
                    if index > 0 { Rectangle().fill(SettingsStyle.rule).frame(height: 1) }
                    let chosen = model.connection?.relaySourceID == source.id
                    Button {
                        Task { await model.chooseMac(source) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "laptopcomputer")
                                .foregroundStyle(Palette.textSecondary)
                            Text(source.name).lineLimit(1)
                            Spacer(minLength: 8)
                            if chosen {
                                Image(systemName: "checkmark").font(.subheadline.weight(.bold))
                            }
                        }
                        .font(.body.weight(chosen ? .semibold : .regular))
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isBusy || chosen)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .background(SettingsStyle.chip, in: RoundedRectangle(cornerRadius: SettingsStyle.innerCorner,
                                                                 style: .continuous))
        }
    }

    // MARK: - Live Activity

    private var liveActivityPanel: some View {
        let rings = preview.activityContent(islandTrailing: .secondRing, pinnedID: pinnedID,
                                            background: liveBackground)
        let percent = preview.activityContent(islandTrailing: .percentage, pinnedID: pinnedID,
                                              background: liveBackground)
        return SettingsPanel("Live Activity", symbol: "dot.radiowaves.left.and.right",
                             footer: preview.providers.count > 1 ? nil
                                : "With one provider, the island shows its percentage beside the ring.") {
            VStack(alignment: .leading, spacing: 10) {
                SettingsSubheading("Lock Screen")
                // Each size drawn as it will be, so the two can be held up
                // against each other.
                ChoiceTile(title: "Compact", selected: liveSize == .compact, previewHeight: nil) {
                    liveSize = .compact
                } preview: {
                    LockScreenPreview(state: lockScreen(.compact))
                }
                ChoiceTile(title: "Large", selected: liveSize == .large, previewHeight: nil) {
                    liveSize = .large
                } preview: {
                    LockScreenPreview(state: lockScreen(.large))
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                SettingsSubheading("Background")
                HStack(spacing: 10) {
                    ChoiceTile(title: "Backdrop", selected: liveBackground == .backdrop,
                               previewHeight: Self.islandPreviewHeight) {
                        liveBackground = .backdrop
                    } preview: {
                        BackgroundSwatch(background: .backdrop)
                    }
                    ChoiceTile(title: "Glass", selected: liveBackground == .glass,
                               previewHeight: Self.islandPreviewHeight) {
                        liveBackground = .glass
                    } preview: {
                        BackgroundSwatch(background: .glass)
                    }
                }
            }

            liveButton
            automaticToggle

            VStack(alignment: .leading, spacing: 10) {
                SettingsSubheading("Dynamic Island")
                HStack(spacing: 10) {
                    ChoiceTile(title: "Two rings", selected: islandTrailing == .secondRing,
                               previewHeight: Self.islandPreviewHeight) {
                        islandTrailing = .secondRing
                    } preview: {
                        IslandPreview(state: rings)
                    }
                    ChoiceTile(title: "Ring and %", selected: islandTrailing == .percentage,
                               previewHeight: Self.islandPreviewHeight) {
                        islandTrailing = .percentage
                    } preview: {
                        IslandPreview(state: percent)
                    }
                }
            }

            if preview.providers.count > 1 { islandRingPicker }
        }
    }

    /// The lock screen's card at `size`, from the reading on screen.
    private func lockScreen(_ size: LiveSize) -> RingActivity.ContentState {
        preview.activityContent(islandTrailing: islandTrailing, pinnedID: pinnedID, background: liveBackground,
                                size: size)
    }

    /// A strip of backdrop just deep enough to hang the island in.
    private static let islandPreviewHeight: CGFloat = 54

    /// Go Live, or End: the dock's button, across the panel.
    private var liveButton: some View {
        Button {
            Task { await model.toggleLiveActivity() }
        } label: {
            if model.liveID == nil {
                HStack(spacing: 8) {
                    LiveGlyph()
                    Text("Go Live")
                }
            } else {
                HStack(spacing: 8) {
                    LiveDot(color: LiveEnd.ink)
                        .frame(width: 16, height: 16)
                    Text("End Live")
                }
            }
        }
        .buttonStyle(PanelButtonStyle(prominent: model.liveID == nil, ending: model.liveID != nil))
        .disabled(!model.canStart && model.liveID == nil)
        .accessibilityLabel(model.liveID == nil ? "Start Live Activity" : "End Live Activity")
    }

    /// Going live as the app opens, until the activity is ended. Turning it
    /// on goes live now too; turning it off leaves a running activity be.
    private var automaticToggle: some View {
        Toggle(isOn: $goLiveAutomatically) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Go live automatically")
                Text("When the app opens. After you end it, it stays off until the app is next launched.")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
        }
        .font(.subheadline)
        .tint(Palette.ample)
        .onChange(of: goLiveAutomatically) {
            if goLiveAutomatically { Task { await model.goLiveIfNot() } }
        }
    }

    /// Which ring leads the island: the fullest, whichever that is, or one
    /// provider's, always.
    private var islandRingPicker: some View {
        let providers = preview.providers
        let pinnedShown = providers.contains { $0.id == islandProvider }
        return VStack(alignment: .leading, spacing: 10) {
            SettingsSubheading("Island ring")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    RingChip(title: Text("Fullest"), selected: !pinnedShown) {
                        Image(systemName: "chart.bar.fill")
                            .font(.footnote.weight(.semibold))
                            .frame(width: 22, height: 22)
                    } action: {
                        islandProvider = ""
                    }
                    ForEach(providers, id: \.id) { provider in
                        RingChip(title: Text(verbatim: provider.displayName),
                                 selected: provider.id == islandProvider) {
                            PhoneProviderRing(ring: provider.ring(window: provider.compactWindow),
                                              settings: preview.settings, size: 22)
                        } action: {
                            islandProvider = provider.id
                        }
                    }
                }
                .padding(2)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Notch

    private var notchPanel: some View {
        SettingsPanel("Notch", symbol: "rectangle.topthird.inset.filled",
                      footer: "The dock moves to the other end.") {
            HStack(spacing: 10) {
                ForEach(UsageNotchEdge.allCases, id: \.self) { edge in
                    ChoiceTile(title: edge.title, selected: notchEdge == edge) {
                        withAnimation(NotchMotion.reading) { notchEdge = edge }
                    } preview: {
                        NotchPositionPreview(edge: edge)
                    }
                }
            }
        }
    }

    // MARK: - Rings

    /// The rings' look comes from the Mac; shown here so it's clear where to
    /// change it.
    private func ringsPanel(_ settings: PhoneLinkRingSettings) -> some View {
        SettingsPanel("Rings", symbol: "circle.circle", footer: "Set in Codenotch on your computer, and kept in step with it.") {
            VStack(spacing: 12) {
                ValueRow("Percentages show", value: settings.showsRemaining ? "Remaining" : "Used")
                ValueRow("Reading under rings", value: settings.showsReading ? "On" : "Off")
                ValueRow("Weekly ring", value: weeklyTitle(settings.weeklyRing))
                HStack {
                    Text("Accent")
                    Spacer()
                    Circle()
                        .fill(settings.accentColor.map { Color(hex: $0) } ?? Palette.ample)
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 1))
                }
                .font(.subheadline)
            }
        }
    }

    private func weeklyTitle(_ raw: String) -> LocalizedStringKey {
        switch WeeklyRing(rawValue: raw) ?? .off {
        case .off: "Off"
        case .inside: "Inside"
        case .outside: "Outside"
        }
    }

    // MARK: - Footer

    private func messagePanel(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Palette.critical)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let details = model.messageDetails {
                ErrorDetailsButton(details: details)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: NotchLayout.cardCorner, style: .circular))
    }

    private var footer: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return VStack(spacing: 4) {
            Wordmark(size: 15, style: .footnote)
            Text(verbatim: "\(version) (\(build))")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.7))
        }
        .accessibilityElement(children: .combine)
        .padding(.top, 4)
    }
}

// MARK: - Pieces

enum SettingsStyle {
    /// The dock's chip: a step up from the panel's black.
    static let chip = Color(white: 0.11)
    static let rule = Color.white.opacity(0.08)
    static let innerCorner: CGFloat = 14
}

/// A sheet's title over the backdrop, with its Done.
struct SheetHeader: View {
    let title: LocalizedStringKey
    let done: () -> Void

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(Brand.display(.largeTitle, size: 28))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Done", action: done)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 18)
                .frame(minHeight: 40)
                .background(.white, in: Capsule())
                .contentShape(Capsule())
                .buttonStyle(.plain)
        }
        .padding(.top, 28)
        .padding(.bottom, 4)
    }
}

/// One group of settings on the card's black, its heading in the corner.
struct SettingsPanel<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    var footer: LocalizedStringKey?
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, symbol: String, footer: LocalizedStringKey? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityHidden(true)
                    .font(.headline)
                Text(title)
                    .font(Brand.display(.headline, size: 16))
            }
            .accessibilityAddTraits(.isHeader)
            content
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: NotchLayout.cardCorner, style: .circular))
        .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
    }
}

struct SettingsSubheading: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.textSecondary)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ValueRow: View {
    let label: LocalizedStringKey
    let value: LocalizedStringKey
    init(_ label: LocalizedStringKey, value: LocalizedStringKey) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer(minLength: 12)
            Text(value).foregroundStyle(Palette.textSecondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// A choice drawn as what it does: a picture over its name, ringed in white
/// when it's the one in use.
private struct ChoiceTile<Preview: View>: View {
    let title: LocalizedStringKey
    let selected: Bool
    /// Nil for a preview that sizes itself.
    var previewHeight: CGFloat? = 96
    let action: () -> Void
    @ViewBuilder let preview: Preview

    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: previewHeight)
                HStack(spacing: 6) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                    Text(title).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.subheadline.weight(.semibold))
            }
            .padding(10)
            .padding(.bottom, 2)
            .background(SettingsStyle.chip, in: RoundedRectangle(cornerRadius: SettingsStyle.innerCorner,
                                                                 style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: SettingsStyle.innerCorner, style: .continuous)
                    .strokeBorder(selected ? Color.white : .clear, lineWidth: 2)
            }
            .contentShape(RoundedRectangle(cornerRadius: SettingsStyle.innerCorner, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A capsule with a ring (or symbol) and a name, for picking a provider.
private struct RingChip<Icon: View>: View {
    let title: Text
    let selected: Bool
    @ViewBuilder let icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon
                title.lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .frame(minHeight: 40)
            .background(SettingsStyle.chip, in: Capsule())
            .overlay { Capsule().strokeBorder(selected ? Color.white : .clear, lineWidth: 2) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The lock screen's card at its real width, scaled to fit the panel.
private struct LockScreenPreview: View {
    let state: RingActivity.ContentState
    /// About what the lock screen gives a Live Activity on a 6.1-inch iPhone.
    private static let width: CGFloat = 360

    var body: some View {
        let height = LiveNotchCard.height(state, width: Self.width, place: .preview)
        GeometryReader { proxy in
            LiveNotchCard(state: state, place: .preview)
                .frame(width: Self.width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .scaleEffect(proxy.size.width / Self.width, anchor: .topLeading)
        }
        .aspectRatio(Self.width / height, contentMode: .fit)
        .frame(maxWidth: Self.width)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lock Screen preview")
    }
}

/// What either side of the Live Activity's notch will be: a slip of the
/// backdrop, or of frosted glass, a small notch hanging into it.
private struct BackgroundSwatch: View {
    let background: LiveBackground

    var body: some View {
        ZStack(alignment: .top) {
            if background == .backdrop {
                DashboardBackdrop()
            } else {
                // Wallpaper seen through frost: the glass the lock screen draws.
                DashboardBackdrop()
                    .overlay(.ultraThinMaterial)
                    .overlay(Color.white.opacity(0.08))
            }
            // The card's band and its notch, small: the same outline, flaring
            // out of the band.
            Palette.notch.frame(height: Self.band)
            notch
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }

    private static let band: CGFloat = 4

    private var notch: some View {
        var shape = SideNotchShape(edge: .top)
        shape.curlRadius = 10
        shape.cornerRadius = 9
        shape.bezelHidden = Self.band
        return shape.fill(Palette.notch).frame(width: 76, height: 30)
    }
}

/// The compact island over a strip of backdrop: the lead ring on the left,
/// and on the right the runner-up's ring or the lead's percentage, the way
/// the widget lays them out.
private struct IslandPreview: View {
    let state: RingActivity.ContentState

    var body: some View {
        ZStack(alignment: .top) {
            DashboardBackdrop()
            HStack(spacing: 0) {
                ring(state.compact)
                Spacer(minLength: 0)
                if let secondary = state.secondary {
                    ring(secondary)
                } else if let percent = state.compact?.window?.percent(remaining: state.settings.showsRemaining) {
                    Text(percent)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.trailing, 3)
                }
            }
            .padding(.horizontal, 6)
            .frame(width: 124, height: 32)
            .background(.black, in: Capsule())
            .padding(.top, 10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func ring(_ reading: RingReading?) -> some View {
        if let reading {
            PhoneProviderRing(ring: reading, settings: state.settings, size: 22)
                .environment(\.colorScheme, .dark)
        }
    }
}

/// A phone in miniature: the notch at the chosen end with the card hanging
/// from it, and the dock at the other.
private struct NotchPositionPreview: View {
    let edge: UsageNotchEdge

    var body: some View {
        let atTop = edge == .top
        VStack(spacing: 5) {
            if atTop { notch } else { dock }
            card
            Spacer(minLength: 0)
            if atTop { dock } else { notch }
        }
        .padding(.horizontal, 6)
        .padding(atTop ? .bottom : .top, 6)
        .frame(width: 54, height: 96)
        .background { DashboardBackdrop() }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.25), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var notch: some View {
        var shape = SideNotchShape(edge: edge.notchEdge)
        shape.curlRadius = 4
        shape.cornerRadius = 3.5
        return shape.fill(.black)
            .frame(width: 36, height: 11)
            .overlay {
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .trim(from: 0, to: [0.3, 0.6, 0.45][index])
                            .stroke(Palette.ample, lineWidth: 1.2)
                            .rotationEffect(.degrees(-90))
                            .frame(width: 5, height: 5)
                    }
                }
            }
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(.black)
            .frame(height: 34)
    }

    private var dock: some View {
        Capsule().fill(.black).frame(height: 8)
    }
}
