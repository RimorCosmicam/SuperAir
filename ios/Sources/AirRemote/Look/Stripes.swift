import SwiftUI

/// Mont's one ornament, for full-screen moments only: bands at 26.565° (a clean 1:2 slope), 34
/// apart, split evenly between two colours, drifting slowly along their own axis. The pair is the
/// state: mustard on black while pairing, red on black when refused.
///
/// The same geometry as SuperAir's, MiniMate's and AirMate's `DiagonalStripes`.
public struct Stripes: View {
    var first: Color
    var second: Color
    /// Fixed, for stills; nil drifts at Mont's ~34 per 5.2s.
    var travel: Double?

    public init(_ first: Color = Look.accent, _ second: Color = .black, travel: Double? = nil) {
        self.first = first
        self.second = second
        self.travel = travel
    }

    public var body: some View {
        if let travel {
            canvas(travel)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                canvas(timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 5.2) / 5.2)
            }
        }
    }

    private func canvas(_ travel: Double) -> some View {
        Canvas { context, size in
            let spacing: CGFloat = 34
            let band = spacing / 2
            let drift = CGFloat(travel) * spacing
            let span = size.width + size.height
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: .degrees(26.565))
            context.translateBy(x: -size.width / 2, y: -size.height / 2)
            var y = -span
            while y < size.height + span {
                context.fill(Path(CGRect(x: -span, y: y + drift, width: span * 3, height: band)), with: .color(first))
                context.fill(Path(CGRect(x: -span, y: y + drift + band, width: span * 3, height: band)), with: .color(second))
                y += spacing
            }
        }
    }
}

/// The wordmark: the lightest weight beside the heaviest at one size. That contrast is the logo.
public struct Wordmark: View {
    var size: CGFloat

    public init(size: CGFloat = 40) { self.size = size }

    public var body: some View {
        HStack(spacing: 0) {
            Text("super").font(Look.mont(size, .thin))
            Text("Air").font(Look.mont(size, .black))
        }
        .foregroundStyle(Look.ink)
    }
}
