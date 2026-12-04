import CryptoKit
import Foundation
import Security

/// Opens the Live Activity updates a managed relay pushes while the phone is
/// locked. The relay seals the rings with a key this phone gave it, so APNs
/// carries only ciphertext. The widget opens them as it decodes its content,
/// then builds the activity from the snapshot exactly as the app would.
///
/// Sealed form, written by `relay/managed/seal.go`:
/// `0x01 || nonce(12) || AES-256-GCM(uint16 length || raw DEFLATE || zero padding) || tag`
enum ActivitySeal {
    /// The plaintext inside a sealed push: the snapshot, trimmed to what the
    /// Live Activity draws, and the island settings the phone registered.
    struct Payload: Decodable {
        let v: Int
        let snapshot: UsageSnapshot
        let islandTrailing: String
        let pinnedId: String?
        let background: String

        var state: RingActivity.ContentState {
            snapshot.activityContent(islandTrailing: IslandTrailing(rawValue: islandTrailing) ?? .secondRing,
                                     pinnedID: pinnedId,
                                     background: LiveBackground(rawValue: background) ?? .backdrop)
        }
    }

    enum Failure: Error {
        case noKey, unsupported, malformed
    }

    private static let associatedData = Data("codenotchlive/activity/v1".utf8)

    /// Where the key comes from. Tests supply their own.
    static var keyProvider: () -> SymmetricKey? = { ActivityKey.load() }

    static func open(_ sealed: Data) throws -> Payload {
        guard let key = keyProvider() else { throw Failure.noKey }
        return try open(sealed, key: key)
    }

    static func open(_ sealed: Data, key: SymmetricKey) throws -> Payload {
        let sealed = Data(sealed)
        guard sealed.count > 1 + 12 + 16, sealed[0] == 1 else { throw Failure.unsupported }
        let box = try AES.GCM.SealedBox(combined: sealed.dropFirst())
        let inner = Data(try AES.GCM.open(box, using: key, authenticating: associatedData))
        guard inner.count >= 2 else { throw Failure.malformed }
        let length = Int(inner[0]) << 8 | Int(inner[1])
        guard length > 0, length <= inner.count - 2 else { throw Failure.malformed }
        // Raw DEFLATE, as Go's compress/flate writes it.
        let json = try (inner.subdata(in: 2..<(2 + length)) as NSData).decompressed(using: .zlib) as Data
        let payload = try JSONDecoder().decode(Payload.self, from: json)
        guard payload.v == 1 else { throw Failure.unsupported }
        return payload
    }
}

/// The key a relay seals this phone's Live Activity with. One per relay
/// pairing, kept in a Keychain group the widget shares, and readable once the
/// phone has been unlocked after starting up, so a locked phone can show pushes.
enum ActivityKey {
    private static let service = "com.bballdavis.codenotchlive.activity-key"
    private static let account = "relay"

    /// The shared Keychain group, from the app's Info.plist. The widget reads
    /// without naming a group, which searches every group it belongs to.
    private static var accessGroup: String? {
        (Bundle.main.object(forInfoDictionaryKey: "CodeNotchKeychainGroup") as? String)
            .flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 }
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> SymmetricKey? {
        var query = query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    /// The current key, made on first use.
    static func loadOrCreate() throws -> SymmetricKey {
        if let key = load() { return key }
        let key = SymmetricKey(size: .bits256)
        var item = query
        if let accessGroup { item[kSecAttrAccessGroup as String] = accessGroup }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        return key
    }

    /// Forgets the key, so the next relay pairing starts with a new one.
    static func remove() {
        SecItemDelete(query as CFDictionary)
    }

    enum Failure: LocalizedError {
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .keychain(let status): return "Couldn’t store the Live Activity key (\(status))."
            }
        }
    }
}
