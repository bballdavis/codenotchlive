import ActivityKit
import CryptoKit
import DeviceCheck
import Foundation
import XCTest
@testable import CodeNotchLive

final class CompanionTests: XCTestCase {
    override func tearDown() {
        ActivitySeal.keyProvider = { ActivityKey.load() }
        super.tearDown()
    }

    func testPhoneLinkReadsOldAndNewResetDatesAndSessionKeys() throws {
        for (date, ownerKey) in [("0", "providerID"), ("\"2001-01-01T00:00:00Z\"", "providerId")] {
            let json = """
            {"server":{"name":"Mac","version":"1.29.0","generatedAt":"2026-12-17T00:00:00Z","demo":false},
             "providers":[{"id":"new-provider","displayName":"New Provider","fidelity":"future",
             "status":{"kind":"ok"},"windows":[{"id":"limit","label":"Limit","usedFraction":0.42,"detail":{"future":true}}],
             "headlineId":"limit","glyph":"unknown-glyph","customIcon":"invalid base64!",
             "resetCredits":{"availableCount":2,"nextExpiry":\(date)},"futureField":{"x":1}}],
             "sessions":[{"id":"s","name":"Session","detail":"","state":"running","\(ownerKey)":"new-provider"}],
             "ringSettings":{"showsRemaining":true,"weeklyRing":"futureStyle"},"futureTopLevel":true}
            """
            let reading = try JSONDecoder().decode(UsageSnapshot.self, from: Data(json.utf8))
            let provider = try XCTUnwrap(reading.providers.first)
            XCTAssertEqual(provider.resetCredits?.nextExpiry, Date(timeIntervalSinceReferenceDate: 0))
            XCTAssertEqual(reading.sessions.first?.providerID, provider.id)
            XCTAssertEqual(reading.activityContent().compact?.window?.fraction, 0.42)
            XCTAssertTrue(reading.settings.showsRemaining)
            XCTAssertTrue(reading.settings.showsReading)
            XCTAssertNil(provider.customIcon)
            let cached = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(reading))
            XCTAssertEqual(cached.providers.first?.resetCredits?.nextExpiry, provider.resetCredits?.nextExpiry)
            XCTAssertEqual(cached.sessions.first?.providerID, provider.id)
        }
    }

    // MARK: Opening a provider's app

    func testAProviderCardOffersItsAppOnlyWhenInstalled() {
        let all: (URL) -> Bool = { _ in true }
        XCTAssertEqual(ProviderApp.installed(providerID: "claude", canOpen: all), .claude)
        XCTAssertEqual(ProviderApp.installed(providerID: "claude-work", canOpen: all), .claude)
        XCTAssertEqual(ProviderApp.installed(providerID: "codex", canOpen: all), .chatGPT)
        XCTAssertEqual(ProviderApp.installed(providerID: "codex-work", canOpen: all), .chatGPT)
        // No app to open, even where the id looks close.
        for id in ["cursor", "gemini", "grok", "ollama-local", "custom-endpoint-claude"] {
            XCTAssertNil(ProviderApp.installed(providerID: id, canOpen: all), id)
        }
        let onlyChatGPT: (URL) -> Bool = { $0.scheme == "chatgpt" }
        XCTAssertNil(ProviderApp.installed(providerID: "claude", canOpen: onlyChatGPT))
        XCTAssertEqual(ProviderApp.installed(providerID: "codex", canOpen: onlyChatGPT), .chatGPT)
    }

    /// A scheme iOS isn't told about reads as not installed, and the icon
    /// would silently never show.
    func testEveryProviderAppSchemeIsDeclared() {
        let declared = Bundle.main.object(forInfoDictionaryKey: "LSApplicationQueriesSchemes") as? [String]
        for app in ProviderApp.all {
            XCTAssertTrue(declared?.contains(app.url.scheme ?? "") == true, app.name)
        }
    }

    // MARK: Going live

    /// What iOS leaves after its eight hours: an activity still listed, for
    /// its card on the Lock Screen, but gone from the island.
    @MainActor func testAnEndedCardDoesNotCountAsLive() async throws {
        try XCTSkipUnless(ActivityAuthorizationInfo().areActivitiesEnabled)
        let content = ActivityContent(state: UsageSnapshot.demo.activityContent(), staleDate: nil)
        let activity = try Activity.request(attributes: RingActivity(), content: content)
        await activity.end(content, dismissalPolicy: .default)
        for _ in 0..<50 where activity.activityState != .ended {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(Activity<RingActivity>.activities.contains { $0.id == activity.id })
        XCTAssertFalse(Activity<RingActivity>.running.contains { $0.id == activity.id })
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    /// iOS keeps an activity that is stale as it starts off the island.
    @MainActor func testANewActivityNeverStartsStale() {
        let state = UsageSnapshot.demo.activityContent()
        let current = UsageModel.firstContent(state, now: state.updatedAt)
        XCTAssertEqual(current.staleDate, state.updatedAt.addingTimeInterval(RingActivity.freshFor))
        let hourLater = state.updatedAt.addingTimeInterval(3_600)
        XCTAssertGreaterThan(UsageModel.firstContent(state, now: hourLater).staleDate ?? .distantPast, hourLater)
    }

    // MARK: Demo rings

    /// The demo moves as a Mac would: limits climb over a minute, start over
    /// short of full, and reset times count down rather than staying put.
    func testDemoRingsMoveOverTime() throws {
        let now = Date.now
        func session(_ snapshot: UsageSnapshot) throws -> PhoneLinkSnapshot.Window {
            let claude = try XCTUnwrap(snapshot.providers.first { $0.id == "claude" })
            return try XCTUnwrap(claude.windows.first { $0.id == "five" })
        }
        let start = try session(.demo(elapsed: 0, now: now))
        let later = try session(.demo(elapsed: 60, now: now.addingTimeInterval(60)))
        XCTAssertEqual(start.usedFraction ?? 0, 0.06, accuracy: 0.001)
        XCTAssertGreaterThan(later.usedFraction ?? 0, start.usedFraction ?? 0)
        XCTAssertEqual(start.resetsAt, later.resetsAt)
        for minute in stride(from: 0.0, through: 600, by: 7) {
            for provider in UsageSnapshot.demo(elapsed: minute * 60, now: now).providers {
                for window in provider.windows {
                    XCTAssertLessThan(window.usedFraction ?? 0, 0.93, "\(provider.id) \(window.id) at \(minute) min")
                }
            }
        }
        let working = UsageSnapshot.demo(elapsed: 10, now: now).sessions.first?.state
        let waiting = UsageSnapshot.demo(elapsed: 50, now: now).sessions.first?.state
        XCTAssertEqual(working, "busy")
        XCTAssertEqual(waiting, "waiting")
    }

    // MARK: Sealed relay pushes

    private struct SealVectors: Decodable {
        struct Case: Decodable {
            let name: String
            let islandTrailing: String
            let pinnedId: String?
            let background: String
            let sealed: String
        }
        let key: String
        let cases: [Case]
    }

    /// Written by the relay's Go tests (`TestSealVectors`), so these check the
    /// two sides of the seal against each other.
    private static let relayTestdata = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("relay/managed/testdata")

    private func sealVectors() throws -> SealVectors {
        try JSONDecoder().decode(SealVectors.self, from: Data(contentsOf: Self.relayTestdata
            .appendingPathComponent("activity-seal-vectors.json")))
    }

    private func pushedState(_ sealed: String) throws -> RingActivity.ContentState {
        try JSONDecoder().decode(RingActivity.ContentState.self, from: Data(#"{"sealed":"\#(sealed)"}"#.utf8))
    }

    func testSealedRelayPushBuildsTheSameActivityAsTheFullSnapshot() throws {
        let vectors = try sealVectors()
        let full = try JSONDecoder().decode(UsageSnapshot.self, from: Data(contentsOf: Self.relayTestdata
            .appendingPathComponent("activity-snapshot.json")))
        let key = SymmetricKey(data: try XCTUnwrap(Data(base64Encoded: vectors.key)))
        ActivitySeal.keyProvider = { key }
        XCTAssertEqual(vectors.cases.count, 2)
        for vector in vectors.cases {
            let pushed = try pushedState(vector.sealed)
            // The relay trims the snapshot to what the activity draws; the
            // activity must come out exactly as the full snapshot makes it.
            let expected = full.activityContent(
                islandTrailing: try XCTUnwrap(IslandTrailing(rawValue: vector.islandTrailing)),
                pinnedID: vector.pinnedId,
                background: try XCTUnwrap(LiveBackground(rawValue: vector.background)),
                // The relay doesn't carry the size: the widget reads it here.
                size: .stored)
            XCTAssertEqual(pushed, expected, vector.name)
            XCTAssertEqual(pushed.rings.count, 5, vector.name)
            XCTAssertEqual(pushed.remainingCount, 1, vector.name)
        }
        let defaults = try pushedState(vectors.cases[0].sealed)
        // The pace tick reaches the activity's rings, as the Mac draws it.
        XCTAssertEqual(defaults.rings.first { $0.id == "claude" }?.window?.pace, 0.4)
        XCTAssertEqual(defaults.compact?.id, "grok")
        XCTAssertEqual(defaults.secondary?.id, "codex")
        XCTAssertEqual(defaults.surface, .backdrop)
        let pinned = try pushedState(vectors.cases[1].sealed)
        XCTAssertEqual(pinned.compact?.id, "codex")
        XCTAssertNil(pinned.secondary)
        XCTAssertEqual(pinned.surface, .glass)
    }

    func testSealedPushNeedsThisPhonesKey() throws {
        let sealed = try sealVectors().cases[0].sealed
        ActivitySeal.keyProvider = { SymmetricKey(size: .bits256) }
        XCTAssertThrowsError(try pushedState(sealed))
        ActivitySeal.keyProvider = { nil }
        XCTAssertThrowsError(try pushedState(sealed))
        var tampered = try XCTUnwrap(Data(base64Encoded: sealed))
        tampered[tampered.count - 1] ^= 1
        let key = SymmetricKey(data: try XCTUnwrap(Data(base64Encoded: try sealVectors().key)))
        XCTAssertThrowsError(try ActivitySeal.open(tampered, key: key))
    }

    func testSealedPushDoesNotDependOnTheDecodersDataStrategy() throws {
        let vectors = try sealVectors()
        let key = SymmetricKey(data: try XCTUnwrap(Data(base64Encoded: vectors.key)))
        ActivitySeal.keyProvider = { key }
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .deferredToData
        let json = Data(#"{"sealed":"\#(vectors.cases[0].sealed)"}"#.utf8)
        XCTAssertEqual(try decoder.decode(RingActivity.ContentState.self, from: json),
                       try pushedState(vectors.cases[0].sealed))
        XCTAssertThrowsError(try pushedState("not base64!"))
    }

    func testActivityRegistrationMatchesTheRelay() throws {
        let registration = ActivityRegistration(token: "ab", environment: "sandbox", key: Data(repeating: 1, count: 32),
                                                islandTrailing: "secondRing", pinnedId: nil, background: "backdrop",
                                                startedAt: 1)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(registration)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["token", "environment", "key", "islandTrailing", "background", "startedAt"])
        XCTAssertEqual(object["key"] as? String, Data(repeating: 1, count: 32).base64EncodedString())
        let older = try JSONDecoder().decode(RelaySources.self, from: Data(#"{"sources":[],"selectedId":""}"#.utf8))
        XCTAssertNil(older.push)
        let current = try JSONDecoder().decode(RelaySources.self,
                                               from: Data(#"{"sources":[],"selectedId":"","push":true}"#.utf8))
        XCTAssertEqual(current.push, true)
    }

    func testCompactUsesOriginalWeeklyWindowWhenMacSwapsHeadline() throws {
        let codex = UsageSnapshot.Provider(
            id: "codex", displayName: "Codex", fidelity: "official", status: .init(kind: "ok"),
            windows: [.init(id: "five", label: "5-hour limit", usedFraction: 0.46),
                      .init(id: "week", label: "Weekly limit", usedFraction: 0.88)],
            headlineId: "week", block: nil, account: nil, glyph: "openai",
            fiveHourId: "five", weeklyId: "five", compactWeeklyId: "week"
        )
        let snapshot = sample([provider("claude", fraction: 0.64), codex])
        let state = snapshot.activityContent()
        XCTAssertEqual(state.rings.map(\.id), ["claude", "codex"])
        XCTAssertEqual(state.rings.last?.weekly?.label, "5-hour limit")
        XCTAssertEqual(state.compact?.id, "codex")
        XCTAssertEqual(state.compact?.window?.fraction, 0.88)
    }

    func testStaleProvidersDoNotWinAndEqualProvidersKeepPriorSelection() {
        let providers = [provider("a", fraction: 0.75), provider("b", fraction: 0.75),
                         provider("stale", fraction: 1, status: "stale")]
        let snapshot = sample(providers)
        XCTAssertEqual(snapshot.activityContent().compact?.id, "a")
        XCTAssertEqual(snapshot.activityContent(previousID: "b").compact?.id, "b")
        XCTAssertEqual(snapshot.activityContent(previousID: "stale").compact?.id, "a")
    }

    func testIslandShowsRunnerUpRingOrPercentage() {
        let snapshot = sample([provider("a", fraction: 0.3), provider("b", fraction: 0.8),
                               provider("c", fraction: 0.5), provider("stale", fraction: 0.9, status: "stale")])
        let state = snapshot.activityContent()
        XCTAssertEqual(state.compact?.id, "b")
        XCTAssertEqual(state.secondary?.id, "c")
        XCTAssertNil(snapshot.activityContent(islandTrailing: .percentage).secondary)
        XCTAssertNil(sample([provider("a", fraction: 0.3)]).activityContent().secondary)
    }

    func testPinnedProviderLeadsTheIslandAndTheFullestOfTheRestFollows() {
        let snapshot = sample([provider("a", fraction: 0.3), provider("b", fraction: 0.8),
                               provider("c", fraction: 0.5), provider("stale", fraction: 0.9, status: "stale")])
        let pinned = snapshot.activityContent(previousID: "b", pinnedID: "a")
        XCTAssertEqual(pinned.compact?.id, "a")
        XCTAssertEqual(pinned.secondary?.id, "b")
        // A pin with no reading to show falls back to the fullest ring.
        XCTAssertEqual(snapshot.activityContent(pinnedID: "stale").compact?.id, "b")
        XCTAssertEqual(snapshot.activityContent(pinnedID: "gone").compact?.id, "b")
    }

    func testPairingSaysWhyAppAttestFailedAndTheDetailsSayWhichError() {
        let failure = ManagedRelayClient.attestationFailure(DCError(.serverUnavailable))
        let message = failure.errorDescription ?? ""
        XCTAssertTrue(message.contains("App Attest server couldn’t be reached"), message)
        XCTAssertTrue(message.contains("still works"), message)
        XCTAssertFalse(message.contains("error 4"), message)
        // The details carry the case and the code App Attest threw.
        let details = ErrorReport.text(for: failure, during: "Pairing with the relay at relay.example", shown: message)
        XCTAssertTrue(details.contains("While: Pairing with the relay at relay.example"), details)
        XCTAssertTrue(details.contains("Shown: \(message)"), details)
        XCTAssertTrue(details.contains("ManagedRelayClient.Failure.attestationOnPhone"), details)
        XCTAssertTrue(details.contains("Caused by: \(DCError.errorDomain) 4"), details)
        XCTAssertTrue(details.contains("CodeNotchLive "), details)
        // An error from elsewhere keeps its domain and code, and what it wraps.
        let wrapped = NSError(domain: "Outer", code: 2, userInfo: [NSUnderlyingErrorKey: NSError(domain: "Inner", code: 9)])
        let chain = ErrorReport.text(for: wrapped, during: "Testing", shown: "Oops")
        XCTAssertTrue(chain.contains("Error: Outer 2"), chain)
        XCTAssertTrue(chain.contains("Caused by: Inner 9"), chain)
        // Tests run in the Simulator, which has no App Attest.
        let missing = ManagedRelayClient.attestationFailure(nil).errorDescription ?? ""
        XCTAssertTrue(missing.contains("pair from an iPhone"), missing)
        // A refusal from the relay spends the code, so it asks for a fresh one.
        XCTAssertTrue(ManagedRelayClient.Failure.attestation.errorDescription?.contains("fresh code") == true)
    }

    func testRelayRefusalDetailsSayWhoAnswered() {
        // A proxy's block page shows by its title, with the headers that name it.
        let page = Data("<html><head><title>Attention Required! |\n Cloudflare</title></head><body>…</body></html>".utf8)
        let refusal = ManagedRelayClient.Refusal(
            failure: ManagedRelayClient.failure(status: 403, enrollment: true),
            reply: .init(status: 403, headers: [("Server", "cloudflare"), ("CF-Ray", "abc-DFW")], body: page))
        let message = refusal.localizedDescription
        XCTAssertTrue(message.contains("something in front of it"), message)
        let details = ErrorReport.text(for: refusal, during: "Pairing with the relay at relay.example", shown: message)
        XCTAssertTrue(details.contains("Error: CodeNotchLive.ManagedRelayClient.Failure.attestation (code 9)"), details)
        XCTAssertTrue(details.contains(#"Caused by: HTTP 403, Server: cloudflare, CF-Ray: abc-DFW, body: page titled "Attention Required! | Cloudflare""#), details)
        // The relay's own refusal is a line of plain text.
        let relay = ManagedRelayClient.Reply(status: 403, headers: [], body: Data("this iPhone could not verify the app\n".utf8))
        XCTAssertEqual(relay.reportDescription, "HTTP 403, body: this iPhone could not verify the app")
        XCTAssertEqual(ManagedRelayClient.Reply(status: 403, headers: [], body: Data()).reportDescription, "HTTP 403, empty body")
        let long = ManagedRelayClient.Reply(status: 500, headers: [], body: Data(String(repeating: "x ", count: 200).utf8))
        XCTAssertTrue(long.reportDescription.hasSuffix("…"), long.reportDescription)
        // Each status keeps its meaning; outside enrollment a 403 is unexpected.
        XCTAssertTrue(ManagedRelayClient.failure(status: 404, enrollment: false).isUnsupported)
        XCTAssertEqual(ManagedRelayClient.failure(status: 401, enrollment: true).errorDescription,
                       ManagedRelayClient.Failure.expiredInvite.errorDescription)
        XCTAssertEqual(ManagedRelayClient.failure(status: 403, enrollment: false).errorDescription,
                       ManagedRelayClient.Failure.invalidResponse.errorDescription)
        XCTAssertEqual(ManagedRelayClient.failure(status: 503, enrollment: false).errorDescription,
                       ManagedRelayClient.Failure.unavailable.errorDescription)
    }

    @MainActor
    func testPairingErrorStaysUntilClosedWhileRefreshesComeAndGo() async {
        let model = UsageModel()
        // Not a pairing link, so pairing fails without the network.
        await model.pair("not a pairing link")
        let shown = model.message
        XCTAssertNotNil(shown)
        XCTAssertTrue(model.messageHeld)
        // Refreshes beside it, on the pairing still in place, neither clear it nor replace it.
        model.settle(nil)
        XCTAssertEqual(model.message, shown)
        model.settle(ManagedRelayClient.Failure.unavailable, during: "Reading the computer")
        XCTAssertEqual(model.message, shown)
        XCTAssertTrue(model.messageDetails?.contains("While: Pairing with a computer") == true, model.messageDetails ?? "")
        // Once it's closed, refreshes speak again.
        model.dismissMessage()
        XCTAssertNil(model.message)
        model.settle(ManagedRelayClient.Failure.unavailable, during: "Reading the computer")
        XCTAssertEqual(model.message, ManagedRelayClient.Failure.unavailable.errorDescription)
        XCTAssertFalse(model.messageHeld)
        model.settle(nil)
        XCTAssertNil(model.message)
        // A new pairing starts clean and holds its own error.
        await model.pair("still not a pairing link")
        XCTAssertTrue(model.messageHeld)
        model.dismissMessage()
    }

    func testLiveCardShowsTheFullestThreeAndCountsTheRest() {
        let snapshot = sample([provider("a", fraction: 0.6), provider("b", fraction: 0.2),
                               provider("c", fraction: 0.9), provider("d", fraction: 0.4),
                               provider("e", fraction: 0.1)])
        let shown = LiveNotchCard.shown(snapshot.activityContent())
        XCTAssertEqual(shown.rings.map(\.id), ["a", "c", "d"])
        XCTAssertEqual(shown.more, 2)
        // The ring the island leads with stays, however low.
        let pinned = LiveNotchCard.shown(snapshot.activityContent(pinnedID: "e"))
        XCTAssertEqual(pinned.rings.map(\.id), ["a", "c", "e"])
        XCTAssertEqual(pinned.more, 2)
        // Past five, the rings the activity left out count too.
        let six = sample((1...6).map { provider("p\($0)", fraction: Double($0) / 10) }).activityContent()
        XCTAssertEqual(LiveNotchCard.shown(six).rings.map(\.id), ["p3", "p4", "p5"])
        XCTAssertEqual(LiveNotchCard.shown(six).more, 3)
        // Three or fewer all show.
        let few = LiveNotchCard.shown(sample([provider("a", fraction: 0.1), provider("b", fraction: 0.2)])
            .activityContent())
        XCTAssertEqual(few.rings.map(\.id), ["a", "b"])
        XCTAssertEqual(few.more, 0)
    }

    func testLiveCardShowsTheDotForFiveMinutesThenTheAge() {
        let state = sample([provider("a", fraction: 0.4)]).activityContent()
        XCTAssertTrue(LiveNotchCard.isLive(state, stale: false, now: state.updatedAt.addingTimeInterval(240)))
        XCTAssertFalse(LiveNotchCard.isLive(state, stale: false, now: state.updatedAt.addingTimeInterval(300)))
        XCTAssertFalse(LiveNotchCard.isLive(state, stale: true, now: state.updatedAt))
    }

    func testActivityCarriesTheChosenSizeAndOlderStatesReadAsCompact() throws {
        let snapshot = sample([provider("a", fraction: 0.4)])
        let large = snapshot.activityContent(size: .large)
        let decoded = try JSONDecoder().decode(RingActivity.ContentState.self, from: JSONEncoder().encode(large))
        XCTAssertEqual(decoded.lockScreenSize, .large)
        let compact = try JSONEncoder().encode(snapshot.activityContent())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: compact) as? [String: Any])
        XCTAssertNil(object["size"])
        XCTAssertEqual(try JSONDecoder().decode(RingActivity.ContentState.self, from: compact).lockScreenSize,
                       .compact)
    }

    func testLargeLockScreenCardHangsItsNotchAsDeepAsTheBareIsland() {
        let snapshot = sample([provider("a", fraction: 0.4)])
        let compact = LiveNotchCard.height(snapshot.activityContent(), width: 360, place: .lockScreen)
        let large = LiveNotchCard.height(snapshot.activityContent(size: .large), width: 360, place: .lockScreen)
        XCTAssertEqual(compact, 61)
        // Deeper by what the bare island takes back from the camera's row.
        XCTAssertEqual(large - compact, LiveNotchCard.cameraRow - LiveNotchCard.band)
        // The island keeps one size, whatever the lock screen's.
        for place in [LiveNotchCard.Place.island, .bareIsland] {
            XCTAssertEqual(LiveNotchCard.height(snapshot.activityContent(size: .large), width: 374, place: place),
                           LiveNotchCard.height(snapshot.activityContent(), width: 374, place: place))
        }
        XCTAssertEqual(LiveNotchCard.height(snapshot.activityContent(), width: 374, place: .bareIsland),
                       LiveNotchCard.height(snapshot.activityContent(), width: 374, place: .island))
    }

    func testActivityCarriesTheChosenBackgroundAndOlderStatesReadAsBackdrop() throws {
        let snapshot = sample([provider("a", fraction: 0.4)])
        let glass = snapshot.activityContent(background: .glass)
        let decoded = try JSONDecoder().decode(RingActivity.ContentState.self, from: JSONEncoder().encode(glass))
        XCTAssertEqual(decoded.surface, .glass)
        // The backdrop stays out of the payload, so a running activity from
        // before the setting existed decodes as one that chose the backdrop.
        let backdrop = snapshot.activityContent()
        let payload = try JSONEncoder().encode(backdrop)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertNil(object["background"])
        XCTAssertEqual(try JSONDecoder().decode(RingActivity.ContentState.self, from: payload).surface, .backdrop)
    }

    func testLegacyV3PayloadUsesDefaultsAndHeadline() throws {
        let json = """
        {"server":{"name":"Mac","version":"1.0","generatedAt":"2026-12-03T08:00:00Z","demo":false},
         "providers":[{"id":"codex","displayName":"Codex","fidelity":"official","status":{"kind":"ok"},
                       "windows":[{"id":"primary","label":"Session","usedFraction":0.23,"resetsAt":null}],
                       "headlineId":"primary","block":null,"account":null}],"sessions":[]}
        """
        let snapshot = try JSONDecoder().decode(UsageSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.settings, PhoneLinkRingSettings())
        XCTAssertEqual(snapshot.activityContent().compact?.id, "codex")
        XCTAssertEqual(snapshot.activityContent().compact?.window?.fraction, 0.23)
        XCTAssertNil(snapshot.providers.first?.tokenHistory)
        XCTAssertNil(snapshot.providers.first?.projects)
    }

    func testWideScreensStandTheDockUpAndShowCardsSideBySide() {
        typealias Layout = UsageDashboardLayout
        // The dock stands up only on screens wider than tall and roomy enough.
        XCTAssertTrue(Layout.docksBeside(CGSize(width: 951, height: 669)))     // Duo, open
        XCTAssertTrue(Layout.docksBeside(CGSize(width: 1194, height: 834)))    // iPad, landscape
        XCTAssertFalse(Layout.docksBeside(CGSize(width: 402, height: 874)))    // iPhone
        XCTAssertFalse(Layout.docksBeside(CGSize(width: 834, height: 1194)))   // iPad, portrait

        // A phone: one card, the width less its gutters, centred on the glass.
        let phone = Layout.cardStrip(screenWidth: 402, docksBeside: false, leadingInset: 0, trailingInset: 0)
        XCTAssertEqual(phone.minX, 16)
        XCTAssertEqual(phone.width, 370)
        XCTAssertEqual(Layout.columns(stripWidth: phone.width, count: 3), 1)
        XCTAssertEqual(Layout.cardWidth(stripWidth: phone.width, columns: 1), 370)
        XCTAssertEqual(Layout.cardCentre(column: 0, columns: 1, width: 370), 0)

        // The closed Duo keeps its camera and status bar down the right edge:
        // the card stops at that inset instead of running under it, and
        // still hangs from the selected ring by its tail.
        let closed = Layout.cardStrip(screenWidth: 466, docksBeside: false, leadingInset: 0, trailingInset: 76)
        XCTAssertEqual(closed.minX, 16)
        XCTAssertEqual(closed.minX + closed.width, 466 - 76)
        let closedRow = Layout.cardRow(strip: closed, screenWidth: 466, columns: 1, selectedColumn: 0,
                                       ringOffset: -75, direction: .down)
        XCTAssertGreaterThanOrEqual(closedRow.minX, closed.minX)
        XCTAssertLessThanOrEqual(closedRow.minX + closedRow.cardWidth, 466 - 76)
        XCTAssertEqual(closedRow.minX + closedRow.cardWidth / 2 + (closedRow.tailOffset ?? .nan), 466 / 2 - 75,
                       accuracy: 0.001)

        // An iPad on its side takes three; one in portrait two, dock below.
        let wide = Layout.cardStrip(screenWidth: 1194, docksBeside: true, leadingInset: 0, trailingInset: 0)
        XCTAssertEqual(Layout.columns(stripWidth: wide.width, count: 5), 3)
        let tall = Layout.cardStrip(screenWidth: 834, docksBeside: false, leadingInset: 0, trailingInset: 0)
        XCTAssertEqual(Layout.columns(stripWidth: tall.width, count: 5), 2)
        // Never wider than reads well, however few providers share the strip.
        XCTAssertEqual(Layout.cardWidth(stripWidth: wide.width, columns: 1), 500)

        // The open Duo: the dock, as wide as a phone's dock is tall, centred
        // in the bezel's inset at the right; the strip runs from the left
        // gutter to a gap short of it, and holds two cards a phone card wide.
        let duoInset: CGFloat = 89
        XCTAssertEqual(Layout.dockColumnWidth, 64)
        XCTAssertEqual(Layout.dockSlotWidth(trailingInset: duoInset), duoInset)
        XCTAssertEqual(Layout.dockSlotWidth(trailingInset: 0), 64 + 2 * Layout.dockMargin)
        let duo = Layout.cardStrip(screenWidth: 951, docksBeside: true, leadingInset: 0, trailingInset: duoInset)
        XCTAssertEqual(duo.minX, 16)
        XCTAssertEqual(duo.minX + duo.width + Layout.cardGap + Layout.dockColumnWidth / 2 + duoInset / 2, 951,
                       accuracy: 0.001)
        XCTAssertEqual(Layout.columns(stripWidth: duo.width, count: 3), 2)
        XCTAssertEqual(Layout.columns(stripWidth: duo.width, count: 1), 1)
        let duoCard = Layout.cardWidth(stripWidth: duo.width, columns: 2)
        XCTAssertEqual(duoCard, 340)
        XCTAssertLessThan(2 * duoCard + Layout.cardGap, duo.width)
        XCTAssertEqual(Layout.cardCentre(column: 0, columns: 2, width: duoCard),
                       -Layout.cardCentre(column: 1, columns: 2, width: duoCard), accuracy: 0.001)

        // Three rings on the open Duo, two cards: whichever ring is selected,
        // the pair sits centred on the glass, under the notch, and neither
        // wears a tail.
        let rings = UsageNotchLayout(count: 3, selected: 0, screenWidth: 951, edge: .top,
                                     bezelInset: 0, cutoutWidth: 0)
        var start = 0
        for selected in [0, 2, 1, 0] {
            let window = Layout.cardWindow(count: 3, columns: 2, selected: selected, previousStart: start)
            XCTAssertTrue(window.contains(selected))
            let placed = Layout.cardRow(strip: duo, screenWidth: 951, columns: window.count,
                                        selectedColumn: selected - window.lowerBound,
                                        ringOffset: rings.cellOffset(for: selected), direction: .down)
            XCTAssertNil(placed.tailOffset, "ring \(selected)")
            XCTAssertEqual(placed.minX + placed.span / 2, 951 / 2, accuracy: 0.001)
            XCTAssertLessThanOrEqual(placed.minX + placed.span, duo.minX + duo.width + 0.001)
            start = window.lowerBound
        }

        // Where the glass's middle would put the row against the dock, the
        // strip holds it back; a lone card keeps its tail, pinned to the end
        // nearest its ring when it can't reach.
        let far = Layout.cardRow(strip: wide, screenWidth: 1194, columns: 3, selectedColumn: 0,
                                 ringOffset: 0, direction: .down)
        XCTAssertNil(far.tailOffset)
        XCTAssertEqual(far.minX + far.span, wide.minX + wide.width, accuracy: 0.001)
        let lone = Layout.cardRow(strip: phone, screenWidth: 402, columns: 1, selectedColumn: 0,
                                  ringOffset: -190, direction: .down)
        XCTAssertEqual(lone.minX, 16)
        XCTAssertEqual(lone.tailOffset ?? .nan, -190, accuracy: 0.001)

        // The selected card is always up; the rest hold still while it is
        // among them, and slide only as far as they must when it isn't: the
        // card at the far end goes off the side.
        XCTAssertEqual(Layout.cardWindow(count: 3, columns: 2, selected: 0, previousStart: 0), 0..<2)
        XCTAssertEqual(Layout.cardWindow(count: 3, columns: 2, selected: 1, previousStart: 0), 0..<2)
        XCTAssertEqual(Layout.cardWindow(count: 3, columns: 2, selected: 2, previousStart: 0), 1..<3)
        XCTAssertEqual(Layout.cardWindow(count: 3, columns: 2, selected: 1, previousStart: 1), 1..<3)
        XCTAssertEqual(Layout.cardWindow(count: 3, columns: 2, selected: 0, previousStart: 1), 0..<2)
        XCTAssertEqual(Layout.cardWindow(count: 6, columns: 3, selected: 5, previousStart: 0), 3..<6)
        XCTAssertEqual(Layout.cardWindow(count: 2, columns: 3, selected: 1, previousStart: 4), 0..<2)
        XCTAssertEqual(Layout.cardWindow(count: 0, columns: 2, selected: 0, previousStart: 0), 0..<0)
    }

    func testDashboardCentresNotchAndCardOnTheFullScreen() {
        XCTAssertEqual(UsageDashboardLayout.visibleRange(count: 6, capacity: 2, selected: 5), 4..<6)
        XCTAssertEqual(UsageDashboardLayout.visibleRange(count: 6, capacity: 3, selected: 4), 2..<5)
        XCTAssertEqual(UsageDashboardLayout.visibleRange(count: 0, capacity: 3, selected: 0), 0..<0)
        XCTAssertEqual(UsageDashboardLayout.cutoutWidth(topInset: 62), 126)
        XCTAssertEqual(UsageDashboardLayout.cutoutWidth(topInset: 47), 210)
        XCTAssertEqual(UsageDashboardLayout.cutoutWidth(topInset: 20), 0)
        XCTAssertEqual(UsageDashboardLayout.cutoutWidth(topInset: 0), 0)
        XCTAssertEqual(UsageDashboardLayout.cutoutWidth(topInset: 82), 0)

        // The band the notch hangs from is the status bar wherever something
        // sits in its middle, and gone where the bar is one of its own.
        XCTAssertEqual(UsageDashboardLayout.topBand(topInset: 62), 62)
        XCTAssertEqual(UsageDashboardLayout.topBand(topInset: 47), 47)
        XCTAssertEqual(UsageDashboardLayout.topBand(topInset: 20), 20)
        XCTAssertEqual(UsageDashboardLayout.topBand(topInset: 82), 0)
        XCTAssertEqual(UsageDashboardLayout.statusBarClearance(topInset: 62, screenWidth: 402), 0)

        // An iPhone Duo open in portrait: the notch rises into the status bar
        // and stays clear of its clock, an overflow cell taking the rest.
        let clearance = UsageDashboardLayout.statusBarClearance(topInset: 82, screenWidth: 669)
        let portrait = UsageNotchLayout(count: 6, selected: 0, screenWidth: 669, edge: .top,
                                        bezelInset: UsageDashboardLayout.topBand(topInset: 82), cutoutWidth: 0,
                                        clearance: clearance)
        XCTAssertLessThanOrEqual(portrait.length / 2, 669 * 0.82 - 669 / 2)
        XCTAssertTrue(portrait.hasOverflow)
        XCTAssertEqual(portrait.depth, NotchLayout.bodyDepth(for: .top), accuracy: 0.001)

        // An iPhone Duo open: no cutout, the rings centred on the glass.
        let open = UsageNotchLayout(count: 3, selected: 1, screenWidth: 951, edge: .top,
                                    bezelInset: 0, cutoutWidth: 0)
        XCTAssertEqual(open.visible, 0..<3)
        XCTAssertFalse(open.hasOverflow)
        XCTAssertEqual(open.length, NotchLayout.shapeLength(cellCount: 3, edge: .top), accuracy: 0.001)
        XCTAssertEqual(open.cellOffset(for: 1), 0, accuracy: 0.001)
        XCTAssertEqual(open.cellOffset(for: 0), -open.cellOffset(for: 2), accuracy: 0.001)
        XCTAssertEqual(open.depth, NotchLayout.bodyDepth(for: .top), accuracy: 0.001)

        // One ring under a Dynamic Island: the notch is still as wide as the
        // island over it, and as deep as the status bar it hangs from plus
        // the Mac's body, the ring in its middle.
        let island = UsageNotchLayout(count: 1, selected: 0, screenWidth: 402, edge: .top,
                                      bezelInset: 62, cutoutWidth: 126)
        XCTAssertGreaterThan(island.length, NotchLayout.shapeLength(cellCount: 1, edge: .top))
        XCTAssertGreaterThanOrEqual(island.length, 126 + 2 * NotchLayout.curlRadius)
        XCTAssertEqual(island.cellOffset(for: 0), 0, accuracy: 0.001)
        XCTAssertEqual(island.depth, 62 + NotchLayout.bodyDepth(for: .top), accuracy: 0.001)

        // A weekly line makes the notch no deeper. As much shows above the
        // outermost ring as under the last figures, whichever edge the notch
        // hangs from and whatever is under the rings.
        for edge in [UsageNotchEdge.top, .bottom] {
            for (weekly, outer) in [(false, false), (true, false), (true, true)] {
                let notch = UsageNotchLayout(count: 3, selected: 0, screenWidth: 466, edge: edge,
                                             bezelInset: 0, cutoutWidth: 0, weeklyLine: weekly, outerRing: outer)
                let bled = NotchLayout.bezelBleed
                let outset = outer ? UsageNotchReading.outerRingOutset : 0
                XCTAssertEqual(notch.bodyDepth, NotchLayout.bodyDepth(for: .top), accuracy: 0.001)
                let figures = NotchLayout.ringDiameter + notch.labelGap
                    + ReadingStack.font(UsageNotchReading.headlineSize).ascender
                    + (weekly ? UsageNotchReading.weeklyDepth : 0)
                let above = notch.cellsTop - outset - (edge == .top ? bled : 0)
                let below = notch.bodyDepth - (edge == .top ? 0 : bled) - notch.cellsTop - figures
                XCTAssertEqual(above, below, accuracy: 0.001, "\(edge) \(weekly) \(outer)")
                XCTAssertGreaterThan(above, 8, "\(edge) \(weekly) \(outer)")
            }
        }

        // More providers than fit: never wider than the screen, the selection
        // stays in view, and a hidden one points at the overflow cell.
        let crowded = UsageNotchLayout(count: 12, selected: 11, screenWidth: 320, edge: .bottom,
                                       bezelInset: 34, cutoutWidth: 0)
        XCTAssertTrue(crowded.hasOverflow)
        XCTAssertTrue(crowded.visible.contains(11))
        XCTAssertLessThanOrEqual(crowded.length, 320)
        XCTAssertGreaterThan(crowded.cellOffset(for: 0), crowded.cellOffset(for: 11))
        XCTAssertLessThanOrEqual(crowded.cellOffset(for: 0), crowded.length / 2)
    }

    func testDockSaysHowFreshTheReadingIs() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ReadingStatus(readingDate: now.addingTimeInterval(-20), now: now, refreshFailed: false), .fresh)
        XCTAssertEqual(ReadingStatus(readingDate: now.addingTimeInterval(-240), now: now, refreshFailed: false), .fresh)
        XCTAssertEqual(ReadingStatus(readingDate: now.addingTimeInterval(-300), now: now, refreshFailed: false), .stale)
        XCTAssertEqual(ReadingStatus(readingDate: now.addingTimeInterval(-20), now: now, refreshFailed: true), .offline)
        XCTAssertEqual(ReadingStatus.fresh.text(readingDate: now.addingTimeInterval(-20), now: now),
                       "Updated just now")
        XCTAssertEqual(ReadingStatus.stale.text(readingDate: now.addingTimeInterval(-300), now: now),
                       "Last reading 5 min ago")
        XCTAssertTrue(ReadingStatus.offline.text(readingDate: now.addingTimeInterval(-7_200), now: now)
            .hasPrefix("Offline · last reading at "))
    }

    func testMirroredSettingsAndMacPercentageFormatting() throws {
        let settings = PhoneLinkRingSettings(showsRemaining: true, showsWeeklyReading: true,
                                             weeklyRing: "inside", weeklyRingDashed: true,
                                             watchLimit: 0.40, criticalLimit: 0.62,
                                             colorTransitionStyle: "ramp", accentColor: 0x36A8EB)
        let source = sample([provider("a", fraction: 0.997)], settings: settings)
        let snapshot = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(source))
        let state = snapshot.activityContent()
        XCTAssertEqual(state.settings, settings)
        XCTAssertEqual(state.rings.first?.window?.percent(remaining: true), "0.3%")
        XCTAssertEqual(sample([provider("b", fraction: 1.12)]).activityContent().compact?.window?.percent(remaining: false), "112%")
    }

    func testWeeklyReadingSitsUnderTheHeadlineWheneverThereIsOne() throws {
        // The Mac's own weekly-reading setting is off by default; the phone
        // shows the weekly line anyway.
        let settings = PhoneLinkRingSettings()
        var both = UsageSnapshot.Provider(id: "a", displayName: "a", fidelity: "official", status: .init(kind: "ok"),
                                          windows: [.init(id: "session", label: "Session", usedFraction: 0.06),
                                                    .init(id: "week", label: "Weekly limit", usedFraction: 0.44)],
                                          headlineId: "session", block: nil, account: nil)
        both.weeklyId = "week"
        var only = provider("b", fraction: 0.33)
        only.weeklyId = "session"
        XCTAssertEqual(both.weeklyReading(settings), "44%")
        XCTAssertNil(provider("c", fraction: 0.2).weeklyReading(settings))
        XCTAssertNil(only.weeklyReading(settings), "the headline isn't repeated under itself")

        // A real Mac always sends its own headline text; the demo rings don't.
        var fromMac = both
        fromMac.headlineReading = "6%"
        XCTAssertEqual(fromMac.weeklyReading(settings), "44%")
        fromMac.headlineReading = "12 tok/s"
        XCTAssertNil(fromMac.weeklyReading(settings), "nothing goes under a headline that isn't a percentage")

        let rings = sample([both, only], settings: settings).activityContent().rings
        XCTAssertEqual(rings.map { $0.liveReading(settings).weekly }, ["44%", nil])

        // Both lines' figures stand inside the ring beside them.
        XCTAssertLessThanOrEqual(ReadingStack.figureHeight(headlineSize: LiveNotchMetrics.headline,
                                                           weeklySize: LiveNotchMetrics.weekly,
                                                           gap: LiveNotchMetrics.weeklyGap), LiveNotchMetrics.ring)
    }

    func testActivityKeepsCompactSelectionWhenFullCardTruncates() throws {
        let repeated = String(repeating: "🧑🏿‍💻", count: 180)
        let snapshot = sample((0..<12).map { provider("p\($0)", fraction: Double($0) / 20, name: repeated) })
        let state = snapshot.activityContent()
        XCTAssertLessThanOrEqual(state.rings.count, 5)
        XCTAssertEqual(state.rings.count + state.remainingCount, 12)
        XCTAssertEqual(state.compact?.id, "p11")
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(state).count, 3_500)
        XCTAssertEqual(RingActivity.destination(for: "x / y?")?.host, "rings")
        let url = try XCTUnwrap(RingActivity.destination(for: "x / y?"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "x / y?")
    }

    func testLastReadingBelongsToOnePairing() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = ReadingCache(url: root.appending(path: "last-reading.json"))
        let usage = sample([provider("a", fraction: 0.4)])
        try cache.write(usage, deviceID: "paired")
        XCTAssertNil(cache.read(deviceID: "different"))
        XCTAssertEqual(cache.read(deviceID: "paired")?.providers.first?.id, "a")
        cache.clear()
        XCTAssertNil(cache.read(deviceID: "paired"))
    }

    func testPairingKeychainCanSaveReadUpdateAndRemove() throws {
        let account = "test-" + UUID().uuidString
        defer { try? PhoneConnection.remove(account: account) }
        let first = PhoneConnection(hosts: ["192.168.1.4"], port: 8788, name: "Mac",
                                    deviceID: "first", secret: Data(repeating: 0, count: 32))
        try first.save(account: account)
        XCTAssertEqual(PhoneConnection.load(account: account)?.deviceID, "first")
        XCTAssertEqual(PhoneConnection.load(account: account)?.secret, first.secret)
        let second = PhoneConnection(hosts: first.hosts, port: first.port, name: first.name,
                                     deviceID: "second", secret: Data(repeating: 1, count: 32))
        try second.save(account: account)
        XCTAssertEqual(PhoneConnection.load(account: account)?.secret, second.secret)
        try PhoneConnection.remove(account: account)
        XCTAssertNil(PhoneConnection.load(account: account))
    }

    func testOnlyCanonicalPrivatePairingHostsAreAccepted() throws {
        let code = "00112233445566778899aabbccddeeff"
        let prefix = "codenotch://pair?v=3&p=8788&c=\(code)&h="
        let parsed = try PhonePairingLink(prefix + "192.168.1.4,8.8.8.8,10.0.0.9")
        XCTAssertEqual(parsed.hosts, ["192.168.1.4", "10.0.0.9"])
        XCTAssertThrowsError(try PhonePairingLink(prefix + "192.168.01.4"))
        XCTAssertThrowsError(try PhonePairingLink(prefix + "example.org"))
        XCTAssertThrowsError(try PhonePairingLink(prefix + "192.168.1.4&p=80"))
    }

    func testPairThenReadAndForceRefreshOverV3() async throws {
        let code = "00112233445566778899aabbccddeeff"
        let link = try PhonePairingLink("codenotch://pair?v=3&h=192.168.1.4&p=8788&c=\(code)")
        let fixture = sample([provider("codex", fraction: 0.22)])
        let pairKeys = try PhoneLinkCrypto.pairingKeys(code: code)
        let payload = try JSONEncoder().encode(fixture)
        let requests = RequestLog()
        let client = StubURLProtocol.client { request in
            let path = try XCTUnwrap(request.url?.path)
            let method = try XCTUnwrap(request.httpMethod)
            let ts = try XCTUnwrap(request.value(forHTTPHeaderField: "X-CN-Timestamp"))
            let nonce = try XCTUnwrap(request.value(forHTTPHeaderField: "X-CN-Nonce"))
            let id = try XCTUnwrap(request.value(forHTTPHeaderField: "X-CN-Device"))
            requests.append(path)
            let body = try Self.body(of: request)

            if path == "/api/v3/pair" {
                XCTAssertEqual(method, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-CN-Signature"),
                               PhoneLinkCrypto.signatureHex(key: pairKeys.signature, ts: ts, nonce: nonce,
                                                            method: method, uri: path, bodyAsSent: body))
                let decoded = try PhoneLinkCrypto.open(body, key: pairKeys.encryption,
                    aad: PhoneLinkCrypto.pairingRequestAAD(ts: ts, nonce: nonce, deviceId: id))
                let pair = try XCTUnwrap(JSONSerialization.jsonObject(with: decoded) as? [String: String])
                XCTAssertEqual(pair["deviceId"], id)
                XCTAssertEqual(pair["platform"], "ios")
                let response = try JSONSerialization.data(withJSONObject:
                    ["paired": true, "api": 3, "server": "Mac", "deviceId": id])
                return try PhoneLinkCrypto.seal(response, key: pairKeys.encryption,
                    aad: PhoneLinkCrypto.pairingResponseAAD(ts: ts, nonce: nonce, deviceId: id, status: 200))
            }

            XCTAssertEqual(method, path == "/api/v3/refresh" ? "POST" : "GET")
            XCTAssertTrue(body.isEmpty)
            let keys = PhoneLinkCrypto.deviceKeys(secret: try PhoneLinkCrypto.deviceSecret(code: code, deviceId: id))
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-CN-Signature"),
                           PhoneLinkCrypto.signatureHex(key: keys.signature, ts: ts, nonce: nonce,
                                                        method: method, uri: path, bodyAsSent: body))
            return try PhoneLinkCrypto.seal(payload, key: keys.encryption,
                aad: PhoneLinkCrypto.responseAAD(ts: ts, nonce: nonce, method: method,
                                                path: path, deviceId: id, status: 200))
        }
        defer { StubURLProtocol.handler = nil }
        let connection = try await client.pair(link, deviceName: "Test iPhone")
        let cached = try await client.snapshot(connection)
        let refreshed = try await client.snapshot(connection, refreshProviders: true)
        XCTAssertEqual(cached.providers.first?.id, "codex")
        XCTAssertEqual(refreshed.providers.first?.headline?.usedFraction, 0.22)
        XCTAssertEqual(requests.paths, ["/api/v3/pair", "/api/v3/snapshot", "/api/v3/refresh"])
    }

    func testRejectsUnauthenticatedSnapshotContent() async throws {
        let client = StubURLProtocol.client { _ in Data("not an encrypted response".utf8) }
        defer { StubURLProtocol.handler = nil }
        let connection = PhoneConnection(hosts: ["192.168.1.4"], port: 8788, name: "Mac",
                                         deviceID: "0123456789abcdef", secret: Data(repeating: 0, count: 32))
        do {
            _ = try await client.snapshot(connection)
            XCTFail("Accepted an unauthenticated snapshot")
        } catch PhoneLinkClient.Failure.invalidResponse {
            // Expected.
        }
    }

    private static func body(of request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 1024)
        var data = Data()
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw URLError(.cannotDecodeRawData) }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    private func provider(_ id: String, fraction: Double, status: String = "ok",
                          name: String? = nil) -> UsageSnapshot.Provider {
        .init(id: id, displayName: name ?? id, fidelity: "official", status: .init(kind: status),
              windows: [.init(id: "session", label: "Session", usedFraction: fraction)],
              headlineId: "session", block: nil, account: nil)
    }

    private func sample(_ providers: [UsageSnapshot.Provider],
                        settings: PhoneLinkRingSettings? = nil) -> UsageSnapshot {
        .init(server: .init(name: "Mac", version: "1", generatedAt: Date.now.ISO8601Format(), demo: false),
              providers: providers, sessions: [], ringSettings: settings)
    }
}

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    var paths: [String] { lock.withLock { values } }
    func append(_ path: String) { lock.withLock { values.append(path) } }
}

private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> Data)?

    static func client(handler: @escaping (URLRequest) throws -> Data) -> PhoneLinkClient {
        self.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return PhoneLinkClient(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let handler = try XCTUnwrap(Self.handler)
            let body = try handler(request)
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                        headerFields: ["Content-Type": "application/codenotch-v3"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
