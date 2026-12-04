import SwiftUI

// Shared with the Live Activity, whose lock-screen card is the dashboard in
// miniature: this backdrop with the notch hanging over it.

/// The wallpaper the notch hangs over, after the one in the Mac's design
/// frames: teal and cyan above, an orange and gold sweep low down. Sized off
/// the longer side, so the open Duo gets the same picture as the phone.
struct DashboardBackdrop: View {
    var body: some View {
        GeometryReader { proxy in
            let reach = max(proxy.size.width, proxy.size.height)
            ZStack {
                LinearGradient(colors: [Color(hex: 0x2FA5C6), Color(hex: 0x1A7393), Color(hex: 0x0B3442)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(hex: 0x9BE3F0), Color(hex: 0x9BE3F0).opacity(0)],
                               center: UnitPoint(x: 0.25, y: 0.2), startRadius: 0, endRadius: reach * 0.55)
                LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                       .init(color: Color(hex: 0xFFA64D).opacity(0.35), location: 0.52),
                                       .init(color: .clear, location: 0.62)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(hex: 0xF2C440).opacity(0.7), Color(hex: 0xF2C440).opacity(0)],
                               center: UnitPoint(x: 0, y: 0.92), startRadius: 0, endRadius: reach * 0.5)
                RadialGradient(colors: [Color(hex: 0xFF5618).opacity(0.9), Color(hex: 0xFF5618).opacity(0)],
                               center: UnitPoint(x: 1, y: 1), startRadius: 0, endRadius: reach * 0.65)
            }
        }
        .accessibilityHidden(true)
    }
}
