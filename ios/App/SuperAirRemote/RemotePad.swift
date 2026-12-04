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
