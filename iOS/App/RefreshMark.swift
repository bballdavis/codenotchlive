import SwiftUI
import UIKit

/// The relay's signal running round the mark: a bright tip with a tail that
/// fades behind it, written as ten quarter-strength dashes that all end at the
/// tip, so where they overlap they stack into the fade. Drawn in the notch's
/// black, which reads on every part of the backdrop where the dashboard's
/// green would wash out.
struct NotchMarkSignal: View {
    /// How far round the tip is, from the top: 0 to 1 a lap. Past 1 it wraps.
    var head: Double
    /// False while the mark is being drawn in, so the tail stops at the top
    /// rather than running on from the end of the C.
    var wraps: Bool
    var ink: Color = Palette.notch

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let box = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
            let path = NotchMarkShape().path(in: box)
            let line = 3 * side / 32
            let dash = StrokeStyle(lineWidth: line, lineJoin: .round)
            context.stroke(path, with: .color(ink.opacity(0.14)), style: dash)
            let tip = wraps ? head - head.rounded(.down) : min(max(head, 0), 1)
            for step in 1...10 {
                for piece in Self.pieces(ending: tip, length: 0.072 * Double(step), wraps: wraps) {
                    context.stroke(path.trimmedPath(from: piece.lowerBound, to: piece.upperBound),
                                   with: .color(ink.opacity(0.25)), style: dash)
                }
            }
            for piece in Self.pieces(ending: tip, length: 0.01, wraps: wraps) {
                context.stroke(path.trimmedPath(from: piece.lowerBound, to: piece.upperBound),
                               with: .color(ink), style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }

    /// The stretch of the path a dash of `length` ending at `tip` covers: one
    /// piece, or two where it runs back past the top.
    static func pieces(ending tip: Double, length: Double, wraps: Bool) -> [ClosedRange<Double>] {
        let start = tip - length
        if start >= 0 { return [start...tip] }
        var pieces: [ClosedRange<Double>] = []
        if tip > 0 { pieces.append(0...tip) }
        if wraps { pieces.append((1 + start)...1) }
        return pieces
    }
}

extension View {
    /// Pull to refresh with the Codenotch mark in place of the system
    /// spinner: pulling draws the C in, and while the refresh runs the signal
    /// runs round it, at least once. `markCentre` is where the mark sits,
    /// measured down from the top of the scroll view's content.
    ///
    /// The mark follows the scroll view's own geometry, which needs iOS 18;
    /// earlier releases keep the system spinner.
    func markRefreshable(markCentre: CGFloat, action: @escaping () async -> Void) -> some View {
        modifier(MarkRefreshable(placement: .at(markCentre), action: action))
    }

    /// The same, with the mark midway in the space the pull opens: between
    /// the scroll view's top and what starts `contentInset` down the content.
    /// It stays there while the refresh holds that space open.
    func markRefreshable(midwayAbove contentInset: CGFloat, action: @escaping () async -> Void) -> some View {
        modifier(MarkRefreshable(placement: .midwayAbove(contentInset), action: action))
    }
}

private struct MarkRefreshable: ViewModifier {
    enum Placement {
        /// This far down from the top of the content.
        case at(CGFloat)
        /// Midway between the scroll view's top and this far down the content.
        case midwayAbove(CGFloat)

        /// The mark's centre below the scroll view's top, with the content's
        /// top `top` below it.
        func centre(top: CGFloat) -> CGFloat {
            switch self {
            case .at(let centre): top + centre
            case .midwayAbove(let inset): (top + inset) / 2
            }
        }
    }

    var placement: Placement
    var action: () async -> Void

    /// One lap of the signal, and the least time a refresh shows for.
    static let lap = 1.1
    static let size: CGFloat = 30
    /// How far the content has to come down for the C to be drawn in.
    static let drawIn: ClosedRange<CGFloat> = 12...84

    /// SwiftUI's refresh control has no style of its own to set, so its
    /// spinner is made invisible; it still runs the gesture and holds the
    /// content down while the refresh runs.
    @MainActor static let hidesSystemSpinner: Void = {
        if #available(iOS 18, *) { UIRefreshControl.appearance().tintColor = .clear }
    }()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pull = ScrollPull()
    @State private var refreshing = false
    /// When the signal started running round, and from where.
    @State private var run: (since: Date, from: Double)?

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            let _ = Self.hidesSystemSpinner
            content
                .refreshable { await refresh() }
                .onScrollGeometryChange(for: ScrollPull.self) { geometry in
                    ScrollPull(top: -geometry.contentOffset.y,
                               overscroll: -(geometry.contentOffset.y + geometry.contentInsets.top))
                } action: { _, now in
                    pull = now
                }
                .overlay(alignment: .top) { mark }
        } else {
            content.refreshable { await action() }
        }
    }

    private var drawnIn: Double {
        Double(min(max((pull.overscroll - Self.drawIn.lowerBound)
                       / (Self.drawIn.upperBound - Self.drawIn.lowerBound), 0), 1))
    }

    private var mark: some View {
        TimelineView(.animation(paused: run == nil || reduceMotion)) { timeline in
            if let run {
                let head = reduceMotion ? 1 : run.from + timeline.date.timeIntervalSince(run.since) / Self.lap
                NotchMarkSignal(head: head, wraps: true)
            } else {
                NotchMarkSignal(head: drawnIn, wraps: false)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .scaleEffect(run == nil ? 0.7 + 0.3 * drawnIn : 1)
        .opacity(refreshing ? 1 : min(drawnIn * 2, 1))
        .animation(.easeOut(duration: 0.3), value: refreshing)
        .offset(y: placement.centre(top: pull.top) - Self.size / 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func refresh() async {
        let began = ContinuousClock.now
        run = (.now, drawnIn)
        refreshing = true
        await action()
        let left = Duration.seconds(Self.lap) - (ContinuousClock.now - began)
        if left > .zero { try? await Task.sleep(for: left) }
        refreshing = false
        // Keep the signal running while the mark fades and the content
        // springs back, then park it for the next pull.
        try? await Task.sleep(for: .milliseconds(450))
        if !refreshing { run = nil }
    }
}

/// Where the scroll view's content is: how far its top sits below the scroll
/// view's, and how far past its resting place it has been pulled.
private struct ScrollPull: Equatable {
    var top: CGFloat = 0
    var overscroll: CGFloat = 0
}
