import XCTest

/// Whether Wherebook (LocationLogApp) launches and shows its first screen.
/// Recording starts from "do not record", so merely launching does not ask for location permission
final class LocationLogAppUITests: XCTestCase {
    /// The location permission dialog appears as the home screen's (SpringBoard), not the app's
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func assertNoPermissionDialog(_ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let alert = springboard.alerts.firstMatch
        XCTAssertFalse(alert.waitForExistence(timeout: 5), "\(when)に許可のダイアログが出た: \(alert.label)", file: file, line: line)
    }

    /// The labels the test looks for, in each language the app has
    private struct Labels {
        let languages: String
        let locale: String
        let byTime: String
        let settings: String
        let notRecording: String
    }

    private static let japanese = Labels(languages: "(ja)", locale: "ja_JP", byTime: "時間から", settings: "設定", notRecording: "位置を記録しません")
    private static let english = Labels(languages: "(en)", locale: "en_US", byTime: "By Time", settings: "Settings", notRecording: "Location is not recorded")
    /// A language the app does not have: it falls back to English (the development region), not Japanese
    private static let german = Labels(languages: "(de)", locale: "de_DE", byTime: "By Time", settings: "Settings", notRecording: "Location is not recorded")

    func testLaunchShowsFootprintsWithoutAskingForLocation() {
        launchAndOpenSettings(Self.japanese)
    }

    func testLaunchInEnglish() {
        launchAndOpenSettings(Self.english)
    }

    func testLaunchInOtherLanguageFallsBackToEnglish() {
        launchAndOpenSettings(Self.german)
    }

    private func launchAndOpenSettings(_ labels: Labels) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", labels.languages, "-AppleLocale", labels.locale]
        app.launch()
        // The first screen has no title; wait for the "by time" / "by map" switch instead
        XCTAssertTrue(app.buttons[labels.byTime].firstMatch.waitForExistence(timeout: 30), "最初の画面が出ない")
        assertNoPermissionDialog("起動したとき")
        // The settings screen has "do not record" selected (its explanation appears). Opening it does not ask for permission
        app.buttons[labels.settings].firstMatch.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", labels.notRecording)).firstMatch
                .waitForExistence(timeout: 15),
            "設定の画面で「記録しない」が選ばれていない"
        )
        assertNoPermissionDialog("設定を開いたとき")
        app.terminate()
    }
}
