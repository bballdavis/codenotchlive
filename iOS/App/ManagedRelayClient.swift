import CryptoKit
import DeviceCheck
import Foundation

struct RelayInvite {
    let origin: URL
    let code: String

    init(_ raw: String) throws {
        guard let parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "codenotchlive", parts.host == "relay-pair",
              parts.path.isEmpty, parts.user == nil, parts.password == nil, parts.port == nil,
              parts.fragment == nil, let items = parts.queryItems,
              items.count == 2,
              let endpoint = items.first(where: { $0.name == "url" })?.value,
              let code = items.first(where: { $0.name == "code" })?.value,
              code.utf8.count == 43, code.utf8.allSatisfy(Self.isBase64URL),
              var origin = URLComponents(string: endpoint),
              let host = origin.host, !host.isEmpty,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              origin.path.isEmpty || origin.path == "/" else { throw ManagedRelayClient.Failure.invite }
        if origin.scheme != "https" {
            #if DEBUG
            guard origin.scheme == "http", Self.isLocal(host) else { throw ManagedRelayClient.Failure.invite }
            #else
            throw ManagedRelayClient.Failure.invite
            #endif
        }
        origin.path = ""
        guard let url = origin.url else { throw ManagedRelayClient.Failure.invite }
        self.origin = url
        self.code = code
    }

    private static func isBase64URL(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) ||
        (48...57).contains(byte) || byte == 45 || byte == 95
    }

    #if DEBUG
    private static func isLocal(_ host: String) -> Bool {
        let raw = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = raw.compactMap { UInt8($0) }
        guard raw.count == 4, parts.count == 4,
              zip(raw, parts).allSatisfy({ $0.0 == String($0.1) }) else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (172, 16...31), (192, 168): return true
        default: return false
        }
    }
    #endif
}

struct RelaySource: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
}

struct RelaySources: Decodable {
    let sources: [RelaySource]
    let selectedId: String
    /// Whether the relay pushes Live Activity updates. Older relays leave it out.
    var push: Bool?
}

/// Where the relay pushes this phone's Live Activity, the key it seals the
/// rings with, and the island settings it can't know otherwise.
struct ActivityRegistration: Encodable, Equatable {
    let token: String
    let environment: String
    let key: Data
    let islandTrailing: String
    let pinnedId: String?
    let background: String
    let startedAt: Int

    /// The APNs environment this build's tokens belong to. Builds run from
    /// Xcode use the sandbox; the relay corrects a mismatch on its own.
    static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }
}

final class ManagedRelayClient: NSObject, URLSessionTaskDelegate {
    enum Failure: LocalizedError, UnderlyingErrorCarrying {
        case invite, unavailable, expiredInvite, unauthorized, noMac, macDeclined, invalidResponse, busy
        /// Enrollment came back 403: the relay refused the attestation, and its
        /// log says why and the code is spent, or a proxy in front refused it.
        case attestation
        /// App Attest failed on this phone, so the relay never saw the code:
        /// why, in words, and the error App Attest threw, for the details.
        case attestationOnPhone(reason: String, underlying: NSError?)
        case unsupported

        var errorDescription: String? {
            switch self {
            case .invite: return "Use a current pairing link from the relay dashboard."
            case .unavailable: return "Couldn’t reach the relay or the computer behind it."
            case .expiredInvite: return "The relay code expired or has already been used. Create a fresh code."
            case .unauthorized: return "The relay rejected this iPhone. Check its access in the relay dashboard."
            case .noMac: return "Choose a computer that is linked to this relay."
            case .macDeclined: return "The computer declined the relay. Check Phone settings in Codenotch on it, or link it again in the relay dashboard."
            case .invalidResponse: return "The relay returned an unexpected response."
            case .busy: return "The relay is busy. Try again shortly."
            case .attestation: return "The relay, or something in front of it, refused to pair this iPhone. Create a fresh code and try again. The details say which one refused."
            case .attestationOnPhone(let reason, _):
                return "This iPhone couldn’t verify CodeNotchLive for internet pairing. \(reason) "
                    + "The relay never saw the code, so it still works until it expires."
            case .unsupported: return "The relay doesn’t know this request. Update the relay."
            }
        }

        var underlyingError: Error? {
            if case .attestationOnPhone(_, let underlying) = self { return underlying }
            return nil
        }

        var isUnsupported: Bool {
            if case .unsupported = self { return true }
            return false
        }
    }

