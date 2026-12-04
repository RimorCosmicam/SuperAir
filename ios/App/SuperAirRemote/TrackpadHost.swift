import SwiftUI
import UIKit
import AirRemote

/// The pad's input. TheHud's touchpad engine runs here, on the iPhone, and only what it recognised
/// crosses to the Flip, so the pad feels like the iPhone's own and nothing waits on the network.
///
/// TOUCHPAD and REMOTE are one surface. On REMOTE the gyroscope points the cursor as well, and the
/// left edge gains two corners, CENTRE and MOVE, with the rail between them.
@MainActor
final class PadInput: ObservableObject {
    @Published var railActive = false
    /// The corners under a thumb: lit on screen.
    @Published var corners: Set<PadCorner> = []
    /// Pointing the phone moves the cursor, and the left corners are there.
    var remoteMode = false

    let recognizer: GestureRecognizer
    let motion = RemoteMotion()
    private let rail = ScrollRail()
    private weak var remote: Remote?

    init() {
        recognizer = GestureRecognizer { _ in }
        recognizer.onGesture = { [weak self] event in
            MainActor.assumeIsolated { self?.remote?.send(RemoteWire.message(for: event)) }
        }
        motion.onMove = { [weak self] dx, dy in self?.remote?.send(RemoteWire.air(dx: dx, dy: dy)) }
    }

    func attach(_ remote: Remote) { self.remote = remote }

    func send(_ message: [String: Any]) { remote?.send(message) }

    func surfaceSizeChanged(to size: CGSize) { recognizer.surfaceSize = size }

    /// A finger on the pad is moving the cursor itself: the gyroscope keeps out of its way.
    func padTouched() { motion.hold(for: 0.25) }

    // The rail sits outside the recogniser, as in TheHud and MiniMate: each thumb is claimed by
    // one zone the moment it lands, so the rail and the pad never fight over a touch.
    func railBegan(at y: CGFloat) {
        rail.begin(at: y)
        railActive = true
        // Still while scrolling: the page moves, not the cursor.
        motion.hold(for: 600)
    }

    func railMoved(to y: CGFloat) {
        if let ticks = rail.move(to: y) { send(RemoteWire.rail(ticks)) }
    }

    func railEnded() {
        rail.end()
        railActive = false
        motion.release()
    }

    func pressed(_ corner: PadCorner) {
        corners.insert(corner)
        Haptics.tick()
        // Pressing shakes the phone: the cursor holds still so the press lands where it was aimed.
        motion.hold(for: 0.18)
        // The click corner is a button, held while the thumb is on it, so a finger on the pad
        // (or the phone, pointed) drags meanwhile.
        if corner == .click { send(RemoteWire.button(down: true)) }
    }

    /// Let go. The other corners act on a tap, not a drag that began on them.
    func released(_ corner: PadCorner, tapped: Bool) {
        guard corners.remove(corner) != nil else { return }
        switch corner {
        case .click: send(RemoteWire.button(down: false))
        case .back where tapped: send(RemoteWire.action("back"))
        case .centre where tapped: send(RemoteWire.centre())
        case .move where tapped: send(RemoteWire.action("move"))
        default: break
        }
    }

    /// Off REMOTE, or out of the app: nothing stays pressed on the Flip.
    func stop() {
        motion.stop()
        if corners.contains(.click) { send(RemoteWire.button(down: false)) }
        corners = []
    }
}

/// A transparent view that turns touches into frames for the recogniser, with the rail and the
/// corners claimed before the recogniser sees them.
struct TrackpadTouchHost: UIViewRepresentable {
    let input: PadInput

    func makeUIView(context: Context) -> TouchCaptureView {
        let view = TouchCaptureView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        view.input = input
        let bridge = UIKitTouchBridge(recognizer: input.recognizer)
        bridge.owns = { [weak view] touch in view?.isPadTouch(touch) ?? false }
        view.bridge = bridge
        return view
    }

    func updateUIView(_ view: TouchCaptureView, context: Context) {}
}

final class TouchCaptureView: UIView {
    var bridge: UIKitTouchBridge?
    weak var input: PadInput?

    private var padTouches: Set<ObjectIdentifier> = []
    private var railTouch: ObjectIdentifier?
    private var cornerTouches: [ObjectIdentifier: (corner: PadCorner, start: CGPoint, moved: Bool)] = [:]
    private var lastReportedSize: CGSize = .zero

    func isPadTouch(_ touch: UITouch) -> Bool { padTouches.contains(ObjectIdentifier(touch)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastReportedSize {
            lastReportedSize = bounds.size
            input?.surfaceSizeChanged(to: bounds.size)
        }
    }

    private func corner(at point: CGPoint) -> PadCorner? {
        let box = EdgeMetrics.corner
        let top = point.y < box, bottom = point.y > bounds.height - box
        if point.x > bounds.width - box {
            if top { return .click }
            if bottom { return .back }
        }
        if input?.remoteMode == true, point.x < box {
            if top { return .centre }
            if bottom { return .move }
        }
        return nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let point = touch.location(in: self)
            let id = ObjectIdentifier(touch)
            if let corner = corner(at: point), !cornerTouches.values.contains(where: { $0.corner == corner }) {
                cornerTouches[id] = (corner, point, false)
                input?.pressed(corner)
            } else if point.x < EdgeMetrics.railHit, railTouch == nil {
                railTouch = id
                input?.railBegan(at: point.y)
            } else {
                padTouches.insert(id)
                input?.padTouched()
            }
        }
        bridge?.began(touches, with: event, in: self)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            if id == railTouch {
                input?.railMoved(to: point.y)
            } else if var held = cornerTouches[id], !held.moved,
                      hypot(point.x - held.start.x, point.y - held.start.y) > EdgeMetrics.slop {
                held.moved = true
                cornerTouches[id] = held
            } else if padTouches.contains(id) {
                input?.padTouched()
            }
        }
        bridge?.moved(touches, with: event, in: self)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        bridge?.ended(touches, with: event, in: self)
        finish(touches, tapped: true)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        bridge?.cancelled(touches, with: event, in: self)
        finish(touches, tapped: false)
    }

    private func finish(_ touches: Set<UITouch>, tapped: Bool) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if id == railTouch {
                railTouch = nil
                input?.railEnded()
            } else if let held = cornerTouches.removeValue(forKey: id) {
                input?.released(held.corner, tapped: tapped && !held.moved)
            } else {
                padTouches.remove(id)
            }
        }
    }
}
