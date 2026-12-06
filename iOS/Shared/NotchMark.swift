import SwiftUI

// Shared with the Live Activity, whose logo tile draws the same mark.

/// The C of Codenotch, as the relay dashboard draws it: a circle with a notch
/// cut in at three o'clock that runs to the centre and rounds off there. The
/// same path as the mark in relay/managed/web/admin.html, in its 32-point box,
/// starting at the top and running clockwise.
struct NotchMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: 16, y: 16)
        let notchTop = Angle.radians(atan2(9.578 - 16, 26.724 - 16))
        let notchBottom = Angle.radians(atan2(22.422 - 16, 26.724 - 16))
        var path = Path()
        path.move(to: CGPoint(x: 16, y: 3.5))
        path.addRelativeArc(center: centre, radius: 12.5, startAngle: .degrees(-90),
                            delta: notchTop - .degrees(-90))
        path.addQuadCurve(to: CGPoint(x: 25.856, y: 11), control: CGPoint(x: 27.456, y: 11))
        path.addLine(to: CGPoint(x: 16, y: 11))
        path.addRelativeArc(center: centre, radius: 5, startAngle: .degrees(-90), delta: .degrees(-180))
        path.addLine(to: CGPoint(x: 25.856, y: 21))
        path.addQuadCurve(to: CGPoint(x: 26.724, y: 22.422), control: CGPoint(x: 27.456, y: 21))
        path.addRelativeArc(center: centre, radius: 12.5, startAngle: notchBottom,
                            delta: .degrees(270) - notchBottom)
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / 32, y: rect.height / 32))
    }
}
