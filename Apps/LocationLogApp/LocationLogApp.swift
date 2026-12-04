import SwiftUI

/// A location-log-only app (split out of Capsulets). It shows the same screen as Capsulets' "Ashiato" tab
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
