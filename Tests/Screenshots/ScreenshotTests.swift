import XCTest

/// Takes the App Store screenshots. The app is launched with made-up records (DemoData, Debug builds only).
/// The workflow grants location permission, sets the simulator's location to the demo search center (Ueno Park)
/// and fixes the status bar before this runs. Each screenshot is kept as an attachment of the result bundle
final class ScreenshotTests: XCTestCase {
    private let app = XCUIApplication()

    func testTakeScreenshots() {
        continueAfterFailure = false
        let arguments = ["-WherebookDemoData", "-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        // First launch: build the made-up records along Apple Maps' walking routes; the app quits when done
        app.launchArguments = arguments + ["-WherebookDemoGenerate"]
        app.launch()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 300), "デモの記録づくりが終わらない")
        // Second launch: take the screenshots
        app.launchArguments = arguments
        app.launch()

        // 1. By time: yesterday's walk, with the slider moved to the early afternoon
        XCTAssertTrue(app.buttons["時間から"].firstMatch.waitForExistence(timeout: 30), "最初の画面が出ない")
        let slider = app.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 15), "スライダーが出ない（デモの記録が読み込まれていない）")
        slider.adjust(toNormalizedSliderPosition: 0.6)
        waitForMap()
        snapshot("01-by-time")

        // 2. By map: the times spent around Ueno Park
        app.buttons["地図から"].firstMatch.tap()
        let search = app.buttons["この場所にいた日時を探す"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        waitForMap()
        search.tap()
        sleep(2)
        snapshot("02-by-map")

        // 3. Settings: the recording detail and the permission.
        // Start again first: with the by-map screen's map loaded, UI queries timed out on iPhone Duo
        app.terminate()
        app.launch()
        let settings = app.buttons["設定"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "設定ボタンが出ない")
        settings.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "約 20 m おきに")).firstMatch
                .waitForExistence(timeout: 15),
            "設定の画面で「通った道まで」が選ばれていない"
        )
        sleep(1)
        snapshot("03-settings")

        // 4. The number of records per day
        open("1日ごとの記録数を見る")
        sleep(1)
        snapshot("04-daily-counts")
        goBack()

        // 5. The Google Drive backup settings
        open("Google Drive へ自動でバックアップ")
        sleep(1)
        snapshot("05-backup")
    }

    /// Give the map tiles time to load
    private func waitForMap() {
        sleep(8)
    }

    private func open(_ label: String) {
        let link = app.buttons[label].firstMatch
        var tries = 0
        while !link.isHittable && tries < 5 {
            app.swipeUp()
            tries += 1
        }
        XCTAssertTrue(link.isHittable, "「\(label)」が見つからない")
        link.tap()
    }

    /// The system back button. On the iPhone Duo outer display it sits beside the status area, not in a navigation bar
    private func goBack() {
        let inBar = app.navigationBars.buttons.firstMatch
        if inBar.exists {
            inBar.tap()
        } else {
            let back = app.buttons.matching(NSPredicate(format: "label IN %@ OR identifier == %@", ["戻る", "Back"], "BackButton")).firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 5), "戻るボタンが見つからない")
            back.tap()
        }
        sleep(1)
    }

    /// The main display only. The iPhone Duo simulator boots folded, and there is no way to unfold it from the
    /// command line or XCTest, so only its outer display can be captured (the inner one is black)
    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
