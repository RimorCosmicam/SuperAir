import SwiftUI
import AirRemote

/// The remote, drawn by the package's `PadScreen` (the cover's own design at iPhone size) and
/// worked from here: the touchpad's engine, the gyroscope, the keyboard and the link.
struct PadView: View {
    @EnvironmentObject private var remote: Remote
    @Environment(\.scenePhase) private var phase
    @StateObject private var pad = PadInput()
    @StateObject private var buttons = RemoteButtons()
    @AppStorage("mode") private var mode: PointerMode = .touchpad
    @State private var typing = false
    @State private var menuOpen = false

    var body: some View {
        PadScreen(model: model, send: handle) {
            TrackpadTouchHost(input: pad)
        }
        .background(KeyboardProxy(active: $typing, send: remote.send).frame(width: 1, height: 1).opacity(0))
        .onAppear {
            pad.attach(remote)
            buttons.attach(remote)
            updateMotion()
        }
        .onChange(of: mode) { _, _ in updateMotion() }
        .onChange(of: phase) { _, _ in updateMotion() }
        .onChange(of: model.usable) { _, _ in updateMotion() }
        // Home asks for typing (search, a folder's name): the keyboard comes up by itself.
        .onChange(of: remote.state.typing) { _, now in typing = now }
        .onDisappear { buttons.stop() }
    }

    private var model: PadModel {
        var model = PadModel(link: link, state: remote.state, mode: mode, typing: typing)
        model.railActive = pad.railActive
        model.clickPressed = pad.cornerPressed
        model.backPressed = pad.backPressed
        model.pressed = buttons.pressed
        model.menuOpen = menuOpen
        return model
    }

    private var link: LinkLook {
        if case let .connected(name) = remote.status { return .connected(name) }
        if let problem = remote.problem {
            return .looking(title: problem.title, detail: problem.detail,
                            canOpenSettings: problem == .localNetworkOff)
        }
        return .looking(title: "Looking for the Flip",
                        detail: "Both phones need the same Wi-Fi, with SuperAir running on the Flip.",
                        canOpenSettings: false)
    }

    private func handle(_ event: PadEvent) {
        switch event {
        case let .mode(new):
            Haptics.tick()
            mode = new
        case .home:
            Haptics.tick()
            remote.send(RemoteWire.action("home"))
        case .back:
            Haptics.tick()
            remote.send(RemoteWire.action("back"))
        case .keyboard:
            Haptics.tick()
            typing.toggle()
        case let .menu(open):
            menuOpen = open
        case .forget:
            menuOpen = false
            buttons.stop()
            remote.forget()
        case .openSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case let .zone(zone, phase, y):
            buttons.touch(zone, phase, y: y)
        }
    }

    /// The gyroscope runs only while it is pointing the cursor.
    private func updateMotion() {
        if mode == .remote, model.usable, phase == .active {
            buttons.motion.start()
        } else {
            buttons.stop()
        }
    }
}
