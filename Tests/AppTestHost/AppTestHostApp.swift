import SwiftUI

/// An app that hosts the unit tests of the app's own logic (not distributed).
/// Wherebook has no app-screen UI tests yet, so it shows nothing but a label and does not start location recording
@main
struct AppTestHostApp: App {
    var body: some Scene {
        WindowGroup {
            Text("AppTestHost")
        }
    }
}
