import SwiftUI

/// The pad's edge zones, sized once for the drawing and the touch routing alike.
public enum EdgeMetrics {
    /// The rail's hit width. Wider than it is drawn: a thumb sweeps it without looking.
    public static let railHit: CGFloat = 68
    /// The corners' boxes. TheHud's iPhone size: on the cover the pad is shorter, and they are 84.
    public static let corner: CGFloat = 104
    /// Further than this and a press on a corner was a drag that began there.
    public static let slop: CGFloat = 24
}

/// One of the pad's corners.
public enum PadCorner: Hashable, Sendable {
    /// Top right: the mouse button, held.
    case click
    /// Bottom right: back.
    case back
    /// Top left, on Remote: the cursor to the middle of the glasses.
    case centre
    /// Bottom left, on Remote: pick up the app under the cursor, or put it down.
    case move
}

/// The rail and the corners in the crystal the cover uses: faint gradients and split hairlines,
/// white inside and cyan outside, brightened by 1.75 while held. No words: the click corner is
/// blank and the others carry a glyph. On REMOTE the left edge gets two corners too, and the rail
/// runs between them.
public struct EdgeControls: View {
    var railActive: Bool
    var pressed: Set<PadCorner>
    var leftCorners: Bool
    var carrying: Bool

    public init(railActive: Bool = false, pressed: Set<PadCorner> = [], leftCorners: Bool = false,
                carrying: Bool = false) {
        self.railActive = railActive
        self.pressed = pressed
        self.leftCorners = leftCorners
        self.carrying = carrying
    }

    static let accentCyan = Color(red: 0xD8 / 255, green: 0xF8 / 255, blue: 0xFF / 255)
    static let railCyan = Color(red: 0xCB / 255, green: 0xF7 / 255, blue: 0xFF / 255)

    public var body: some View {
        ZStack {
            rail
                .padding(.vertical, leftCorners ? EdgeMetrics.corner : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            corner(.click, glyph: nil)
            corner(.back, glyph: "chevron.left")
            if leftCorners {
                corner(.centre, glyph: "scope")
                corner(.move, glyph: "arrow.up.and.down.and.arrow.left.and.right", lit: carrying)
            }
        }
        .allowsHitTesting(false)
    }

    private var rail: some View {
        let active = railActive
        let boost = active ? 1.75 : 1.0
        return Canvas { context, size in
            let all = Path(CGRect(origin: .zero, size: size))
            context.fill(all, with: .linearGradient(Gradient(colors: [
                .white.opacity(0.018 * boost), .white.opacity(0.038 * boost),
                Self.railCyan.opacity(0.026 * boost), .clear, .white.opacity(0.014 * boost),
            ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            context.fill(all, with: .linearGradient(Gradient(colors: [
                .white.opacity(active ? 0.10 : 0.045), .clear, .clear, .white.opacity(active ? 0.08 : 0.035),
            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            func line(_ x: CGFloat, _ color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(color), lineWidth: 1)
            }
            let inner = size.width
            line(inner - 0.5, .white.opacity(active ? 0.24 : 0.12))
            line(inner - 1.4, .white.opacity(active ? 0.20 : 0.09))
            line(inner + 0.4, Self.accentCyan.opacity(active ? 0.16 : 0.065))
        }
        .frame(width: active ? 46 : 42)
    }

    /// The rail's material turned about the corner: its gradient stops run out from the corner the
    /// way they run across the rail, and its hairlines sit on the rim.
    private func corner(_ which: PadCorner, glyph: String?, lit: Bool = false) -> some View {
        let top = which == .click || which == .centre
        let left = which == .centre || which == .move
        let down = pressed.contains(which)
        let boost = down ? 1.75 : 1.0
        let box = EdgeMetrics.corner
        let alignment: Alignment = switch (top, left) {
        case (true, true): .topLeading
        case (true, false): .topTrailing
        case (false, true): .bottomLeading
        case (false, false): .bottomTrailing
        }
        return Canvas { context, size in
            let r = size.width - 1.4 - 1
            let center = CGPoint(x: left ? 0 : size.width, y: top ? 0 : size.height)
            let disc = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            context.fill(disc, with: .radialGradient(Gradient(stops: [
                .init(color: .white.opacity(0.018 * boost), location: 0),
                .init(color: .white.opacity(0.038 * boost), location: 0.35),
                .init(color: Self.railCyan.opacity(0.026 * boost), location: 0.62),
                .init(color: .clear, location: 0.86),
                .init(color: .white.opacity(0.014 * boost), location: 1),
            ]), center: center, startRadius: 0, endRadius: r))
            // Lit where the arc meets the pad's edges, as the rail is lit at its two ends. The box
            // clips the disc to its one quarter, so the sweep can be the whole circle.
            let start: Double = switch (top, left) {
            case (true, false): 90
            case (false, false): 180
            case (false, true): 270
            case (true, true): 0
            }
            context.fill(disc, with: .conicGradient(Gradient(stops: [
                .init(color: .white.opacity(down ? 0.10 : 0.045), location: 0),
                .init(color: .clear, location: 0.07),
                .init(color: .clear, location: 0.18),
                .init(color: .white.opacity(down ? 0.08 : 0.035), location: 0.25),
                .init(color: .clear, location: 0.26),
                .init(color: .white.opacity(down ? 0.10 : 0.045), location: 1),
            ]), center: center, angle: .degrees(start)))
            func ring(_ radius: CGFloat, _ color: Color) {
                context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                      width: radius * 2, height: radius * 2)),
                               with: .color(color), lineWidth: 1)
            }
            ring(r, (lit ? Look.accent : .white).opacity(down ? 0.24 : lit ? 0.5 : 0.12))
            ring(r - 1.4, .white.opacity(down ? 0.20 : 0.09))
            ring(r + 1.4, Self.accentCyan.opacity(down ? 0.16 : 0.065))
        }
        .frame(width: box, height: box)
        .clipped()
        .overlay(alignment: alignment) {
            if let glyph {
                Image(systemName: glyph)
                    .font(.system(size: box * (which == .back ? 0.2 : 0.17), weight: .bold))
                    .foregroundStyle(lit ? Look.accent : Color.white.opacity(down ? 0.9 : 0.5))
                    .frame(width: box * 0.34, height: box * 0.34)
                    .offset(x: left ? box * 0.2 : -box * 0.2, y: top ? box * 0.2 : -box * 0.2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }
}
