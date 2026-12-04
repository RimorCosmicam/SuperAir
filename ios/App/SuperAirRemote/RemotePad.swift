import SwiftUI
import CoreMotion
import AirRemote

/// The gyroscope, for pointing the iPhone like a remote, from TheHud. Runs only while REMOTE is
/// the pad and the app is in front; the turning it reads becomes `air` moves on the glasses.
@MainActor
final class RemoteMotion {
    private let manager = CMMotionManager()
    private var lastTime: TimeInterval?
    var air = AirPointer()
    var onMove: ((Int, Int) -> Void)?

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        lastTime = nil
        air.release()
        manager.deviceMotionUpdateInterval = 1.0 / 100
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            MainActor.assumeIsolated { self?.take(motion) }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        lastTime = nil
    }

    /// Keeps the cursor still while a thumb presses: pressing shakes the phone, and a click should
    /// land where it was aimed.
    func hold(for seconds: TimeInterval) {
        air.hold(until: ProcessInfo.processInfo.systemUptime + seconds)
    }

    func release() { air.release() }

    private func take(_ motion: CMDeviceMotion) {
        defer { lastTime = motion.timestamp }
        guard let last = lastTime else { return }
        let r = motion.rotationRate, g = motion.gravity
        let step = air.step(rotation: SIMD3(r.x, r.y, r.z), gravity: SIMD3(g.x, g.y, g.z),
                            dt: motion.timestamp - last, now: ProcessInfo.processInfo.systemUptime)
        if step.dx != 0 || step.dy != 0 { onMove?(step.dx, step.dy) }
    }
}

/// Remote's cards, doing what the cover's do: CLICK is the button (down while held, so pointing
/// drags), the strip scrolls a notch every twenty points, RIGHT right-clicks when let go, CENTRE
/// and MOVE act as they are pressed. Each press holds the cursor still for a moment, because the
/// thumb shakes the phone and the click should land where it was aimed.
@MainActor
final class RemoteButtons: ObservableObject {
    @Published private(set) var pressed: Set<RemoteZone> = []
    let motion = RemoteMotion()
    private var scrollY: CGFloat = 0
    private var carry: CGFloat = 0
    private var buttonDown = false
    private weak var remote: Remote?

    init() {
        motion.onMove = { [weak self] dx, dy in self?.remote?.send(RemoteWire.air(dx: dx, dy: dy)) }
    }

    func attach(_ remote: Remote) { self.remote = remote }

    func touch(_ zone: RemoteZone, _ phase: ZonePhase, y: CGFloat) {
        switch phase {
        case .began where pressed.contains(zone), .moved: moved(zone, y)
        case .began: began(zone, y)
        case .ended: ended(zone)
        }
    }

    private func began(_ zone: RemoteZone, _ y: CGFloat) {
        pressed.insert(zone)
        Haptics.tick()
        switch zone {
        case .click:
            motion.hold(for: 0.18)
            buttonDown = true
            send(RemoteWire.button(down: true))
        case .scroll:
            // Still while scrolling: the page moves, not the cursor.
            motion.hold(for: 600)
            scrollY = y
            carry = 0
        case .right:
            motion.hold(for: 0.18)
        case .centre:
            motion.hold(for: 0.18)
            send(RemoteWire.centre())
        case .move:
            motion.hold(for: 0.18)
            send(RemoteWire.action("move"))
        }
    }

    private func moved(_ zone: RemoteZone, _ y: CGFloat) {
        guard zone == .scroll, pressed.contains(.scroll) else { return }
        carry += y - scrollY
        scrollY = y
        // Down the strip scrolls down the page, a notch every twenty points.
        while abs(carry) >= 20 {
            let notch = carry > 0 ? 1 : -1
            carry -= CGFloat(notch) * 20
            Haptics.tick()
            send(RemoteWire.rail(notch))
        }
    }

    private func ended(_ zone: RemoteZone) {
        guard pressed.remove(zone) != nil else { return }
        switch zone {
        case .click:
            buttonDown = false
            send(RemoteWire.button(down: false))
        case .scroll:
            motion.release()
        case .right:
            send(RemoteWire.message(for: .rightClick))
        case .centre, .move:
            break
        }
    }

    /// Leaving REMOTE, or the app: nothing stays pressed on the Flip.
    func stop() {
        motion.stop()
        if buttonDown { send(RemoteWire.button(down: false)) }
        buttonDown = false
        pressed = []
    }

    private func send(_ message: [String: Any]) { remote?.send(message) }
}
