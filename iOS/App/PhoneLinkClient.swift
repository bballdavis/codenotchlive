import CryptoKit
import Foundation
import os
import Security

struct PhoneConnection: Codable {
    let hosts: [String]
    let port: Int
    let name: String
    let deviceID: String
    let secret: Data
    var relayOrigin: URL? = nil
    var relaySourceID: String? = nil

    var cacheID: String {
        relaySourceID.map { "\(deviceID)/\($0)" } ?? deviceID
    }

    private static func keychainQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.bballdavis.codenotchlive.phone-link",
         kSecAttrAccount as String: account]
    }

    static func load(account: String = "mac") -> Self? {
        var query = keychainQuery(account: account)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func remove(account: String = "mac") throws {
        let status = SecItemDelete(keychainQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw PhoneLinkClient.Failure.keychain(status)
        }
    }

    func save(account: String = "mac") throws {
        let data = try JSONEncoder().encode(self)
        let update = [kSecValueData as String: data]
        let query = Self.keychainQuery(account: account)
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw PhoneLinkClient.Failure.keychain(status) }
        var newItem = query
        newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        newItem[kSecValueData as String] = data
        let addStatus = SecItemAdd(newItem as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw PhoneLinkClient.Failure.keychain(addStatus) }
    }

}

struct PhonePairingLink {
    let hosts: [String]
    let port: Int
    let code: String
    let name: String

    init(_ input: String) throws {
        guard let parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "codenotch", parts.host == "pair" else {
            throw PhoneLinkClient.Failure.pairingLink
        }
        let items = parts.queryItems ?? []
        guard Set(items.map(\.name)).count == items.count else { throw PhoneLinkClient.Failure.pairingLink }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let addresses = (value("h") ?? "").split(separator: ",").map(String.init).filter(Self.isPrivateAddress)
        guard value("v") == "3", !addresses.isEmpty,
              let port = value("p").flatMap(Int.init), (1...65535).contains(port),
              let code = value("c"), Data(hexString: code)?.count == 16 else {
            throw PhoneLinkClient.Failure.pairingLink
        }
        self.hosts = Array(addresses.prefix(4))
        self.port = port
        self.code = code
        self.name = value("n") ?? "Computer"
    }

    private static func isPrivateAddress(_ address: String) -> Bool {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4,
              zip(parts, octets).allSatisfy({ $0.0 == String($0.1) }) else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (172, 16...31), (192, 168), (169, 254): return true
        default: return false
        }
    }
}

