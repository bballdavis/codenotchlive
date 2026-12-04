import ActivityKit
import Foundation

typealias UsageSnapshot = PhoneLinkSnapshot

extension PhoneLinkSnapshot.ServerInfo {
    var readingDate: Date {
        (try? Date.ISO8601FormatStyle().parse(generatedAt)) ?? .distantPast
    }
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
              bandOverride: bandOverride)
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
                    weeklyExhausted: weeklyExhausted ?? false)
    }
}

extension PhoneLinkSnapshot {
    var settings: PhoneLinkRingSettings { ringSettings ?? .init() }

    func activityContent(previousID: String? = nil) -> RingActivity.ContentState {
        let candidates = providers.compactMap { provider -> (Provider, Window, Double)? in
            guard let window = provider.compactWindow, let fraction = window.fraction else { return nil }
            return (provider, window, fraction)
        }
        var selected = candidates.max { $0.2 < $1.2 }
        if let best = selected,
           let previous = candidates.first(where: { $0.0.id == previousID && $0.2 == best.2 }) {
            selected = previous
        }
        var state = RingActivity.ContentState(rings: providers.prefix(5).map {
            $0.ring(window: $0.headline, weekly: $0.weekly).compactCopy
        }, compact: selected.map { $0.0.ring(window: $0.1).compactCopy },
           remainingCount: max(0, providers.count - 5), settings: settings, updatedAt: server.readingDate)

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
              stale: stale, blocked: blocked, weeklyExhausted: weeklyExhausted)
    }
}

struct RingReading: Codable, Hashable, Identifiable {
    struct Limit: Codable, Hashable {
        let label: String
        let fraction: Double?
        let resetsAt: Date?
        let bandOverride: String?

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
}

struct RingActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var rings: [RingReading]
        let compact: RingReading?
        var remainingCount: Int
        let settings: PhoneLinkRingSettings
        let updatedAt: Date
    }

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
