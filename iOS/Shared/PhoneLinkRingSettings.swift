import Foundation

/// Phone defaults for the optional appearance fields in a v3 snapshot.
struct PhoneLinkRingSettings: Codable, Hashable {
    var showsRemaining = false
    var showsReading = true
    var showsWeeklyReading = false
    var weeklyRing = "off"
    var weeklyRingDashed = false
    var shutRingsWhenSpent = true
    var watchLimit = 0.50
    var criticalLimit = 0.70
    var colorTransitionStyle = "hardStep"
    var accentColor: UInt32? = nil
    var busyIndicatorStyle: String? = nil
    var surfaceStyle: String? = nil
    var resetTimeFormat: String? = nil
}

extension PhoneLinkRingSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        showsRemaining = (try? values.decode(Bool.self, forKey: .showsRemaining)) ?? false
        showsReading = (try? values.decode(Bool.self, forKey: .showsReading)) ?? true
        showsWeeklyReading = (try? values.decode(Bool.self, forKey: .showsWeeklyReading)) ?? false
        weeklyRing = (try? values.decode(String.self, forKey: .weeklyRing)) ?? "off"
        weeklyRingDashed = (try? values.decode(Bool.self, forKey: .weeklyRingDashed)) ?? false
        shutRingsWhenSpent = (try? values.decode(Bool.self, forKey: .shutRingsWhenSpent)) ?? true
        watchLimit = (try? values.decode(Double.self, forKey: .watchLimit)) ?? 0.50
        criticalLimit = (try? values.decode(Double.self, forKey: .criticalLimit)) ?? 0.70
        colorTransitionStyle = (try? values.decode(String.self, forKey: .colorTransitionStyle)) ?? "hardStep"
        accentColor = try? values.decode(UInt32.self, forKey: .accentColor)
        busyIndicatorStyle = try? values.decode(String.self, forKey: .busyIndicatorStyle)
        surfaceStyle = try? values.decode(String.self, forKey: .surfaceStyle)
        resetTimeFormat = try? values.decode(String.self, forKey: .resetTimeFormat)
    }
}
