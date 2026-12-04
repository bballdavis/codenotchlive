import SwiftUI

struct PhoneProviderDetails: View {
    let providers: [UsageSnapshot.Provider]
    let settings: PhoneLinkRingSettings
    let sessions: [UsageSnapshot.Session]
    let selectedID: String
    let columnWidth: CGFloat
    let compactHeight: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.codenotchReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .subheadline) private var typographyScale: CGFloat = 1.2

    private var style: NotchSurfaceStyle {
        settings.surfaceStyle.flatMap(NotchSurfaceStyle.init(rawValue:)) ?? .darkGlass
    }

    var body: some View {
        let cards = providers.map { provider in
            PhoneProviderDetail(provider: provider, settings: settings,
                                sessions: sessions.filter { $0.providerID == provider.id },
                                selected: provider.id == selectedID,
                                compactHeight: compactHeight)
        }
        Grid(alignment: .topLeading, horizontalSpacing: UsageDashboardLayout.cardGap, verticalSpacing: 0) {
            ForEach(PhoneProviderDetail.Section.allCases, id: \.self) { section in
                if cards.contains(where: { $0.hasContent(section) }) {
                    GridRow {
                        ForEach(cards, id: \.provider.id) { card in
                            card.content(section)
                                .padding(.horizontal, NotchLayout.cardPadding)
                                .padding(.vertical, compactHeight ? NotchLayout.codexUsageRowGap : NotchLayout.blockSpacing)
                                .frame(width: columnWidth, alignment: .topLeading)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 7)
        .background {
            HStack(spacing: UsageDashboardLayout.cardGap) {
                ForEach(providers) { _ in
                    cardSurface.frame(width: columnWidth)
                }
            }
            .accessibilityHidden(true)
        }
        .environment(\.typographyScale, typographyScale)
        .environment(\.tooltipSecondaryInk, TooltipGlassContrast.secondaryInk(
            surfaceStyle: style, colorScheme: colorScheme, reduceTransparency: reduceTransparency
        ))
    }

    @ViewBuilder private var cardSurface: some View {
        let outline = RoundedRectangle(cornerRadius: NotchLayout.cardCorner, style: .circular)
        if #available(iOS 26.0, *), style.isGlass, !reduceTransparency {
            Color.clear
                .glassEffect(style.glass, in: outline)
                .background {
                    if let dim = TooltipGlassContrast.dim(surfaceStyle: style, colorScheme: colorScheme) {
                        outline.fill(dim)
                    }
                }
        } else {
            outline.fill(Palette.card)
                .overlay { outline.strokeBorder(Palette.ringTrack) }
        }
    }
}

private struct PhoneProviderDetail {
    enum Section: CaseIterable {
        case header, quotas, credits, tokenSummary, chart, sessions, projects
    }

    let provider: UsageSnapshot.Provider
    let settings: PhoneLinkRingSettings
    let sessions: [UsageSnapshot.Session]
    let selected: Bool
    let compactHeight: Bool
    var resetFormat: ResetTimeFormat { settings.resetTimeFormat.flatMap(ResetTimeFormat.init(rawValue:)) ?? .automatic }

    func hasContent(_ section: Section) -> Bool {
        switch section {
        case .header: true
        case .quotas: !provider.windows.isEmpty || provider.block != nil || provider.isStale
        case .credits: provider.resetCredits != nil
        case .tokenSummary: provider.tokenHistory?.hasSummary == true
        case .chart: provider.tokenHistory != nil
        case .sessions: !sessions.isEmpty
        case .projects: provider.projects?.rows.isEmpty == false
        }
    }

    @ViewBuilder
    func content(_ section: Section) -> some View {
        if hasContent(section) {
            VStack(alignment: .leading, spacing: NotchLayout.codexUsageRowGap) {
                if section != .header && section != .quotas && section != .credits { Divider() }
                switch section {
                case .header:
                    header
                case .quotas:
                    quotaSection
                case .credits:
                    if let credits = provider.resetCredits {
                        UsageResetCreditsSection(availableCount: credits.availableCount, nextExpiry: credits.nextExpiry,
                                                 checkedAt: credits.checkedAt, now: .now)
                    }
                case .tokenSummary:
                    if let history = provider.tokenHistory {
                        detailRow("Lifetime tokens", UsageFormat.tokens(history.lifetime))
                        detailRow("Peak tokens", UsageFormat.tokens(history.peak))
                        detailRow("Longest chat", UsageFormat.duration(seconds: history.longestTurnSeconds))
                        detailRow("Current streak", UsageFormat.days(history.currentStreakDays))
                        detailRow("Longest streak", UsageFormat.days(history.longestStreakDays))
                    }
                case .chart:
                    if let history = provider.tokenHistory {
                        PhoneTokenHistory(history: history)
                    }
                case .sessions:
                    ForEach(sessions) { session in sessionRow(session) }
                case .projects:
                    if let projects = provider.projects { projectRows(projects) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Color.clear.frame(height: 0).accessibilityHidden(true)
        }
    }

    private var quotaSection: some View {
        VStack(alignment: .leading, spacing: compactHeight ? 7 : 11) {
            if let block = provider.block {
                Label(block.reason, systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            } else if provider.isStale {
                Label(provider.status.why ?? "Reading unavailable or stale", systemImage: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(provider.windows.enumerated()), id: \.element.id) { index, window in
                if let group = window.group, index == 0 || provider.windows[index - 1].group != group {
                    Text(group)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                quota(window)
            }
        }
    }

    private func projectRows(_ projects: UsageSnapshot.ProjectBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(projects.period)
                .font(.subheadline.weight(.semibold))
            ForEach(Array(projects.rows.enumerated()), id: \.offset) { _, project in
                let share = (project.percent / 100).formatted(.percent.precision(.fractionLength(0...1)))
                let cost = project.cost?.formatted(.currency(code: projects.currency))
                detailRow(project.name, [share, cost].compactMap { $0 }.joined(separator: "  ·  "))
            }
        }
    }

    private var header: some View {
        TooltipHeader(title: L10n.t("\(provider.displayName) Usage"),
                      subtitle: provider.account?.plan,
                      titleColor: selected ? UsageDashboardTheme.accent : Palette.textPrimary) {
            if let glyph = ProviderGlyph(rawValue: provider.glyph ?? "") {
                ProviderGlyphView(glyph: glyph)
                    .foregroundStyle(Palette.textPrimary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func quota(_ window: UsageSnapshot.Window) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let reset = window.resetDate.map { ResetCopy.text(for: $0, now: context.date, format: resetFormat) } ?? ""
            let reading = window.detail ?? window.summary ?? quotaReading(window)
            if window.fraction == nil && (window.used != nil || window.detail != nil) {
                SplitRow(leading: window.label, trailing: window.detail ?? window.usedText ?? window.used?.formatted() ?? "")
            } else {
                let pace = window.paceSummary.map {
                    Text(" · \($0)").foregroundColor(window.paceIsDeficit == true ? .orange : Palette.readableTooltipTextSecondary)
                } ?? Text("")
                MeteredLimitRow(label: window.label, reset: reset, summary: Text("\(reading)\(pace)"),
                                progress: window.fraction.map { Percent.metered($0, showingRemaining: settings.showsRemaining) },
                                barColor: quotaColor(window.fraction ?? 0, override: window.bandOverride),
                                marker: window.paceMarker)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func quotaReading(_ window: UsageSnapshot.Window) -> String {
        if let fraction = window.fraction {
            let halves = Percent.halves(for: fraction)
            let used = "\(halves.used)% Used"
            let left = "\(halves.left)% left"
            return settings.showsRemaining ? "\(left) · \(used)" : "\(used) · \(left)"
        }
        return window.usedText ?? (window.remaining ?? window.used)?.formatted() ?? "—"
    }

    private func quotaColor(_ fraction: Double, override: String?) -> Color {
        let accent = settings.accentColor.map { Color(hex: $0) } ?? Palette.ample
        if let override, let band = UsageBand(rawValue: override) { return band.color(accent: accent) }
        if settings.colorTransitionStyle == "ramp" {
            return UsageBand.rampColor(for: fraction, watchLimit: settings.watchLimit, accent: accent)
        }
        return UsageBand.band(for: fraction, watchLimit: settings.watchLimit,
                              criticalLimit: settings.criticalLimit).color(accent: accent)
    }

    private func sessionRow(_ session: UsageSnapshot.Session) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            let state = switch session.state {
            case "busy": "Working"
            case "waiting": "Waiting"
            case "success": "Complete"
            default: "Idle"
            }
            SplitRow(leading: session.name, trailing: state) {
                let activityState: AgentSession.State = switch session.state {
                case "busy": .busy
                case "waiting": .waiting
                case "success": .success
                default: .idle
                }
                StatusRing(state: activityState, color: Palette.textPrimary)
                    .accessibilityHidden(true)
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let since = session.since.flatMap { try? Date.ISO8601FormatStyle().parse($0) }
                let elapsed = since.map { ElapsedCopy.text(since: $0, now: context.date) }
                let caption = [session.detail.nilIfEmpty, elapsed].compactMap { $0 }.joined(separator: " · ")
                if !caption.isEmpty {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let waitingFor = session.waitingFor, session.state == "waiting" {
                Text(waitingFor).font(.caption).foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PhoneTokenHistory: View {
    let history: UsageSnapshot.TokenHistory

    var body: some View {
        let days = Array(history.days.suffix(30))
        VStack(alignment: .leading, spacing: NotchLayout.codexUsageRowGap) {
            detailRow("Today", history.today.map { UsageFormat.tokens($0) } ?? "Pending")
            if !days.isEmpty {
                let total = days.reduce(0) { total, day in
                    let (sum, overflow) = total.addingReportingOverflow(max(0, day.tokens))
                    return overflow ? Int.max : sum
                }
                detailRow("30-day tokens", UsageFormat.tokens(total))
                CodexDailyUsageChart(buckets: days, maximum: days.map(\.tokens).max() ?? 0, tokens: \.tokens)
                    .accessibilityLabel("Daily tokens over the last 30 days")
                    .accessibilityIdentifier("usage-token-chart")
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension UsageSnapshot.TokenHistory {
    var hasSummary: Bool {
        lifetime != nil || peak != nil || longestTurnSeconds != nil ||
            currentStreakDays != nil || longestStreakDays != nil
    }
}

private func detailRow(_ title: String, _ value: String) -> some View {
    SplitRow(leading: title, trailing: value)
        .accessibilityElement(children: .combine)
}
