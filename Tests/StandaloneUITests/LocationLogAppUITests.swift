import XCTest

/// Whether the Ashiato app (LocationLogApp) launches and shows its first screen.
/// Recording starts from "do not record", so merely launching does not ask for location permission
final class LocationLogAppUITests: XCTestCase {
    /// The location permission dialog appears as the home screen's (SpringBoard), not the app's
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func assertNoPermissionDialog(_ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let alert = springboard.alerts.firstMatch
        XCTAssertFalse(alert.waitForExistence(timeout: 5), "\(when)に許可のダイアログが出た: \(alert.label)", file: file, line: line)
    }

    func testLaunchShowsFootprintsWithoutAskingForLocation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.navigationBars["足あと"].waitForExistence(timeout: 30), "足あとの画面が出ない")
        assertNoPermissionDialog("起動したとき")
        // The settings screen has "do not record" selected (its explanation appears). Opening it does not ask for permission
        app.buttons["設定"].firstMatch.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "位置を記録しません")).firstMatch
                .waitForExistence(timeout: 15),
            "設定の画面で「記録しない」が選ばれていない"
        )
        assertNoPermissionDialog("設定を開いたとき")
    }
}
