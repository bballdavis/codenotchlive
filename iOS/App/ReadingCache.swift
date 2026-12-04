import Foundation

/// Last verified quota reading for the current pairing. Credentials live separately in Keychain.
struct ReadingCache {
    private struct Entry: Codable {
        let deviceID: String
        let snapshot: UsageSnapshot
    }

    let url: URL

    static let app = ReadingCache(url: .applicationSupportDirectory
        .appending(path: "CodeNotchLive/last-reading.json"))

    func read(deviceID: String) -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.deviceID == deviceID else { return nil }
        return entry.snapshot
    }

    func write(_ snapshot: UsageSnapshot, deviceID: String) throws {
        let data = try JSONEncoder().encode(Entry(deviceID: deviceID, snapshot: snapshot))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var directory = url.deletingLastPathComponent()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
