import ActivityKit
import Foundation

typealias UsageSnapshot = PhoneLinkSnapshot

extension PhoneLinkSnapshot.ServerInfo {
    var readingDate: Date {
        (try? Date.ISO8601FormatStyle().parse(generatedAt)) ?? .distantPast
    }
}

// The companion's own conformances, kept here rather than in the Mac's
// PhoneLinkSnapshot.swift so upstream edits to that file merge cleanly.
// See UPSTREAM-SYNC.md.
extension PhoneLinkSnapshot.Provider: Identifiable {}
extension PhoneLinkSnapshot.Window: Identifiable {}
extension PhoneLinkSnapshot.Session: Identifiable {}
extension PhoneLinkSnapshot.TokenHistory.Day: Identifiable {
    var id: String { date }
}

// Short forms for the demo readings and tests: the Mac's snapshot types make
// every field explicit, and these spare the call sites spelling out the nils.
extension PhoneLinkSnapshot.Status {
    init(kind: String) { self.init(kind: kind, since: nil, why: nil) }
}

extension PhoneLinkSnapshot.Window {
    init(id: String, label: String, usedFraction: Double?, resetsAt: String? = nil) {
        self.init(id: id, label: label, usedFraction: usedFraction, remaining: nil, used: nil, resetsAt: resetsAt)
    }
}

extension PhoneLinkSnapshot.ResetCredits {
    var nextExpiryDate: Date? { nextExpiry.flatMap { try? Date.ISO8601FormatStyle().parse($0) } }
    var checkedAtDate: Date? { checkedAt.flatMap { try? Date.ISO8601FormatStyle().parse($0) } }
}

extension PhoneLinkSnapshot.Window {
    var resetDate: Date? { resetsAt.flatMap { try? Date.ISO8601FormatStyle().parse($0) } }

    var fraction: Double? {
        guard let usedFraction, usedFraction.isFinite,
              (0...1_000_000).contains(usedFraction) else { return nil }
        return usedFraction
    }

    func percent(remaining: Bool) -> String? {
        ringLimit.percent(remaining: remaining)
    }

    fileprivate var ringLimit: RingReading.Limit {
        .init(label: String(label.prefix(48)), fraction: fraction, resetsAt: resetDate,
              bandOverride: bandOverride, pace: pace)
    }

    /// Where the pace tick sits on this window's ring, as the Mac drew it
    /// when it took the reading. Nil while the Mac doesn't show pace.
    var pace: Double? {
        guard let paceMarker, paceMarker.isFinite, (0...1).contains(paceMarker) else { return nil }
        return paceMarker
    }
}

extension PhoneLinkSnapshot.Provider {
    func window(_ id: String?) -> PhoneLinkSnapshot.Window? {
        windows.first { $0.id == id }
    }

    var headline: PhoneLinkSnapshot.Window? {
        window(headlineId) ?? (headlineId == nil ? windows.first : nil)
    }
    var weekly: PhoneLinkSnapshot.Window? { window(weeklyId) }
    var isStale: Bool { status.kind != "ok" }

    var compactWindow: PhoneLinkSnapshot.Window? {
        guard !isStale else { return nil }
        let limitWindows = [window(fiveHourId), window(compactWeeklyId ?? weeklyId)]
            .compactMap { $0 }
            .filter { $0.fraction != nil }
        return limitWindows.max { ($0.fraction ?? 0) < ($1.fraction ?? 0) } ?? headline
    }

    func ring(window: PhoneLinkSnapshot.Window?, weekly: PhoneLinkSnapshot.Window? = nil) -> RingReading {
        RingReading(id: id, name: displayName, glyph: glyph ?? "", window: window?.ringLimit,
                    weekly: weekly?.ringLimit, stale: isStale, blocked: block != nil,
                    weeklyExhausted: weeklyExhausted ?? false,
                    // A provider with no ring fraction (DeepSeek's balance) has
                    // only the Mac's own text to show.
                    reading: window != nil && window?.id == headline?.id ? headlineReading : nil)
    }
}

extension PhoneLinkSnapshot {
    var settings: PhoneLinkRingSettings { ringSettings ?? .init() }

