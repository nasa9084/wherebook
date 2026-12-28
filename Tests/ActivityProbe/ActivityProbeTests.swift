import XCTest

/// Shows what each way of the Live Activity trial looks like (not a pass/fail test): screenshots of the Dynamic Island and
/// the Lock Screen while the simulated location moves, and where a tap goes. Run by .github/workflows/activity-probe.yml
final class ActivityProbeTests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testWithMark() { probe("a-with-mark", trial: "withMark", mark: true) }
    func testStandardUpdates() { probe("b-standard", trial: "standardUpdates", mark: true) }

    private func probe(_ name: String, trial: String, mark: Bool) {
        app.launchArguments = [
            "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP", "-locationLog.mode", "detailed",
            "-locationLog.activityTrial", trial, "-locationLog.showsIndicator", mark ? "YES" : "NO",
        ]
        app.launch()
        XCTAssertTrue(app.buttons["時間から"].firstMatch.waitForExistence(timeout: 60))
        sleep(5)
        shoot("\(name)-0-app")
        print("[probe] \(name): \(points()) at the start")
        XCUIDevice.shared.press(.home)
        for index in 1...4 {
            sleep(index == 1 ? 5 : 20)
            shoot("\(name)-\(index)-home")
        }
        for line in springboard.debugDescription.split(separator: "\n")
        where line.localizedCaseInsensitiveContains("wherebook") || line.localizedCaseInsensitiveContains("island")
            || line.localizedCaseInsensitiveContains("location") || line.contains("位置情報") {
            print("[probe] \(name): \(line)")
        }
        // The island is at the top center, just left of the camera
        let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: 0)).withOffset(CGVector(dx: 0, dy: 32))
        island.press(forDuration: 1.5)
        sleep(2)
        shoot("\(name)-5-long-press")
        XCUIDevice.shared.press(.home)
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(3)
        island.tap()
        sleep(4)
        print("[probe] \(name): after the tap the app is \(app.state.rawValue) (4 = in front)")
        shoot("\(name)-6-tapped")
        // The "Settings" button of the expanded view
        XCUIDevice.shared.press(.home)
        sleep(2)
        island.press(forDuration: 1.5)
        sleep(1)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.73, dy: 0)).withOffset(CGVector(dx: 0, dy: 113)).tap()
        sleep(4)
        shoot("\(name)-7-settings")
        // The Lock Screen
        XCUIDevice.shared.press(.home)
        sleep(1)
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(2)
        shoot("\(name)-8-lock")
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.launch()
        print("[probe] \(name): \(points()) at the end")
        app.terminate()
    }

    /// The number of points shown under the period, after setting the period to today until now
    private func points() -> String {
        app.buttons["期間を選ぶ"].firstMatch.tap()
        app.buttons["今日"].firstMatch.tap()
        sleep(1)
        return app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9,]+点")).firstMatch.label
    }

    private func shoot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
