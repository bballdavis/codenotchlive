import SwiftUI

// Codenotch's wordmark is a squared, wide face; Orbitron is the open font
// nearest it (SIL OFL, fonts/OFL.txt). It sets the wordmark and headings only:
// body text stays the system face, as in the Mac app.
enum Brand {
    static let displayFamily = "Orbitron"

    /// The display face at a text style's size, scaling with Dynamic Type.
    static func display(_ style: Font.TextStyle, size: CGFloat, weight: Font.Weight = .heavy) -> Font {
        .custom(displayFamily, size: size, relativeTo: style).weight(weight)
    }

    /// The spectrum on "live", from the app icon.
    static let spectrum = LinearGradient(
        colors: [Color(hex: 0x8B6CFF), Color(hex: 0x3EC6FF), Color(hex: 0x4ED98A),
                 Color(hex: 0xFFD84D), Color(hex: 0xFF8F4D), Color(hex: 0xFF5C9A)],
        startPoint: .leading, endPoint: .trailing)
}

/// "codenotch" in white, "live" in the spectrum: Codenotch's lowercase
/// wordmark with this app's colour. VoiceOver reads the product name.
struct Wordmark: View {
    var size: CGFloat = 30
    var style: Font.TextStyle = .title

    var body: some View {
        (Text(verbatim: "codenotch").foregroundStyle(.white)
            + Text(verbatim: "live").foregroundStyle(Brand.spectrum))
            .font(Brand.display(style, size: size, weight: .black))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityLabel(Text(verbatim: "CodeNotchLive"))
    }
}