    /// `pinnedID` is the provider the phone has pinned to the island's left;
    /// nil, or one with no reading, leaves it to the fullest ring.
    func activityContent(previousID: String? = nil,
                         islandTrailing: IslandTrailing = .secondRing,
                         pinnedID: String? = nil,
                         background: LiveBackground = .backdrop,
                         size: LiveSize = .compact) -> RingActivity.ContentState {
        let candidates = providers.compactMap { provider -> (Provider, Window, Double)? in
            guard let window = provider.compactWindow, let fraction = window.fraction else { return nil }
            return (provider, window, fraction)
        }
        var selected = candidates.max { $0.2 < $1.2 }
        if let pinned = candidates.first(where: { $0.0.id == pinnedID }) {
            selected = pinned
        } else if let best = selected,
           let previous = candidates.first(where: { $0.0.id == previousID && $0.2 == best.2 }) {
            selected = previous
        }
        // The runner-up, for the island's right side: the fullest of the rest.
        let runnerUp = islandTrailing == .secondRing
            ? candidates.filter { $0.0.id != selected?.0.id }.max { $0.2 < $1.2 } : nil
        var state = RingActivity.ContentState(rings: providers.prefix(5).map {
            $0.ring(window: $0.headline, weekly: $0.weekly).compactCopy
        }, compact: selected.map { $0.0.ring(window: $0.1).compactCopy },
           remainingCount: max(0, providers.count - 5), settings: settings, updatedAt: server.readingDate,
           secondary: runnerUp.map { $0.0.ring(window: $0.1).compactCopy },
           background: background == .backdrop ? nil : background,
           size: size == .compact ? nil : size)

        // Leave room for ActivityKit attributes within the 4 KB combined limit.
        while let data = try? JSONEncoder().encode(state), data.count > 3_500, !state.rings.isEmpty {
            state.rings.removeLast()
            state.remainingCount += 1
        }
        return state
    }
}

extension RingReading {
    fileprivate var compactCopy: Self {
        .init(id: id, name: String(name.prefix(48)), glyph: glyph, window: window, weekly: weekly,
              stale: stale, blocked: blocked, weeklyExhausted: weeklyExhausted, reading: reading)
    }
}

struct RingReading: Codable, Hashable, Identifiable {
    struct Limit: Codable, Hashable {
        let label: String
        let fraction: Double?
        let resetsAt: Date?
        let bandOverride: String?
        /// The pace tick, 0 to 1 round the ring from the top. Optional so a
        /// Live Activity started before there were ticks still decodes.
        var pace: Double? = nil

        func percent(remaining: Bool) -> String? {
            fraction.map { (remaining ? Percent.halves(for: $0).left : Percent.text(for: $0)) + "%" }
        }
    }

    let id: String
    let name: String
    let glyph: String
    let window: Limit?
    let weekly: Limit?
    let stale: Bool
    let blocked: Bool
    let weeklyExhausted: Bool
    /// The Mac's own headline text, for a reading that has no percentage.
    /// Optional so an older Live Activity still decodes.
    var reading: String? = nil
}

/// What the Live Activity shows either side of its notch. A phone setting.
enum LiveBackground: String, Codable, CaseIterable {
    /// The dashboard's own backdrop, as the app wears it.
    case backdrop
    /// See-through: the lock screen's frosted glass over the wallpaper. The
    /// island keeps the backdrop, as it's black behind.
    case glass

    static let storageKey = "liveBackground"

    static var stored: LiveBackground {
        UserDefaults.standard.string(forKey: storageKey).flatMap(LiveBackground.init(rawValue:)) ?? .backdrop
    }
}

/// How tall the lock screen's card is. A phone setting, kept in the App Group
/// so the widget reads it too: a relay's push doesn't carry it, and the widget
/// fills it in as it opens one.
enum LiveSize: String, Codable, CaseIterable {
    /// The notch as deep as a ring and its insets: the card the island has
    /// on a phone with a Dynamic Island.
    case compact
    /// The notch as deep as the iPhone Duo's island, with the rings and their
    /// readings grown into it.
    case large

    static let storageKey = "liveSize"

    static var stored: LiveSize {
        AppGroup.defaults.string(forKey: storageKey).flatMap(LiveSize.init(rawValue:)) ?? .compact
    }
}

/// What the Dynamic Island shows on the right of its ring. A phone setting:
/// the Mac has no island.
enum IslandTrailing: String, CaseIterable {
    /// The two fullest rings. With one provider, its percentage instead.
    case secondRing
    case percentage

