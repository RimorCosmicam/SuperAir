import SwiftUI
import UIKit
import AirRemote

/// The pad's input: TheHud's touchpad engine runs here, on the iPhone, and only what it recognised
/// crosses to the Flip, so the pad feels like the iPhone's own and nothing waits on the network.
@MainActor
final class PadInput: ObservableObject {
    /// The click corner, held: lit on screen, and the Flip's button is down.
    @Published var cornerPressed = false
    @Published var railActive = false
    @Published var backPressed = false

    let recognizer: GestureRecognizer
    private let rail = ScrollRail()
    private weak var remote: Remote?

    init() {
        recognizer = GestureRecognizer { _ in }
        recognizer.onGesture = { [weak self] event in
            MainActor.assumeIsolated { self?.remote?.send(RemoteWire.message(for: event)) }
        }
    }

    func attach(_ remote: Remote) { self.remote = remote }

    func send(_ message: [String: Any]) { remote?.send(message) }

    func surfaceSizeChanged(to size: CGSize) { recognizer.surfaceSize = size }

    // The rail sits outside the recogniser, as in TheHud and MiniMate: each thumb is claimed by
    // one zone the moment it lands, so the rail and the pad never fight over a touch.
    func railBegan(at y: CGFloat) {
        rail.begin(at: y)
        railActive = true
    }

    func railMoved(to y: CGFloat) {
        if let ticks = rail.move(to: y) { send(RemoteWire.rail(ticks)) }
    }

    func railEnded() {
        rail.end()
        railActive = false
    }

    /// The top-right corner is the cover's click corner: a button, held while the thumb is on it,
    /// so a finger on the pad meanwhile drags.
    func corner(down: Bool) {
        guard cornerPressed != down else { return }
        cornerPressed = down
        if down { Haptics.tick() }
        send(RemoteWire.button(down: down))
    }

    /// The bottom-right corner goes back in the focused app.
    func backTapped() {
        Haptics.tick()
        send(RemoteWire.action("back"))
    }
}

/// A transparent view that turns touches into frames for the recogniser, with the scroll rail
/// down the left edge and two corners on the right claimed before the recogniser sees them.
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

    private let cornerSlop = EdgeMetrics.slop

    private var padTouches: Set<ObjectIdentifier> = []
    private var railTouch: ObjectIdentifier?
    private var clickTouch: ObjectIdentifier?
    private var backTouch: (id: ObjectIdentifier, start: CGPoint, moved: Bool)?
    private var lastReportedSize: CGSize = .zero

    func isPadTouch(_ touch: UITouch) -> Bool { padTouches.contains(ObjectIdentifier(touch)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastReportedSize {
            lastReportedSize = bounds.size
            input?.surfaceSizeChanged(to: bounds.size)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let box = EdgeMetrics.corner
        for touch in touches {
            let point = touch.location(in: self)
            let id = ObjectIdentifier(touch)
            if point.x < EdgeMetrics.railHit, railTouch == nil {
                railTouch = id
                input?.railBegan(at: point.y)
            } else if point.x > bounds.width - box, point.y < box, clickTouch == nil {
                clickTouch = id
                input?.corner(down: true)
            } else if point.x > bounds.width - box, point.y > bounds.height - box, backTouch == nil {
                backTouch = (id, point, false)
                input?.backPressed = true
            } else {
                padTouches.insert(id)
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
            } else if var back = backTouch, back.id == id,
                      hypot(point.x - back.start.x, point.y - back.start.y) > cornerSlop {
                back.moved = true
                backTouch = back
                input?.backPressed = false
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
            } else if id == clickTouch {
                clickTouch = nil
                input?.corner(down: false)
            } else if let back = backTouch, back.id == id {
                backTouch = nil
                input?.backPressed = false
                if tapped && !back.moved { input?.backTapped() }
            } else {
                padTouches.remove(id)
            }
        }
    }
}
