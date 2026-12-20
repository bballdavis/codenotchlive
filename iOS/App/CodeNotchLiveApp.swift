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
                    await model.followWhileActive()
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
    /// When the demo rings started: they climb from there, as a Mac's would.
    private var demoStarted = Date.now
    private var demoTicker: Task<Void, Never>?
    private(set) var liveID: String?
    private(set) var isBusy = false
    var selectedID: String?
    var message: String?
    /// The full report behind the message on screen, while it's still on
    /// screen: a message set some other way has none.
    var messageDetails: String? { details?.message == message ? details?.text : nil }
    private var details: (message: String, text: String)?
    /// The message is a pairing error. It stays until it's closed or another
    /// pairing starts: the refreshes beside it are about the pairing still in
    /// place, so they neither replace it nor clear it.
    private(set) var messageHeld = false
    /// Pairings waiting for a request in flight to end.
    private var waitingForIdle: [CheckedContinuation<Void, Never>] = []
    /// The last refresh failed: the reading on screen is the last one that
    /// arrived, and the dock says so.
    private(set) var refreshFailed = false
    /// Bumped when something outside the dashboard — the Live Activity — asks
    /// to see a provider, so the card opens even if it had been put away.
    private(set) var detailsRequest = 0
    /// The relay pushes Live Activity updates while the phone is locked.
    private(set) var relayPushes = false
    /// Activities whose push token the relay accepted since launch, as "id:token".
    private var registered: Set<String> = []
    private var activityTasks: [String: [Task<Void, Never>]] = [:]
    /// Going live automatically waits until then: an activity gone any sooner
    /// than iOS would end it was ended by someone. Ending it here waits for
    /// the app's next launch; nil with nothing live since launch.
    private var autoLiveHeldUntil: Date?

    init() {
        if let connection {
            snapshot = cache.read(deviceID: connection.cacheID)
            liveID = Activity<RingActivity>.running.first?.id
        }
        autoLiveHeldUntil = Activity<RingActivity>.running.first
            .map { GoLiveAutomatically.heldUntil(start: ActivityStarts.date($0.id)) }
        Activity<RingActivity>.activities.forEach(watch)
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
        // A link that opens the app arrives as the refresh on opening starts:
        // it waits for that to end rather than being dropped.
        while isBusy { await withCheckedContinuation { waitingForIdle.append($0) } }
        isBusy = true
        defer { finishRequest() }
        message = nil
        messageHeld = false
        let invite = try? RelayInvite(text)
        do {
            let name = UIDevice.current.name
            let paired: PhoneConnection
            if let invite {
                paired = try await relay.pair(invite, deviceName: name)
            } else {
                let link = try PhonePairingLink(text)
                paired = try await client.pair(link, deviceName: name)
            }
            try paired.save()
            await end()
            // Each relay pairing seals its pushes with a new key.
            ActivityKey.remove()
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
            report(error, during: invite.map { "Pairing with the relay at \($0.origin.host ?? "?")" } ?? "Pairing with a computer",
                   hold: true)
        }
    }

    /// Closes the message, a held pairing error included.
    func dismissMessage() {
        message = nil
        messageHeld = false
    }

    func chooseMac(_ source: RelaySource) async {
        guard !isBusy, var paired = connection, paired.relayOrigin != nil else { return }
        isBusy = true
        defer { finishRequest() }
        messageHeld = false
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
            report(error, during: "Choosing \(source.name) on the relay")
        }
    }

    func refresh(refreshProviders: Bool = false) async {
        guard !isBusy else {
            pendingManualRefresh = pendingManualRefresh || refreshProviders
            return
        }
        liveID = Activity<RingActivity>.running.first?.id
        if isDemo {
            await show(demoReading())
            return
        }
        guard let connection else { return }
        isBusy = true
        defer { finishRequest() }
        await fetch(connection, refreshProviders: refreshProviders)
    }

    /// What waiting for the Mac's next reading came to.
    enum Follow: Equatable { case followed, unsupported, failed }

    /// The least time between the starts of two waits. While an agent works,
    /// the Mac's readings change every couple of seconds; each change would
    /// otherwise start another wait at once. The relay accepts 64 signed
    /// requests a phone in any 3 minutes, and one wait in 4 seconds leaves
    /// room for refreshes. A change after a quiet spell still shows at once.
    static let followGap: Duration = .seconds(4)

    /// A revision no snapshot has: waiting from it answers at once.
    static let unknownRevision = String(repeating: "0", count: 32)

    /// Keeps the dashboard on the Mac's readings while the app is open. Each
    /// wait returns as soon as the Mac's snapshot changes, so a number moves
    /// here when it moves there. A full refresh — the relay's Mac list, the
    /// push setting, Live Activity registration — runs first and every five
    /// minutes. Against a Mac or relay that can't wait, it polls every 30
    /// seconds as before.
    func followWhileActive() async {
        var failures = 0
        var wentLive = false
        while !Task.isCancelled {
            await refresh()
            if !wentLive { wentLive = await goLiveAutomatically() }
            let refreshed = ContinuousClock.now
            var outcome = Follow.followed
            var started = ContinuousClock.now - Self.followGap
            while !Task.isCancelled, outcome == .followed, ContinuousClock.now - refreshed < .seconds(300) {
                let gap = Self.followGap - (ContinuousClock.now - started)
                if gap > .zero {
                    do { try await Task.sleep(for: gap) } catch { return }
                }
                started = ContinuousClock.now
                outcome = await follow()
                if outcome == .followed { failures = 0 }
            }
            let pause: Duration
            switch outcome {
            case .followed: continue
            case .unsupported: pause = .seconds(30)
            case .failed:
                failures += 1
                pause = .seconds(min(30, 5 << min(failures - 1, 3)))
            }
            do { try await Task.sleep(for: pause) } catch { return }
        }
    }

    /// Waits for the Mac's next reading and shows it. Runs beside `refresh`,
    /// so a pull to refresh is never held up by a wait in progress.
    func follow() async -> Follow {
        guard !isDemo, let current = connection else { return .unsupported }
        // Nothing to wait from yet — just paired, or switched Macs: refresh
        // again shortly rather than at the polling pace.
        guard let shown = snapshot else { return .failed }
        // A reading from the cache carries no revision, so the Mac answers
        // at once with its current one. So does a Codenotch too old to wait,
        // whose answer then carries none either.
        let revision = shown.server.revision ?? Self.unknownRevision
        do {
            let result = current.relayOrigin != nil
                ? try await relay.next(current, after: revision)
                : try await client.next(current, after: revision)
            let outcome: Follow = result.server.revision == nil ? .unsupported : .followed
            guard connection?.cacheID == current.cacheID, !isDemo else { return outcome }
            // A pull to refresh may have shown something newer meanwhile.
            if let latest = snapshot, latest.server.readingDate > result.server.readingDate { return outcome }
            record(result, deviceID: current.cacheID)
            await show(result)
            settle(nil)
            refreshFailed = false
            return outcome
        } catch let refusal as ManagedRelayClient.Refusal where refusal.failure.isUnsupported {
            return .unsupported
        } catch {
            return Task.isCancelled ? .followed : .failed
        }
    }

    private func fetch(_ paired: PhoneConnection, refreshProviders: Bool) async {
        do {
            let result: UsageSnapshot
            var current = paired
            if paired.relayOrigin != nil {
                let list = try await relay.sources(paired)
                relaySources = list.sources
                relayPushes = list.push ?? false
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
                guard sourceID != nil else { settle(nil); return }
                result = try await relay.snapshot(current, refreshProviders: refreshProviders)
            } else {
                relayPushes = false
                result = try await client.snapshot(paired, refreshProviders: refreshProviders)
            }
            guard connection?.cacheID == current.cacheID, !isDemo else { return }
            // A wait may have shown a newer reading while this was in flight.
            if snapshot.map({ $0.server.readingDate <= result.server.readingDate }) ?? true {
                record(result, deviceID: current.cacheID)
                await show(result)
            }
            settle(nil)
            refreshFailed = false
            await registerActivities()
        } catch {
            if !Task.isCancelled {
                settle(error, during: refreshProviders ? "Refreshing the computer's providers" : "Reading the computer")
                refreshFailed = true
            }
        }
    }

    private func finishRequest() {
        isBusy = false
        let waiting = waitingForIdle
        waitingForIdle = []
        waiting.forEach { $0.resume() }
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
        // Without projects and sessions this isn't the revision the Mac
        // sent; a wait from the cache must not be held up as if it were.
        var server = result.server
        server.revision = nil
        let usage = UsageSnapshot(server: server, providers: providers,
                                  sessions: [], ringSettings: result.ringSettings)
        try? cache.write(usage, deviceID: deviceID)
    }

    private func show(_ result: UsageSnapshot) async {
        snapshot = result
        // Open on the first provider, as the Mac lists them, not whichever
        // ring happens to be fullest (that one drives the Live Activity).
        if selectedID == nil { selectedID = result.providers.first?.id }
        for activity in Activity<RingActivity>.activities {
            let state = result.activityContent(previousID: activity.content.state.compact?.id,
                                               islandTrailing: .stored, pinnedID: IslandProvider.stored,
                                               background: .stored, size: .stored)
            await activity.update(content(state))
        }
    }

    /// Redraws a running Live Activity after the lock screen card's size
    /// changes. The relay needn't hear of it: the widget reads the size itself
    /// as it opens a push.
    func lockScreenSizeChanged() async {
        if let snapshot { await show(snapshot) }
    }

    /// Redraws a running Live Activity after an island setting changes, and
    /// tells the relay, which builds the pushed activity with the same settings.
    func islandChanged() async {
        if let snapshot { await show(snapshot) }
        registered.removeAll()
        await registerActivities()
    }

    func demo() async {
        guard !isBusy else { return }
        // Demo rings would be overwritten by the relay's real ones.
        await unregisterActivity()
        isDemo = true
        demoStarted = .now
        dismissMessage()
        refreshFailed = false
        selectedID = "claude"
        await show(demoReading())
        // The demo has no Mac to wait on: it moves on its own every few
        // seconds, so the dashboard and a Live Activity change as you look.
        // It stops once a pairing or a disconnect ends the demo.
        demoTicker?.cancel()
        demoTicker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self, self.isDemo else { return }
                await self.show(self.demoReading())
            }
        }
    }

    private func demoReading() -> UsageSnapshot {
        .demo(elapsed: Date.now.timeIntervalSince(demoStarted))
    }

    func disconnect() async {
        guard !isBusy else { return }
        // End the activity while this pairing's key can still open what the
        // relay pushed to it, and keep the key while the pairing stays.
        await end()
        do {
            try PhoneConnection.remove()
            ActivityKey.remove()
            connection = nil
            relaySources = []
            cache.clear()
            snapshot = nil
            selectedID = nil
            isDemo = false
            dismissMessage()
            refreshFailed = false
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
        } catch {
            report(error, during: "Disconnecting")
        }
    }

    func toggleLiveActivity() async {
        if !Activity<RingActivity>.running.isEmpty {
            await end(byChoice: true)
            return
        }
        await goLive()
    }

    /// Goes live now unless something is live already: as going live
    /// automatically is turned on, which asks for it whatever came before.
    func goLiveIfNot() async {
        guard Activity<RingActivity>.running.isEmpty else { return }
        await goLive()
    }

    /// Goes live as the app opens, where settings ask for it, unless an
    /// activity is on or someone ended the last one. Says whether that's
    /// settled for this opening — false only while there's no reading yet to
    /// go live with.
    private func goLiveAutomatically() async -> Bool {
        guard GoLiveAutomatically.stored, connection != nil, !isDemo,
              Activity<RingActivity>.running.isEmpty,
              autoLiveHeldUntil.map({ $0 <= .now }) ?? true else { return true }
        guard canStart else { return false }
        await goLive()
        return true
    }

    private func goLive() async {
        guard let snapshot, canStart else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            message = "Enable Live Activities for CodeNotchLive in Settings."
            messageHeld = false
            return
        }
        let initial = Self.firstContent(snapshot.activityContent(islandTrailing: .stored, pinnedID: IslandProvider.stored,
                                                                 background: .stored, size: .stored))
        // A card iOS ended and left on the Lock Screen makes way for the new one.
        let ended = Activity<RingActivity>.activities.filter { !$0.activityState.isRunning }
        do {
            // A relay can push to the activity once it has its token. Ask for
            // one on any relay pairing: the relay may turn push on later.
            let activity: Activity<RingActivity>
            if connection?.relayOrigin != nil, !isDemo,
               let pushed = try? Activity.request(attributes: RingActivity(), content: initial, pushType: .token) {
                activity = pushed
            } else {
                activity = try Activity.request(attributes: RingActivity(), content: initial)
            }
            liveID = activity.id
            autoLiveHeldUntil = GoLiveAutomatically.heldUntil(start: .now)
            ActivityStarts.record(activity.id)
            watch(activity)
            for old in ended { await old.end(nil, dismissalPolicy: .immediate) }
            if let token = activity.pushToken { await register(activity, token: token) }
        } catch {
            report(error, during: "Starting the Live Activity",
                   shown: "Couldn’t start the Live Activity. \(error.localizedDescription)")
        }
    }

    /// Ends every activity. Not `byChoice` where the app ends it to start
    /// afresh — a new pairing, another Mac, disconnecting — so an activity
    /// that was on comes back at the next opening; one already ended stays so.
    private func end(byChoice: Bool = false) async {
        let wasLive = !Activity<RingActivity>.running.isEmpty
        await unregisterActivity()
        for activity in Activity<RingActivity>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        liveID = nil
        if byChoice {
            autoLiveHeldUntil = .distantFuture
        } else if wasLive {
            autoLiveHeldUntil = nil
        }
    }

    /// Shows the error's message, with the full report behind it. A held
    /// message stays until it's closed or another pairing starts.
    private func report(_ error: Error, during action: String, shown: String? = nil, hold: Bool = false) {
        let text = shown ?? error.localizedDescription
        message = text
        messageHeld = hold
        details = (text, ErrorReport.text(for: error, during: action, shown: text))
    }

    /// What a refresh or a wait came to: its error, or nil once the relay or
    /// the Mac answered. Neither replaces a held pairing error.
    func settle(_ error: Error?, during action: String = "") {
        guard !messageHeld else { return }
        if let error { report(error, during: action) } else { message = nil }
    }

    /// A reading is live for five minutes from when the Mac read it, whether
    /// the relay's pushes or the app's own refreshes bring the next one.
    private func content(_ state: RingActivity.ContentState) -> ActivityContent<RingActivity.ContentState> {
        ActivityContent(state: state, staleDate: state.updatedAt.addingTimeInterval(RingActivity.freshFor))
    }

    /// What a new activity starts with. iOS leaves one that's stale from the
    /// start off the island, so a reading already old — the Mac out of reach,
    /// or its answer still to come — gets a minute before it's marked. The
    /// card gives the reading's age all the same.
    static func firstContent(_ state: RingActivity.ContentState,
                             now: Date = .now) -> ActivityContent<RingActivity.ContentState> {
        ActivityContent(state: state, staleDate: max(state.updatedAt.addingTimeInterval(RingActivity.freshFor),
                                                     now.addingTimeInterval(60)))
    }

    // MARK: Relay push

    /// Follows an activity's push token, which iOS may change at any time and
    /// hands over with a little background time, and forgets the activity when
    /// it ends.
    private func watch(_ activity: Activity<RingActivity>) {
        guard activityTasks[activity.id] == nil else { return }
        let tokens = Task { [weak self] in
            for await token in activity.pushTokenUpdates {
                await self?.register(activity, token: token)
            }
        }
        let states = Task { [weak self] in
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                tokens.cancel()
                await self?.forget(activity)
                return
            }
        }
        activityTasks[activity.id] = [tokens, states]
    }

    private func forget(_ activity: Activity<RingActivity>) async {
        activityTasks[activity.id]?.forEach { $0.cancel() }
        activityTasks[activity.id] = nil
        liveID = Activity<RingActivity>.running.first?.id
        let prefix = activity.id + ":"
        let token = registered.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            ?? activity.pushToken?.hexString
        registered = registered.filter { !$0.hasPrefix(prefix) }
        // Name the token: a newer activity may be registering as this one ends,
        // and the relay may get the two requests in either order.
        if let token {
            await unregisterActivity(token: token)
        } else if Activity<RingActivity>.running.allSatisfy({ $0.id == activity.id }) {
            await unregisterActivity()
        }
    }

    /// Hands running activities' tokens to the relay, once per token and launch.
    private func registerActivities() async {
        for activity in Activity<RingActivity>.activities {
            watch(activity)
            if let token = activity.pushToken { await register(activity, token: token) }
        }
    }

    private func register(_ activity: Activity<RingActivity>, token: Data) async {
        guard let connection, connection.relayOrigin != nil, !isDemo,
              activity.activityState.isRunning else { return }
        let mark = "\(activity.id):\(token.hexString)"
        guard !registered.contains(mark) else { return }
        do {
            let key = try ActivityKey.loadOrCreate()
            let registration = ActivityRegistration(
                token: token.hexString, environment: ActivityRegistration.environment,
                key: key.withUnsafeBytes { Data($0) }, islandTrailing: IslandTrailing.stored.rawValue,
                pinnedId: IslandProvider.stored, background: LiveBackground.stored.rawValue,
                startedAt: Int(ActivityStarts.date(activity.id).timeIntervalSince1970))
            relayPushes = try await relay.registerActivity(registration, connection: connection)
            #if DEBUG
            PushTrace.note("registered activity \(activity.id), push \(relayPushes), key \(ActivityKey.status())")
            #endif
            registered = registered.filter { !$0.hasPrefix(activity.id + ":") }
            registered.insert(mark)
        } catch {
            // A relay from before push, or no network: the app's own refreshes
            // still keep the activity current, and the next one tries again.
        }
    }

    /// Forgets the phone's registration on the relay: any activity's, or with
    /// a token, only that one's.
    private func unregisterActivity(token: String? = nil) async {
        if token == nil { registered.removeAll() }
        guard let connection, connection.relayOrigin != nil else { return }
        try? await relay.unregisterActivity(connection, token: token)
    }

    func scheduleRefresh() {
        guard connection != nil, !isDemo else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// The app goes live as it opens, until someone ends the Live Activity; then
/// it waits for the app's next launch. Off at first.
enum GoLiveAutomatically {
    static let storageKey = "goLiveAutomatically"

    static var stored: Bool { UserDefaults.standard.bool(forKey: storageKey) }

    /// iOS ends an activity eight hours after it starts, which no one chose:
    /// going live waits that long for a vanished one and no longer — a minute
    /// short, since iOS's count and ours start a moment apart.
    static func heldUntil(start: Date) -> Date { start.addingTimeInterval(8 * 60 * 60 - 60) }
}

extension ActivityState {
    var isRunning: Bool { self == .active || self == .stale }
}

extension Activity where Attributes == RingActivity {
    /// The activities still on. One iOS ended has left the island and takes
    /// no updates, but stays listed while its card is on the Lock Screen, up
    /// to four hours more.
    static var running: [Activity<RingActivity>] { activities.filter { $0.activityState.isRunning } }
}

/// When each Live Activity started. ActivityKit doesn't say, and the relay
/// stops pushing once iOS would have ended the activity.
private enum ActivityStarts {
    private static let key = "activityStarts"

    static func record(_ id: String) { _ = date(id) }

    static func date(_ id: String) -> Date {
        var starts = UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:]
        if let start = starts[id] { return Date(timeIntervalSince1970: start) }
        let running = Set(Activity<RingActivity>.activities.map(\.id))
        starts = starts.filter { running.contains($0.key) }
        starts[id] = Date.now.timeIntervalSince1970
        UserDefaults.standard.set(starts, forKey: key)
        return .now
    }
}