    /// A status the relay answered with, as the failure it means, with the
    /// reply itself for the details. They show who answered: the relay, or
    /// Cloudflare, Traefik or CrowdSec in front of it, which can refuse a
    /// request the relay never sees.
    struct Refusal: LocalizedError, UnderlyingErrorCarrying, ReportDescribing {
        let failure: Failure
        let reply: Reply

        var errorDescription: String? { failure.errorDescription }
        var underlyingError: Error? { reply }
        var reportDescription: String { ErrorReport.describe(failure) }
    }

    /// What came back: the status, the headers that say who sent it, and the
    /// start of the body, an HTML page as its title.
    struct Reply: Error, ReportDescribing {
        let status: Int
        let headers: [(name: String, value: String)]
        let body: String

        static let shownHeaders = ["Server", "CF-Ray", "CF-Mitigated", "Content-Type"]

        init(status: Int, headers: [(name: String, value: String)], body: Data) {
            self.status = status
            self.headers = headers
            self.body = Self.summary(of: body)
        }

        init(_ response: HTTPURLResponse, body: Data) {
            self.init(status: response.statusCode,
                      headers: Self.shownHeaders.compactMap { name in
                          response.value(forHTTPHeaderField: name).map { (name, $0) }
                      },
                      body: body)
        }

        var reportDescription: String {
            var parts = ["HTTP \(status)"] + headers.map { "\($0.name): \($0.value)" }
            parts.append(body.isEmpty ? "empty body" : "body: \(body)")
            return parts.joined(separator: ", ")
        }

        private static func summary(of data: Data) -> String {
            let text = String(decoding: data.prefix(4096), as: UTF8.self)
            if let start = text.range(of: "<title>", options: .caseInsensitive),
               let end = text.range(of: "</title>", options: .caseInsensitive, range: start.upperBound..<text.endIndex) {
                return "page titled \"" + text[start.upperBound..<end.lowerBound]
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ") + "\""
            }
            let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return words.count > 160 ? String(words.prefix(160)) + "…" : words
        }
    }

    private struct Enrollment: Encodable {
        let code: String
        let name: String
        let publicKey: Data
        let attestationKeyId: String?
        let attestation: Data?
    }

