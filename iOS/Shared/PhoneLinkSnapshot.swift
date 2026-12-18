import Foundation

/// Consumer-owned Phone Link v3 wire model, shared by the app and widget.
/// Desktop implementation changes must not change how existing readings decode.
struct PhoneLinkSnapshot: Codable {
    struct ServerInfo: Codable {
        let name: String
        let version: String
        let generatedAt: String
        let demo: Bool
        /// A digest of everything in the snapshot except `generatedAt`. A
        /// phone sends it back to wait for the next change instead of polling;
        /// nil from a Mac that cannot wait.
        var revision: String? = nil
    }

    struct Provider: Codable, Identifiable {
        let id: String
        let displayName: String
        let fidelity: String
        let status: Status
        let windows: [Window]
        let headlineId: String?
        let block: Block?
        let account: Account?
        var glyph: String? = nil
        var fiveHourId: String? = nil
        var weeklyId: String? = nil
        var compactWeeklyId: String? = nil
        var weeklyExhausted: Bool? = nil
        var tokenHistory: TokenHistory? = nil
        var projects: ProjectBreakdown? = nil
        var headlineReading: String? = nil
        var headlinePace: Double? = nil
        var weeklyPace: Double? = nil
        var resetCredits: ResetCredits? = nil
        var customIcon: Data? = nil

        enum CodingKeys: String, CodingKey {
            case id, displayName, fidelity, status, windows, headlineId, block, account
            case glyph, fiveHourId, weeklyId, compactWeeklyId, weeklyExhausted
            case tokenHistory, projects, headlineReading, headlinePace, weeklyPace, resetCredits, customIcon
        }
    }

    struct ResetCredits: Codable {
        let availableCount: Int
        let nextExpiry: Date?
        let checkedAt: Date?

        private enum CodingKeys: String, CodingKey { case availableCount, nextExpiry, checkedAt }

        private static func date(in values: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Date? {
            if let date = try? values.decode(Date.self, forKey: key) { return date }
            guard let text = try? values.decode(String.self, forKey: key) else { return nil }
            return (try? Date.ISO8601FormatStyle().parse(text))
                ?? (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
        }
    }

    struct TokenHistory: Codable, Equatable {
        struct Day: Codable, Equatable, Identifiable {
            let date: String
            let tokens: Int

            var id: String { date }
        }

        var lifetime: Int? = nil
        var peak: Int? = nil
        var longestTurnSeconds: Double? = nil
        var currentStreakDays: Int? = nil
        var longestStreakDays: Int? = nil
        var today: Int? = nil
        let days: [Day]
    }

    struct ProjectBreakdown: Codable {
        struct Row: Codable {
            let name: String
            let percent: Double
            let cost: Double?
        }

        let period: String
        let currency: String
        let rows: [Row]
    }

    struct Status: Codable {
        let kind: String
        var since: String? = nil
        var why: String? = nil
    }

    struct Window: Codable, Identifiable {
        let id: String
        let label: String
        var usedFraction: Double? = nil
        var remaining: Int? = nil
        var used: Int? = nil
        var resetsAt: String? = nil
        var bandOverride: String? = nil
        var usedText: String? = nil
        var group: String? = nil
        var detail: String? = nil
        var prefersUsedText: Bool? = nil
        var paceSummary: String? = nil
        var paceMarker: Double? = nil
        var summary: String? = nil
        var paceIsDeficit: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case id, label, usedFraction, remaining, used, resetsAt, bandOverride, usedText
            case group, detail, prefersUsedText, paceSummary, paceMarker, summary, paceIsDeficit
        }
    }

    struct Block: Codable {
        let reason: String
        let resetsAt: String?
    }

    struct Account: Codable {
        let plan: String
        let source: String
    }

    struct Session: Codable, Identifiable {
        let id: String
        let name: String
        let detail: String
        let state: String
        let waitingFor: String?
        let since: String?
        var providerID: String? = nil

        enum CodingKeys: String, CodingKey {
            case id, name, detail, state, waitingFor, since, providerID, providerId
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(detail, forKey: .detail)
            try container.encode(state, forKey: .state)
            try container.encodeIfPresent(providerID, forKey: .providerId)

            if let waitingFor = waitingFor { try container.encode(waitingFor, forKey: .waitingFor) } else { try container.encodeNil(forKey: .waitingFor) }
            if let since = since { try container.encode(since, forKey: .since) } else { try container.encodeNil(forKey: .since) }
        }
    }

    var server: ServerInfo
    let providers: [Provider]
    let sessions: [Session]
    var ringSettings: PhoneLinkRingSettings? = nil
}

extension PhoneLinkSnapshot.ServerInfo {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        version = try values.decode(String.self, forKey: .version)
        generatedAt = try values.decode(String.self, forKey: .generatedAt)
        demo = try values.decode(Bool.self, forKey: .demo)
        revision = try? values.decode(String.self, forKey: .revision)
    }
}

