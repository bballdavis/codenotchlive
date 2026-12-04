import ActivityKit
import BackgroundTasks
import SwiftUI

@main
struct CodeNotchLiveApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var model = UsageModel()

    var body: some Scene {
        WindowGroup {
            UsageDashboard(model: model)
                .preferredColorScheme(.dark)
                .onOpenURL { model.open($0) }
                .task(id: phase) {
                    guard phase == .active else {
                        if phase == .background { model.scheduleRefresh() }
                        return
                    }
                    while !Task.isCancelled {
                        await model.refresh()
                        do { try await Task.sleep(for: .seconds(30)) }
                        catch { return }
                    }
                }
        }
        .backgroundTask(.appRefresh(UsageModel.refreshID)) {
            await model.refresh()
            await model.scheduleRefresh()
        }
    }
}

@MainActor @Observable
final class UsageModel {
    static let refreshID = "com.bballdavis.codenotchlive.refresh"

    private let client = PhoneLinkClient()
    private let relay = ManagedRelayClient()
    private let cache = ReadingCache.app
    private var pendingManualRefresh = false
    private(set) var connection = PhoneConnection.load()
    private(set) var snapshot: UsageSnapshot?
    private(set) var relaySources: [RelaySource] = []
    private(set) var isDemo = false
    private(set) var liveID: String?
    private(set) var isBusy = false
    var selectedID: String?
    var message: String?
    /// The last refresh failed: the reading on screen is the last one that
    /// arrived, and the dock says so.
    private(set) var refreshFailed = false
    /// Bumped when something outside the dashboard — the Live Activity — asks
    /// to see a provider, so the card opens even if it had been put away.
    private(set) var detailsRequest = 0

    init() {
        if let connection {
            snapshot = cache.read(deviceID: connection.cacheID)
            liveID = Activity<RingActivity>.activities.first?.id
        }
    }

    var canStart: Bool { !(snapshot?.providers.isEmpty ?? true) }

