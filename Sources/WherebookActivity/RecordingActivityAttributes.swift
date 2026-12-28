import ActivityKit
import Foundation

/// What the Live Activity of "down to the path taken" shows. Shared by the app, which updates it, and the widget
/// extension, which draws it. It also appears on the Lock Screen, so it holds no places, only how far
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Today's distance, ready to show ("850 m", "3.2 km")
        var distanceText: String
        var isStationary: Bool
        /// When the last point was recorded today (nil before the first one)
        var lastRecorded: Date?
    }

    /// iOS ends a Live Activity 8 hours after this
    let startedAt: Date
}

/// Where a tap on the Live Activity goes. iOS hands these URLs to the app itself, so the scheme needs no registration
enum RecordingActivityLink: String {
    /// Today's path on the map
    case today
    case settings

    static let scheme = "wherebook"

    var url: URL { URL(string: "\(Self.scheme)://\(rawValue)")! }

    init?(_ url: URL) {
        guard url.scheme == Self.scheme, let host = url.host() else { return nil }
        self.init(rawValue: host)
    }
}
