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

/// Remote's buttons, as on the cover: point the iPhone to aim, and press.
@MainActor
final class RemoteButtons: ObservableObject {
    enum Zone: Hashable { case click, scroll, right, centre, move }

    @Published private(set) var pressed: Set<Zone> = []
    let motion = RemoteMotion()
    private let rail = ScrollRail()
    private var dragTimer: Timer?
    private var dragging = false
    private weak var remote: Remote?

    init() {
        motion.onMove = { [weak self] dx, dy in self?.remote?.send(RemoteWire.air(dx: dx, dy: dy)) }
    }

    func attach(_ remote: Remote) { self.remote = remote }

    func began(_ zone: Zone, at y: CGFloat) {
        guard !pressed.contains(zone) else { return }
        pressed.insert(zone)
        Haptics.tick()
        switch zone {
        case .click:
            // A press is a click; held, it becomes the button down, and pointing drags.
            motion.hold(for: 0.18)
            dragTimer?.invalidate()
            dragTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.pressed.contains(.click) else { return }
                    self.dragging = true
                    self.motion.release()
                    Haptics.thud()
                    self.send(RemoteWire.button(down: true))
                }
            }
        case .scroll:
            // Still while scrolling: the page moves, not the cursor.
            motion.hold(for: 600)
            rail.begin(at: y)
        case .right, .centre, .move:
            motion.hold(for: 0.18)
        }
    }

    func moved(_ zone: Zone, to y: CGFloat) {
        guard zone == .scroll, let ticks = rail.move(to: y) else { return }
        send(RemoteWire.rail(ticks))
    }

    func ended(_ zone: Zone) {
        guard pressed.remove(zone) != nil else { return }
        switch zone {
        case .click:
            dragTimer?.invalidate()
            if dragging {
                dragging = false
                send(RemoteWire.button(down: false))
            } else {
                send(RemoteWire.message(for: .tapClick))
            }
        case .scroll:
            rail.end()
            motion.release()
        case .right: send(RemoteWire.message(for: .rightClick))
        case .centre: send(RemoteWire.centre())
        case .move: send(RemoteWire.action("move"))
        }
    }

    /// Leaving REMOTE, or the app: nothing stays pressed on the Flip.
    func stop() {
        motion.stop()
        dragTimer?.invalidate()
        if dragging { send(RemoteWire.button(down: false)) }
        dragging = false
        rail.end()
        pressed = []
    }

    private func send(_ message: [String: Any]) { remote?.send(message) }
}

/// The REMOTE pad: a big CLICK, the SCROLL strip beside it, and RIGHT, CENTRE and MOVE below.
struct RemotePad: View {
    @ObservedObject var buttons: RemoteButtons
    let carrying: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                zone(.click, "Click", hint: "Hold to drag")
                zone(.scroll, "Scroll", hint: "Slide").frame(width: 86)
            }
            HStack(spacing: 10) {
                zone(.right, "Right")
                zone(.centre, "Centre")
                zone(.move, carrying ? "Drop" : "Move", lit: carrying)
            }
            .frame(height: 96)
        }
    }

    private func zone(_ zone: RemoteButtons.Zone, _ title: String, hint: String? = nil, lit: Bool = false) -> some View {
        let down = buttons.pressed.contains(zone)
        return ZStack {
            RoundedRectangle(cornerRadius: 22)
                .fill(down ? Theme.accent.opacity(0.35) : lit ? Theme.accent.opacity(0.18) : Theme.card)
            RoundedRectangle(cornerRadius: 22).stroke(down || lit ? Theme.accent : Theme.edge, lineWidth: 1)
            VStack(spacing: 6) {
                Caps(title, size: 13, color: down || lit ? Theme.accent : Theme.ink)
                if let hint { Text(hint).font(Theme.font(11, .semibold)).foregroundStyle(Theme.inkFaint) }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if buttons.pressed.contains(zone) {
                        buttons.moved(zone, to: value.location.y)
                    } else {
                        buttons.began(zone, at: value.location.y)
                    }
                }
                .onEnded { _ in buttons.ended(zone) }
        )
    }
}