    /// A tap on the Live Activity lands on the dashboard with that provider's
    /// ring selected and its card open — the same view as tapping the ring.
    func open(_ url: URL) {
        if url.scheme == "codenotchlive", url.host == "rings" {
            if let provider = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "provider" })?.value {
                selectedID = provider
            }
            detailsRequest += 1
            Task { await refresh() }
        } else if (url.scheme == "codenotch" && url.host == "pair") ||
                    (url.scheme == "codenotchlive" && url.host == "relay-pair") {
            Task { await pair(url.absoluteString) }
        }
    }

    func pair(_ text: String) async {
        guard !isBusy else { return }
        isBusy = true
        defer { finishRequest() }
        do {
            let name = UIDevice.current.name
            let paired: PhoneConnection
            if let invite = try? RelayInvite(text) {
                paired = try await relay.pair(invite, deviceName: name)
            } else {
                let link = try PhonePairingLink(text)
                paired = try await client.pair(link, deviceName: name)
            }
            try paired.save()
            await end()
            connection = paired
            cache.clear()
            relaySources = []
            isDemo = false
            snapshot = nil
            selectedID = nil
            message = nil
            refreshFailed = false
            scheduleRefresh()
            await fetch(paired, refreshProviders: false)
        } catch {
            message = error.localizedDescription
        }
    }

    func chooseMac(_ source: RelaySource) async {
        guard !isBusy, var paired = connection, paired.relayOrigin != nil else { return }
        isBusy = true
        defer { finishRequest() }
        do {
            try await relay.choose(source, connection: paired)
            paired.relaySourceID = source.id
            try paired.save()
            connection = paired
            cache.clear()
            snapshot = nil
            selectedID = nil
            await end()
            await fetch(paired, refreshProviders: false)
        } catch {
            message = error.localizedDescription
        }
    }

    func refresh(refreshProviders: Bool = false) async {
        guard !isBusy else {
            pendingManualRefresh = pendingManualRefresh || refreshProviders
            return
        }
        liveID = Activity<RingActivity>.activities.first?.id
        if isDemo {
            await show(.demo)
            return
        }
        guard let connection else { return }
        isBusy = true
        defer { finishRequest() }
        await fetch(connection, refreshProviders: refreshProviders)
    }

    private func fetch(_ paired: PhoneConnection, refreshProviders: Bool) async {
        do {
            let result: UsageSnapshot
            var current = paired
            if paired.relayOrigin != nil {
                let list = try await relay.sources(paired)
                relaySources = list.sources
                let sourceID = list.selectedId.isEmpty ? nil : list.selectedId
                if sourceID != paired.relaySourceID {
                    current.relaySourceID = sourceID
                    try current.save()
                    connection = current
                    cache.clear()
                    snapshot = nil
                    selectedID = nil
                    await end()
                }
                guard sourceID != nil else { message = nil; return }
                result = try await relay.snapshot(current, refreshProviders: refreshProviders)
            } else {
                result = try await client.snapshot(paired, refreshProviders: refreshProviders)
            }
            guard connection?.cacheID == current.cacheID, !isDemo else { return }
            record(result, deviceID: current.cacheID)
            await show(result)
            message = nil
            refreshFailed = false
        } catch {
            if !Task.isCancelled {
                message = error.localizedDescription
                refreshFailed = true
            }
        }
    }

    private func finishRequest() {
        isBusy = false
        if pendingManualRefresh {
            pendingManualRefresh = false
            Task { await refresh(refreshProviders: true) }
        }
    }

    private func record(_ result: UsageSnapshot, deviceID: String) {
        // A file-system failure shouldn't hide a verified current reading.
        let providers = result.providers.map { provider in
            var reading = provider
            reading.projects = nil
            return reading
        }
        let usage = UsageSnapshot(server: result.server, providers: providers,
                                  sessions: [], ringSettings: result.ringSettings)
        try? cache.write(usage, deviceID: deviceID)
    }

    private func show(_ result: UsageSnapshot) async {
        snapshot = result
        if selectedID == nil { selectedID = result.activityContent().compact?.id ?? result.providers.first?.id }
        for activity in Activity<RingActivity>.activities {
            let state = result.activityContent(previousID: activity.content.state.compact?.id,
                                               islandTrailing: .stored, pinnedID: IslandProvider.stored,
                                               background: .stored)
            await activity.update(content(state))
        }
    }

    /// Redraws a running Live Activity after an island setting changes.
    func islandChanged() async {
        if let snapshot { await show(snapshot) }
    }

    func demo() async {
        guard !isBusy else { return }
        isDemo = true
        message = nil
        refreshFailed = false
        selectedID = "claude"
        await show(.demo)
    }

    func disconnect() async {
        guard !isBusy else { return }
        do {
            try PhoneConnection.remove()
            connection = nil
            relaySources = []
            cache.clear()
            snapshot = nil
            selectedID = nil
            isDemo = false
            message = nil
            refreshFailed = false
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
            await end()
        } catch {
            message = error.localizedDescription
        }
    }

    func toggleLiveActivity() async {
        if !Activity<RingActivity>.activities.isEmpty {
            await end()
            return
        }
        guard let snapshot, canStart else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            message = "Enable Live Activities for CodeNotchLive in Settings."
            return
        }
        do {
            let activity = try Activity.request(attributes: RingActivity(),
                                                content: content(snapshot.activityContent(islandTrailing: .stored,
                                                                                     pinnedID: IslandProvider.stored,
                                                                                     background: .stored)))
            liveID = activity.id
        } catch {
            message = "Couldn’t start the Live Activity. \(error.localizedDescription)"
        }
    }

    private func end() async {
        for activity in Activity<RingActivity>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        liveID = nil
    }

    private func content(_ state: RingActivity.ContentState) -> ActivityContent<RingActivity.ContentState> {
        ActivityContent(state: state, staleDate: state.updatedAt.addingTimeInterval(180))
    }

    func scheduleRefresh() {
        guard connection != nil, !isDemo else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

extension UsageSnapshot {
    static var demo: Self {
        let now = Date.now
        let calendar = Calendar.current
        func days(_ millions: [Int]) -> [TokenHistory.Day] {
            millions.enumerated().compactMap { index, tokens in
                guard let date = calendar.date(byAdding: .day, value: index - millions.count + 1, to: now) else {
                    return nil
                }
                return .init(date: date.ISO8601Format(.iso8601.year().month().day().dateSeparator(.dash)),
                             tokens: tokens * 1_000_000)
            }
        }
        let claude = Provider(id: "claude", displayName: "Claude", fidelity: "official", status: .init(kind: "ok"),
                              windows: [
                                .init(id: "five", label: "Current session", usedFraction: 0.06,
                                      resetsAt: now.addingTimeInterval(7_200).ISO8601Format()),
                                .init(id: "week", label: "All models", usedFraction: 0.44,
                                      resetsAt: now.addingTimeInterval(186_000).ISO8601Format()),
                                .init(id: "fable", label: "Fable", usedFraction: 0.34,
                                      resetsAt: now.addingTimeInterval(186_000).ISO8601Format())
                              ], headlineId: "five", block: nil, account: nil, glyph: "claude",
                              fiveHourId: "five", weeklyId: "week",
                              tokenHistory: .init(lifetime: 20_160_000_000, peak: 1_800_000_000,
                                                  currentStreakDays: 6, longestStreakDays: 32, today: 19_000_000,
                                                  days: days([0, 0, 249, 428, 831, 133, 179, 283, 106, 0,
                                                              427, 181, 0, 105, 0, 116, 264, 65, 12, 0,
                                                              30, 20, 1_800, 42, 25, 30, 1, 173, 138, 19])),
                              projects: .init(period: "Today", currency: "USD",
                                              rows: [.init(name: "Plinx", percent: 100, cost: 0.23)]))
        let codex = Provider(id: "codex", displayName: "Codex", fidelity: "official", status: .init(kind: "ok"),
                             windows: [
                                .init(id: "five", label: "5-hour limit", usedFraction: 0.20,
                                      resetsAt: now.addingTimeInterval(9_600).ISO8601Format()),
                                .init(id: "week", label: "Weekly limit", usedFraction: 0.42,
                                      resetsAt: now.addingTimeInterval(220_000).ISO8601Format())
                             ], headlineId: "five", block: nil, account: nil, glyph: "openai",
                             fiveHourId: "five", weeklyId: "week",
                             tokenHistory: .init(lifetime: 2_410_000_000, peak: 104_000_000,
                                                 longestTurnSeconds: 1_320, currentStreakDays: 4,
                                                 longestStreakDays: 11, today: 8_000_000,
                                                 days: days([21, 10, 4, 0, 6, 18, 35, 0, 4, 0,
                                                             0, 104, 8, 0, 11, 12, 8, 13, 10, 0,
                                                             20, 29, 38, 59, 30, 16, 11, 30, 25, 8])),
                             resetCredits: .init(availableCount: 2, nextExpiry: now.addingTimeInterval(864_000), checkedAt: nil))
        let cursor = Provider(id: "cursor", displayName: "Cursor", fidelity: "official", status: .init(kind: "ok"),
                              windows: [.init(id: "plan", label: "Plan usage", usedFraction: 0.33)],
                              headlineId: "plan", block: nil, account: nil, glyph: "cursor")
        let session = Session(id: "demo-session", name: "App Store Connect review", detail: "Desktop · Plinx",
                              state: "busy", waitingFor: nil, since: now.addingTimeInterval(-240).ISO8601Format(),
                              providerID: claude.id)
        return Self(server: .init(name: "Demo Mac", version: "1", generatedAt: now.ISO8601Format(), demo: true),
                    providers: [claude, codex, cursor], sessions: [session],
                    ringSettings: PhoneLinkRingSettings(weeklyRing: "outside", weeklyRingDashed: true,
                                                       accentColor: 0x36A8EB, surfaceStyle: "darkGlass",
                                                       resetTimeFormat: "remaining"))
    }
}
