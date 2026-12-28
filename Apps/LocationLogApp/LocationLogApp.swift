import SwiftUI

/// Wherebook: records location points in the background and lets you look them up by time or on a map
@main
struct LocationLogApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        // Made-up records for the App Store screenshots (only with the launch argument; never in Release)
        DemoData.install()
        #endif
        AppFont.setUp()
        // Must be registered before launching finishes
        CloudBackupService.registerBackgroundTask()
        // Resume location recording. This path is also taken when iOS launches the app in the background for a location notification
        LocationRecorder.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            LocationLogView()
                .font(.lineSeed(.body))
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                LocationRecorder.shared.appBecameActive()
                CloudBackupService.shared.runIfDue()
            case .background:
                CloudBackupService.shared.scheduleBackgroundRefresh()
            default:
                break
            }
        }
    }
}