    static let storageKey = "islandTrailing"

    static var stored: IslandTrailing {
        UserDefaults.standard.string(forKey: storageKey).flatMap(IslandTrailing.init(rawValue:)) ?? .secondRing
    }
}

/// Which provider's ring leads the Dynamic Island. A phone setting, like
/// `IslandTrailing`: unset, the fullest ring does.
enum IslandProvider {
    static let storageKey = "islandProvider"

    static var stored: String? {
        UserDefaults.standard.string(forKey: storageKey).flatMap { $0.isEmpty ? nil : $0 }
    }
}

struct RingActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var rings: [RingReading]
        let compact: RingReading?
        var remainingCount: Int
        let settings: PhoneLinkRingSettings
        let updatedAt: Date
        /// A second ring for the Dynamic Island's right side, in place of the
        /// percentage. Nil with one provider, or when the phone asks for the
        /// percentage.
        var secondary: RingReading? = nil
        /// What shows either side of the notch. Optional so a Live Activity
        /// started before there was a choice still decodes: nil is the backdrop.
        var background: LiveBackground? = nil
        /// The lock screen card's size. Optional so an activity started before
        /// there was a choice still decodes: nil is compact.
        var size: LiveSize? = nil

        var surface: LiveBackground { background ?? .backdrop }
        var lockScreenSize: LiveSize { size ?? .compact }
    }

    /// How long a reading counts as live: the card's green dot. Past it the
    /// activity goes stale, and the card shows the reading's age instead. The
    /// relay pushes every minute while it can read the Mac, so a reading this
    /// old means the pushes have stopped.
    static let freshFor: TimeInterval = 5 * 60

    static func destination(for providerID: String?) -> URL? {
        var parts = URLComponents()
        parts.scheme = "codenotchlive"
        parts.host = "rings"
        if let providerID {
            parts.queryItems = [URLQueryItem(name: "provider", value: providerID)]
        }
        return parts.url
    }
}

/// The app updates its Live Activity with the plain state. A managed relay
/// pushes `{"sealed": …}` instead: the snapshot, encrypted for this phone.
/// Decoding opens it and builds the state here, in the widget, so ring
/// selection stays in `activityContent` and APNs never sees the rings.
/// In an extension so the memberwise initializer stays.
extension RingActivity.ContentState {
    private enum CodingKeys: String, CodingKey {
        case rings, compact, remainingCount, settings, updatedAt, secondary, background, size, sealed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Base64 text, read as such rather than through the decoder's data
        // strategy, which ActivityKit doesn't promise.
        if let sealed = try container.decodeIfPresent(String.self, forKey: .sealed) {
            guard let data = Data(base64Encoded: sealed) else {
                throw DecodingError.dataCorruptedError(forKey: .sealed, in: container,
                                                       debugDescription: "The sealed state isn't base64.")
            }
            do {
                self = try ActivitySeal.open(data).state
                #if DEBUG
                PushTrace.note("opened a sealed state read at \(updatedAt.ISO8601Format())")
                #endif
            } catch {
                #if DEBUG
                PushTrace.note("couldn't open a sealed state: \(error); key \(ActivityKey.status())")
                #endif
                throw error
            }
            return
        }
        self.init(rings: try container.decode([RingReading].self, forKey: .rings),
                  compact: try container.decodeIfPresent(RingReading.self, forKey: .compact),
                  remainingCount: try container.decode(Int.self, forKey: .remainingCount),
                  settings: try container.decode(PhoneLinkRingSettings.self, forKey: .settings),
                  updatedAt: try container.decode(Date.self, forKey: .updatedAt),
                  secondary: try container.decodeIfPresent(RingReading.self, forKey: .secondary),
                  background: try container.decodeIfPresent(LiveBackground.self, forKey: .background),
                  size: try container.decodeIfPresent(LiveSize.self, forKey: .size))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(rings, forKey: .rings)
        try container.encodeIfPresent(compact, forKey: .compact)
        try container.encode(remainingCount, forKey: .remainingCount)
        try container.encode(settings, forKey: .settings)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(secondary, forKey: .secondary)
        try container.encodeIfPresent(background, forKey: .background)
        try container.encodeIfPresent(size, forKey: .size)
    }
}