    private struct Enrolled: Decodable { let id: String }
    private struct Selection: Encodable { let id: String }

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 34
        self.session = URLSession(configuration: configuration)
    }

    func pair(_ invite: RelayInvite, deviceName: String) async throws -> PhoneConnection {
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation
        var keyID: String?
        var proof: Data?
        if invite.origin.scheme == "https" {
            let service = DCAppAttestService.shared
            guard service.isSupported else { throw Self.attestationFailure(nil) }
            let message = "codenotchlive/attest/v1\n\(invite.code)\n\(publicKey.base64EncodedString())"
            do {
                let id = try await service.generateKey()
                proof = try await service.attestKey(id, clientDataHash: Data(SHA256.hash(data: Data(message.utf8))))
                keyID = id
            } catch {
                try Task.checkCancellation()
                throw Self.attestationFailure(error)
            }
        }
        let body = try JSONEncoder().encode(Enrollment(code: invite.code, name: deviceName, publicKey: publicKey,
                                                       attestationKeyId: keyID, attestation: proof))
        let request = makeRequest(invite.origin, path: "enroll", method: "POST", body: body)
        let data = try await send(request, expected: 201, enrollment: true)
        let result = try JSONDecoder().decode(Enrolled.self, from: data)
        guard result.id.utf8.count == 22 else { throw Failure.invalidResponse }
        return PhoneConnection(hosts: [], port: 0, name: invite.origin.host ?? "Relay",
                               deviceID: result.id, secret: key.rawRepresentation, relayOrigin: invite.origin)
    }

    /// Why App Attest failed here, from the error it threw, or nil where it
    /// isn't supported at all.
    static func attestationFailure(_ error: Error?) -> Failure {
        guard let error else {
            #if targetEnvironment(simulator)
            return .attestationOnPhone(reason: "The Simulator has no App Attest, so pair from an iPhone.",
                                       underlying: nil)
            #else
            return .attestationOnPhone(reason: "App Attest isn’t available on this device.", underlying: nil)
            #endif
        }
        guard let attest = error as? DCError else {
            return .attestationOnPhone(reason: "App Attest failed.", underlying: error as NSError)
        }
        let reason = switch attest.code {
        case .serverUnavailable: "Apple’s App Attest server couldn’t be reached. Check the connection and try again."
        case .featureUnsupported: "App Attest isn’t available on this device."
        case .invalidKey: "Apple turned down the new App Attest key. Try again."
        case .invalidInput: "Apple turned down the App Attest request."
        case .unknownSystemFailure: "App Attest hit a system error. Try again, or restart the iPhone."
        @unknown default: "App Attest failed."
        }
        return .attestationOnPhone(reason: reason, underlying: error as NSError)
    }

    func sources(_ connection: PhoneConnection) async throws -> RelaySources {
        let request = try signed(connection, path: "sources")
        return try JSONDecoder().decode(RelaySources.self, from: await send(request))
    }

    func choose(_ source: RelaySource, connection: PhoneConnection) async throws {
        let body = try JSONEncoder().encode(Selection(id: source.id))
        let request = try signed(connection, path: "source", method: "PUT", body: body)
        _ = try await send(request, expected: 204)
    }

    /// Registers the running Live Activity. Returns whether the relay pushes.
    func registerActivity(_ registration: ActivityRegistration, connection: PhoneConnection) async throws -> Bool {
        struct Registered: Decodable { let push: Bool }
        let request = try signed(connection, path: "activity", method: "PUT",
                                 body: JSONEncoder().encode(registration))
        return try JSONDecoder().decode(Registered.self, from: await send(request)).push
    }

    /// Forgets this phone's Live Activity. With a token, only that activity's
    /// registration goes, so a late request can't drop a newer activity.
    func unregisterActivity(_ connection: PhoneConnection, token: String? = nil) async throws {
        let body = try token.map { try JSONEncoder().encode(["token": $0]) }
        _ = try await send(signed(connection, path: "activity", method: "DELETE", body: body), expected: 204)
    }

    func snapshot(_ connection: PhoneConnection, refreshProviders: Bool) async throws -> UsageSnapshot {
        let request = try signed(connection, path: refreshProviders ? "refresh" : "snapshot",
                                 method: refreshProviders ? "POST" : "GET")
        return try JSONDecoder().decode(UsageSnapshot.self, from: await send(request))
    }

    /// The Mac's snapshot once it differs from `revision`, or its current one
    /// after about 20 seconds. Throws `unsupported` from a relay without it.
    func next(_ connection: PhoneConnection, after revision: String) async throws -> UsageSnapshot {
        let request = try signed(connection, path: "wait", method: "POST",
                                 body: JSONEncoder().encode(["after": revision]))
        return try JSONDecoder().decode(UsageSnapshot.self, from: await send(request))
    }

    private func makeRequest(_ origin: URL, path: String, method: String, body: Data?) -> URLRequest {
        var request = URLRequest(url: origin.appending(path: "v1/device/\(path)"), timeoutInterval: 31)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func signed(_ connection: PhoneConnection, path: String, method: String = "GET",
                        body: Data? = nil) throws -> URLRequest {
        guard let origin = connection.relayOrigin else { throw Failure.invalidResponse }
        var request = makeRequest(origin, path: path, method: method, body: body)
        let timestamp = String(Int(Date.now.timeIntervalSince1970))
        let nonce = try PhoneLinkCrypto.randomBytes(count: 16).hexString
        let digest = Data(SHA256.hash(data: body ?? Data())).hexString
        let message = ["codenotchlive/device/v1", connection.deviceID, method,
                       "/v1/device/\(path)", timestamp, nonce, digest].joined(separator: "\n")
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: connection.secret)
        let signature = try key.signature(for: Data(message.utf8)).base64EncodedString()
        request.setValue(connection.deviceID, forHTTPHeaderField: "X-Relay-Device")
        request.setValue(timestamp, forHTTPHeaderField: "X-Relay-Timestamp")
        request.setValue(nonce, forHTTPHeaderField: "X-Relay-Nonce")
        request.setValue(signature, forHTTPHeaderField: "X-Relay-Signature")
        return request
    }

    private func send(_ request: URLRequest, expected: Int = 200, enrollment: Bool = false) async throws -> Data {
        let result: (Data, URLResponse)
        do { result = try await session.data(for: request, delegate: self) }
        catch {
            try Task.checkCancellation()
            throw Failure.unavailable
        }
        guard let response = result.1 as? HTTPURLResponse else { throw Failure.invalidResponse }
        if response.statusCode == expected { return result.0 }
        throw Refusal(failure: Self.failure(status: response.statusCode, enrollment: enrollment),
                      reply: Reply(response, body: result.0))
    }

    /// What a status other than the one expected means.
    static func failure(status: Int, enrollment: Bool) -> Failure {
        switch status {
        case 401: enrollment ? .expiredInvite : .unauthorized
        case 403 where enrollment: .attestation
        case 404, 405: .unsupported
        case 409: .noMac
        case 424: .macDeclined
        case 429: .busy
        case 502, 503, 504: .unavailable
        default: .invalidResponse
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
