import CoreText
import SwiftUI
import UIKit

/// LINE Seed JP (© LY Corporation, SIL Open Font License 1.1), bundled with the app and used for the app's own text
/// in place of the system font. It covers both Japanese and Latin, so one family serves both languages.
/// Only Regular and Bold are bundled (each is a few MB); other weights fall back to the nearer of the two.
/// The license text is bundled next to the fonts (LINESeedJP-OFL.txt), as the OFL requires.
/// Monospaced text (logs, license texts) and emoji stay in the system font: LINE Seed JP has neither
enum AppFont {
    static let regularName = "LINESeedJP-Regular"
    static let boldName = "LINESeedJP-Bold"

    /// Registers the bundled fonts for this process and makes UIKit parts that SwiftUI does not reach
    /// (navigation bar titles, segmented controls) use them. Call once, before the first screen appears.
    /// Where the fonts are not bundled (test hosts), nothing is registered and every font falls back to the system font
    static func setUp() {
        for name in [regularName, boldName] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        guard UIFont(name: regularName, size: 17) != nil else { return }

        let navigationBar = UINavigationBar.appearance()
        navigationBar.titleTextAttributes = [.font: uiFont(.headline, bold: true)]
        navigationBar.largeTitleTextAttributes = [.font: uiFont(.largeTitle, bold: true)]
        let segmented = UISegmentedControl.appearance()
        segmented.setTitleTextAttributes([.font: uiFont(.footnote)], for: .normal)
        segmented.setTitleTextAttributes([.font: uiFont(.footnote, bold: true)], for: .selected)
    }

    /// The size of each text style at the default text size; Dynamic Type scales it from there
    static func size(of style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        default: 17
        }
    }

    /// The same as `Font.lineSeed(_:bold:)`, for UIKit. Scaled with Dynamic Type
    static func uiFont(_ style: Font.TextStyle, bold: Bool = false) -> UIFont {
        let base = UIFont(name: bold ? boldName : regularName, size: size(of: style))
            ?? .systemFont(ofSize: size(of: style), weight: bold ? .bold : .regular)
        return UIFontMetrics(forTextStyle: uiTextStyle(style)).scaledFont(for: base)
    }

    private static func uiTextStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}

extension Font {
    /// LINE Seed JP in the size of a text style, scaled with Dynamic Type like the system text styles.
    /// Use it wherever a text style would be used (`.font(.lineSeed(.footnote))` for `.font(.lineSeed(.footnote))`).
    /// `.headline` is bold, as the system's is
    static func lineSeed(_ style: Font.TextStyle, bold: Bool = false) -> Font {
        let isBold = bold || style == .headline
        return .custom(isBold ? AppFont.boldName : AppFont.regularName, size: AppFont.size(of: style), relativeTo: style)
    }
}
