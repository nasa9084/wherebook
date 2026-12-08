import XCTest

/// The English strings are built into the app (Localizable.xcstrings, whose keys are the Japanese text).
/// The other tests run in Japanese (the Tests scheme), so English is read here from en.lproj directly
final class LocalizationTests: XCTestCase {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), "no \(language).lproj in the app")
        return try XCTUnwrap(Bundle(path: path))
    }

    private func english(_ key: String) throws -> String {
        try bundle("en").localizedString(forKey: key, value: "(missing)", table: nil)
    }

    func testEnglishStrings() throws {
        XCTAssertEqual(try english("時間から"), "By Time")
        XCTAssertEqual(try english("地図から"), "By Place")
        XCTAssertEqual(try english("この場所にいた日時を探す"), "Find When I Was Here")
        XCTAssertEqual(try english("位置を記録しません。"), "Location is not recorded.")
    }

    func testEnglishFormatsAndPlurals() throws {
        let points = try english("%lld点")
        XCTAssertEqual(String.localizedStringWithFormat(points, 1), "1 point")
        XCTAssertEqual(String.localizedStringWithFormat(points, 25), "25 points")
        XCTAssertEqual(String.localizedStringWithFormat(try english("%lld時間%lld分"), 1, 30), "1 hr 30 min")
        XCTAssertEqual(String.localizedStringWithFormat(try english("%@〜%@"), "9:12", "12:40"), "9:12–12:40")
    }

    func testBothLanguagesAreBuilt() {
        XCTAssertTrue(Bundle.main.localizations.contains("en"), "\(Bundle.main.localizations)")
        XCTAssertTrue(Bundle.main.localizations.contains("ja"), "\(Bundle.main.localizations)")
    }
}
