import SwiftUI

/// The license of the font the screens use (LINE Seed JP, SIL Open Font License 1.1).
/// The text is the license file bundled next to the font, so the two cannot drift apart
struct FontLicenseView: View {
    private static let licenseText: String = {
        guard let url = Bundle.main.url(forResource: "LINESeedJP-OFL", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("LINE Seed JP")
                    .font(.lineSeed(.headline))
                Text("画面の文字に使っているフォント")
                    .foregroundStyle(.secondary)
                Link("https://github.com/line/seed", destination: URL(string: "https://github.com/line/seed")!)
                    .font(.lineSeed(.footnote))
                Text(Self.licenseText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("font-license-text")
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("フォントのライセンス")
        .navigationBarTitleDisplayMode(.inline)
    }
}