final class PhoneLinkClient: NSObject, URLSessionTaskDelegate {
    enum Failure: LocalizedError {
        case pairingLink, unavailable, pairingRejected, snapshotRejected, invalidResponse
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .pairingLink: return "Use a current Phone Link QR code or link from Codenotch on your computer."
            case .keychain(let status): return "Couldn’t access secure pairing storage on this iPhone (Keychain error \(status))."
            case .unavailable: return "Couldn’t reach the computer. Check that Phone Link is on and the computer is reachable."
            case .pairingRejected: return "The computer declined the pairing. Open a fresh QR code and try again."
            case .snapshotRejected: return "The computer declined the request. Check Phone Link on the computer or pair again."
            case .invalidResponse: return "The computer's response could not be verified."
            }
        }
    }

    private let session: URLSession
    /// The address each pairing last answered on, tried first: a wait would
    /// otherwise sit out its 28 seconds on an address that never answers
    /// before reaching the one that does.
    private let answered = OSAllocatedUnfairLock(initialState: [String: String]())

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForRequest = 7
        configuration.timeoutIntervalForResource = 32
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration)
    }

    private struct PairRequest: Encodable {
        let deviceId: String
        let name: String
        let platform = "ios"
    }

    private struct PairResponse: Decodable {
        let paired: Bool
        let server: String
        let api: Int
        let deviceId: String
    }

    func pair(_ link: PhonePairingLink, deviceName: String) async throws -> PhoneConnection {
        let deviceID = try PhoneLinkCrypto.randomBytes(count: 16).hexString
        let keys = try PhoneLinkCrypto.pairingKeys(code: link.code)
        let body = try JSONEncoder().encode(PairRequest(deviceId: deviceID, name: deviceName))
        let response = try await fetch(hosts: link.hosts, port: link.port,
                                       deviceID: deviceID, signature: keys.signature,
                                       encryption: keys.encryption, path: "/api/v3/pair",
                                       method: "POST", body: body, pairing: true)
        let result = try JSONDecoder().decode(PairResponse.self, from: response)
        guard result.paired, result.api == 3, result.deviceId == deviceID else { throw Failure.invalidResponse }
        let secret = try PhoneLinkCrypto.deviceSecret(code: link.code, deviceId: deviceID)
        return PhoneConnection(hosts: link.hosts, port: link.port, name: result.server,
                               deviceID: deviceID, secret: secret)
    }

    func snapshot(_ connection: PhoneConnection, refreshProviders: Bool = false) async throws -> UsageSnapshot {
        let keys = PhoneLinkCrypto.deviceKeys(secret: connection.secret)
        let response = try await fetch(hosts: connection.hosts, port: connection.port,
                                       deviceID: connection.deviceID, signature: keys.signature,
                                       encryption: keys.encryption,
                                       path: refreshProviders ? "/api/v3/refresh" : "/api/v3/snapshot",
                                       method: refreshProviders ? "POST" : "GET", body: nil, pairing: false,
                                       timeout: refreshProviders ? 28 : 7)
        do {
            return try JSONDecoder().decode(UsageSnapshot.self, from: response)
        } catch {
            throw Failure.invalidResponse
        }
    }

    /// The Mac's snapshot once it differs from `revision`, or its current one
    /// after about 20 seconds. An older Codenotch answers at once, without one.
    func next(_ connection: PhoneConnection, after revision: String) async throws -> UsageSnapshot {
        let keys = PhoneLinkCrypto.deviceKeys(secret: connection.secret)
        let response = try await fetch(hosts: connection.hosts, port: connection.port,
                                       deviceID: connection.deviceID, signature: keys.signature,
                                       encryption: keys.encryption, path: "/api/v3/snapshot",
                                       query: "after=\(revision)", method: "GET", body: nil, pairing: false,
                                       timeout: 28)
        do {
            return try JSONDecoder().decode(UsageSnapshot.self, from: response)
        } catch {
            throw Failure.invalidResponse
        }
    }

    /// `query` is signed with the path; the response is bound to the path alone.
    private func fetch(hosts: [String], port: Int, deviceID: String,
                       signature: CryptoKit.SymmetricKey, encryption: CryptoKit.SymmetricKey,
                       path: String, query: String? = nil, method: String, body: Data?, pairing: Bool,
                       timeout: TimeInterval = 7) async throws -> Data {
        let uri = query.map { "\(path)?\($0)" } ?? path
        var hosts = hosts
        if let last = answered.withLock({ $0[deviceID] }), let index = hosts.firstIndex(of: last), index > 0 {
            hosts.insert(hosts.remove(at: index), at: 0)
        }
        for host in hosts {
            let timestamp = String(Int(Date().timeIntervalSince1970))
            let nonce = try PhoneLinkCrypto.randomBytes(count: 16).hexString
            var components = URLComponents()
            components.scheme = "http"
            components.host = host
            components.port = port
            components.path = path
            components.percentEncodedQuery = query
            guard let url = components.url else { continue }
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = method
            let envelope: Data
            if let body {
                let aad = PhoneLinkCrypto.pairingRequestAAD(ts: timestamp, nonce: nonce, deviceId: deviceID)
                envelope = try PhoneLinkCrypto.seal(body, key: encryption, aad: aad)
                request.httpBody = envelope
                request.setValue("application/codenotch-v3", forHTTPHeaderField: "Content-Type")
            } else {
                envelope = Data()
            }
            request.setValue(deviceID, forHTTPHeaderField: "X-CN-Device")
            request.setValue(timestamp, forHTTPHeaderField: "X-CN-Timestamp")
            request.setValue(nonce, forHTTPHeaderField: "X-CN-Nonce")
            request.setValue(PhoneLinkCrypto.signatureHex(key: signature, ts: timestamp,
                                                         nonce: nonce, method: method, uri: uri,
                                                         bodyAsSent: envelope), forHTTPHeaderField: "X-CN-Signature")

            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request, delegate: self)
            } catch {
                try Task.checkCancellation()
                if method == "POST", (error as? URLError)?.code != .cannotConnectToHost {
                    throw Failure.unavailable
                }
                continue
            }
            guard let http = result.1 as? HTTPURLResponse else { throw Failure.invalidResponse }
            guard http.statusCode == 200 else {
                throw pairing ? Failure.pairingRejected : Failure.snapshotRejected
            }
            let aad = pairing
                ? PhoneLinkCrypto.pairingResponseAAD(ts: timestamp, nonce: nonce, deviceId: deviceID, status: http.statusCode)
                : PhoneLinkCrypto.responseAAD(ts: timestamp, nonce: nonce, method: method, path: path,
                                              deviceId: deviceID, status: http.statusCode)
            let opened: Data
            do {
                opened = try PhoneLinkCrypto.open(result.0, key: encryption, aad: aad)
            } catch {
                throw Failure.invalidResponse
            }
            answered.withLock { $0[deviceID] = host }
            return opened
        }
        throw Failure.unavailable
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
