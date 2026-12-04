import Foundation
import XCTest
@testable import CodeNotchLive

final class CompanionTests: XCTestCase {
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

    func testDashboardFitsDetailCardsAndKeepsSelectionWithinVisibleRange() {
        XCTAssertEqual(UsageDashboardLayout.detailColumns(width: 402, count: 6, accessibilitySize: false).count, 1)
        let unfolded = UsageDashboardLayout.detailColumns(width: 669, count: 6, accessibilitySize: false)
        XCTAssertEqual(unfolded.count, 2)
        XCTAssertEqual(unfolded.width, 308.5)
        XCTAssertEqual(UsageDashboardLayout.detailColumns(width: 669, count: 6, accessibilitySize: true).count, 1)
        XCTAssertEqual(UsageDashboardLayout.visibleRange(count: 6, capacity: 2, selected: 5), 4..<6)
        XCTAssertEqual(UsageDashboardLayout.visibleRange(count: 6, capacity: 3, selected: 4), 2..<5)
        XCTAssertEqual(UsageDashboardLayout.visibleRange(count: 0, capacity: 3, selected: 0), 0..<0)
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