extension PhoneLinkSnapshot.ResetCredits {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        availableCount = try values.decode(Int.self, forKey: .availableCount)
        nextExpiry = Self.date(in: values, key: .nextExpiry)
        checkedAt = Self.date(in: values, key: .checkedAt)
    }
}

extension PhoneLinkSnapshot.Session {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        detail = try values.decode(String.self, forKey: .detail)
        state = try values.decode(String.self, forKey: .state)
        waitingFor = try? values.decode(String.self, forKey: .waitingFor)
        since = try? values.decode(String.self, forKey: .since)
        providerID = (try? values.decode(String.self, forKey: .providerId))
            ?? (try? values.decode(String.self, forKey: .providerID))
    }
}

extension PhoneLinkSnapshot.Provider {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        displayName = try values.decode(String.self, forKey: .displayName)
        fidelity = try values.decode(String.self, forKey: .fidelity)
        status = try values.decode(PhoneLinkSnapshot.Status.self, forKey: .status)
        windows = try values.decode([PhoneLinkSnapshot.Window].self, forKey: .windows)
        headlineId = try? values.decode(String.self, forKey: .headlineId)
        block = try values.decodeIfPresent(PhoneLinkSnapshot.Block.self, forKey: .block)
        account = try? values.decode(PhoneLinkSnapshot.Account.self, forKey: .account)
        glyph = try? values.decode(String.self, forKey: .glyph)
        fiveHourId = try? values.decode(String.self, forKey: .fiveHourId)
        weeklyId = try? values.decode(String.self, forKey: .weeklyId)
        compactWeeklyId = try? values.decode(String.self, forKey: .compactWeeklyId)
        weeklyExhausted = try? values.decode(Bool.self, forKey: .weeklyExhausted)
        tokenHistory = try? values.decode(PhoneLinkSnapshot.TokenHistory.self, forKey: .tokenHistory)
        projects = try? values.decode(PhoneLinkSnapshot.ProjectBreakdown.self, forKey: .projects)
        headlineReading = try? values.decode(String.self, forKey: .headlineReading)
        headlinePace = try? values.decode(Double.self, forKey: .headlinePace)
        weeklyPace = try? values.decode(Double.self, forKey: .weeklyPace)
        resetCredits = try? values.decode(PhoneLinkSnapshot.ResetCredits.self, forKey: .resetCredits)
        customIcon = try? values.decode(Data.self, forKey: .customIcon)
    }
}

extension PhoneLinkSnapshot.Window {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        label = try values.decode(String.self, forKey: .label)
        usedFraction = try? values.decode(Double.self, forKey: .usedFraction)
        remaining = try? values.decode(Int.self, forKey: .remaining)
        used = try? values.decode(Int.self, forKey: .used)
        resetsAt = try? values.decode(String.self, forKey: .resetsAt)
        bandOverride = try? values.decode(String.self, forKey: .bandOverride)
        usedText = try? values.decode(String.self, forKey: .usedText)
        group = try? values.decode(String.self, forKey: .group)
        detail = try? values.decode(String.self, forKey: .detail)
        prefersUsedText = try? values.decode(Bool.self, forKey: .prefersUsedText)
        paceSummary = try? values.decode(String.self, forKey: .paceSummary)
        paceMarker = try? values.decode(Double.self, forKey: .paceMarker)
        summary = try? values.decode(String.self, forKey: .summary)
        paceIsDeficit = try? values.decode(Bool.self, forKey: .paceIsDeficit)
    }
}

extension PhoneLinkSnapshot.Status {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(String.self, forKey: .kind)
        since = try? values.decode(String.self, forKey: .since)
        why = try? values.decode(String.self, forKey: .why)
    }
}

extension PhoneLinkSnapshot.TokenHistory {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        lifetime = try? values.decode(Int.self, forKey: .lifetime)
        peak = try? values.decode(Int.self, forKey: .peak)
        longestTurnSeconds = try? values.decode(Double.self, forKey: .longestTurnSeconds)
        currentStreakDays = try? values.decode(Int.self, forKey: .currentStreakDays)
        longestStreakDays = try? values.decode(Int.self, forKey: .longestStreakDays)
        today = try? values.decode(Int.self, forKey: .today)
        days = try values.decode([Day].self, forKey: .days)
    }
}

extension PhoneLinkSnapshot {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        server = try values.decode(ServerInfo.self, forKey: .server)
        providers = try values.decode([Provider].self, forKey: .providers)
        sessions = (try? values.decode([Session].self, forKey: .sessions)) ?? []
        ringSettings = try? values.decode(PhoneLinkRingSettings.self, forKey: .ringSettings)
    }
}