extension UsageSnapshot {
    static var demo: Self { demo(elapsed: 0) }

    /// Sample readings `elapsed` seconds after the demo started. Limits climb
    /// as a busy afternoon would spend them, a little faster than life so the
    /// rings move within a minute, and start over once they near the top, as
    /// a reset would. Reset times count down from when the demo began, and
    /// the session works, then waits on you, then works again.
    static func demo(elapsed: TimeInterval, now: Date = .now) -> Self {
        let began = now.addingTimeInterval(-elapsed)
        let minutes = elapsed / 60
        func climbing(from start: Double, perMinute: Double) -> Double {
            let span = 0.92 - start
            return start + (minutes * perMinute).truncatingRemainder(dividingBy: span)
        }
        let cycle = elapsed.truncatingRemainder(dividingBy: 60)
        let waiting = cycle >= 40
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
                                .init(id: "five", label: "Current session",
                                      usedFraction: climbing(from: 0.06, perMinute: 0.12),
                                      resetsAt: began.addingTimeInterval(7_200).ISO8601Format()),
                                .init(id: "week", label: "All models",
                                      usedFraction: climbing(from: 0.44, perMinute: 0.02),
                                      resetsAt: began.addingTimeInterval(186_000).ISO8601Format()),
                                .init(id: "fable", label: "Fable",
                                      usedFraction: climbing(from: 0.34, perMinute: 0.015),
                                      resetsAt: began.addingTimeInterval(186_000).ISO8601Format())
                              ], headlineId: "five", block: nil, account: nil, glyph: "claude",
                              fiveHourId: "five", weeklyId: "week",
                              tokenHistory: .init(lifetime: 20_160_000_000, peak: 1_800_000_000,
                                                  currentStreakDays: 6, longestStreakDays: 32,
                                                  today: 19_000_000 + Int(elapsed) * 40_000,
                                                  days: days([0, 0, 249, 428, 831, 133, 179, 283, 106, 0,
                                                              427, 181, 0, 105, 0, 116, 264, 65, 12, 0,
                                                              30, 20, 1_800, 42, 25, 30, 1, 173, 138, 19])),
                              projects: .init(period: "Today", currency: "USD",
                                              rows: [.init(name: "Plinx", percent: 100, cost: 0.23)]))
        let codex = Provider(id: "codex", displayName: "Codex", fidelity: "official", status: .init(kind: "ok"),
                             windows: [
                                .init(id: "five", label: "5-hour limit",
                                      usedFraction: climbing(from: 0.20, perMinute: 0.06),
                                      resetsAt: began.addingTimeInterval(9_600).ISO8601Format()),
                                .init(id: "week", label: "Weekly limit",
                                      usedFraction: climbing(from: 0.42, perMinute: 0.01),
                                      resetsAt: began.addingTimeInterval(220_000).ISO8601Format())
                             ], headlineId: "five", block: nil, account: nil, glyph: "openai",
                             fiveHourId: "five", weeklyId: "week",
                             resetCredits: .init(availableCount: 2, nextExpiry: began.addingTimeInterval(864_000).ISO8601Format(), checkedAt: nil),
                             tokenHistory: .init(lifetime: 2_410_000_000, peak: 104_000_000,
                                                 longestTurnSeconds: 1_320, currentStreakDays: 4,
                                                 longestStreakDays: 11, today: 8_000_000,
                                                 days: days([21, 10, 4, 0, 6, 18, 35, 0, 4, 0,
                                                             0, 104, 8, 0, 11, 12, 8, 13, 10, 0,
                                                             20, 29, 38, 59, 30, 16, 11, 30, 25, 8])))
        let cursor = Provider(id: "cursor", displayName: "Cursor", fidelity: "official", status: .init(kind: "ok"),
                              windows: [.init(id: "plan", label: "Plan usage",
                                              usedFraction: climbing(from: 0.33, perMinute: 0.01))],
                              headlineId: "plan", block: nil, account: nil, glyph: "cursor")
        let session = Session(id: "demo-session", name: "App Store Connect review", detail: "Desktop · Plinx",
                              state: waiting ? "waiting" : "busy", waitingFor: nil,
                              since: now.addingTimeInterval(waiting ? 40 - cycle : -240 - cycle).ISO8601Format(),
                              providerId: claude.id)
        return Self(server: .init(name: "Demo computer", version: "1", generatedAt: now.ISO8601Format(), demo: true),
                    providers: [claude, codex, cursor], sessions: [session],
                    ringSettings: PhoneLinkRingSettings(weeklyRing: "outside", weeklyRingDashed: true,
                                                       accentColor: 0x36A8EB, surfaceStyle: "darkGlass",
                                                       resetTimeFormat: "remaining"))
    }
}
