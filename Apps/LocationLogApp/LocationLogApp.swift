import SwiftUI

/// Wherebook: records location points in the background and lets you look them up by time or on a map
@main
struct LocationLogApp: App {
    init() {
        // Resume location recording. This path is also taken when iOS launches the app in the background for a location notification
        LocationRecorder.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            LocationLogView()
        }
    }
}
