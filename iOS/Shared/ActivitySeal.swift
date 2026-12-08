import CryptoKit
import Foundation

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
                                     background: LiveBackground(rawValue: background) ?? .backdrop,
                                     size: LiveSize.stored)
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

#if DEBUG
/// Debug builds only: a line for each sealed update a process decodes, in
/// Library/Caches/push-trace.log of that process's container, where
/// `devicectl device copy from` can read it.
enum PushTrace {
    static func note(_ line: String) {
        guard let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let url = directory.appending(path: "push-trace.log")
        let entry = Data("\(Date.now.ISO8601Format()) \(Bundle.main.bundleIdentifier ?? "?") \(line)\n".utf8)
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? entry.write(to: url)
            return
        }
        defer { try? handle.close() }
        if let end = try? handle.seekToEnd(), end < 200_000 { try? handle.write(contentsOf: entry) }
    }
}
#endif

/// The App Group the app shares with its widget, named by the target's
/// Info.plist.
enum AppGroup {
    static var identifier: String? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "CodeNotchAppGroup") as? String,
              !group.isEmpty, !group.contains("$(") else { return nil }
        return group
    }

    /// The group's defaults, for settings the widget reads as it draws; the
    /// app's own where a build has no group.
    static var defaults: UserDefaults {
        identifier.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}

/// The key a relay seals this phone's Live Activity with: one per relay
/// pairing, in a file in the App Group the app shares with its widget. The
/// widget that draws a Live Activity runs without the Keychain (every SecItem
/// call answers errSecNotAvailable), but it can read the group's container.
/// The file stays readable once the phone has been unlocked after starting up,
/// so a locked phone can show pushes, and it isn't backed up.
enum ActivityKey {
    /// The key's file, in the App Group named by the target's Info.plist.
    private static var url: URL? {
        guard let group = AppGroup.identifier,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return container.appending(path: "Library/Application Support/CodeNotchLive/activity-key")
    }

    static func load() -> SymmetricKey? {
        guard let url, let data = try? Data(contentsOf: url), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    /// The current key, made on first use.
    static func loadOrCreate() throws -> SymmetricKey {
        if let key = load() { return key }
        guard var url else { throw Failure.noGroup }
        let key = SymmetricKey(size: .bits256)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try key.withUnsafeBytes { Data($0) }
            .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return key
    }

    /// Forgets the key, so the next relay pairing starts with a new one.
    static func remove() {
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    #if DEBUG
    /// Whether the key is there, for `PushTrace`.
    static func status() -> String {
        guard let url else { return "no App Group" }
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? "present" : "missing"
    }
    #endif

    enum Failure: LocalizedError {
        case noGroup

        var errorDescription: String? {
            switch self {
            case .noGroup: return "Couldn’t store the Live Activity key: the app has no shared container."
            }
        }
    }
}
