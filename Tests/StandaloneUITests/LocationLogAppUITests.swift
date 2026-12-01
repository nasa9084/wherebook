import XCTest

/// 足あとのアプリ（LocationLogApp）が起動して、最初の画面が出るか。
/// 記録は「記録しない」から始まるので、起動しただけでは位置情報の許可を求めない
final class LocationLogAppUITests: XCTestCase {
    /// 位置情報の許可のダイアログは、アプリではなくホーム画面（SpringBoard）のものとして出る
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
        // 設定の画面では「記録しない」が選ばれている（その説明が出る）。開いても許可は求めない
        app.buttons["設定"].firstMatch.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "位置を記録しません")).firstMatch
                .waitForExistence(timeout: 15),
            "設定の画面で「記録しない」が選ばれていない"
        )
        assertNoPermissionDialog("設定を開いたとき")
    }
}
