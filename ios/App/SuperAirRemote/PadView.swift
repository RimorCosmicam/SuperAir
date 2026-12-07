import SwiftUI
import AirRemote

/// The remote, drawn by the package's `PadScreen` (the cover's own design at iPhone size) and
/// worked from here: the touchpad's engine, the gyroscope, the keyboard and the link.
struct PadView: View {
    @EnvironmentObject private var remote: Remote
    @Environment(\.scenePhase) private var phase
    @StateObject private var pad = PadInput()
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
            updateMotion()
        }
        .onChange(of: mode) { _, _ in updateMotion() }
        .onChange(of: phase) { _, _ in updateMotion() }
        .onChange(of: model.usable) { _, _ in updateMotion() }
        // Home asks for typing (search, a folder's name): the keyboard comes up by itself.
        .onChange(of: remote.state.typing) { _, now in typing = now }
        .onDisappear { pad.stop() }
    }

    private var model: PadModel {
        var model = PadModel(link: link, state: remote.state, mode: mode, typing: typing)
        model.railActive = pad.railActive
        model.corners = pad.corners
        model.menuOpen = menuOpen
        model.icons = remote.icons
        model.home = remote.home
        model.rounds = remote.rounds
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
            // APPS is Home: the glasses show it too, as when the cover's tab is chosen.
            if new == .apps { remote.send(RemoteWire.action("apps")) }
        case .home:
            Haptics.tick()
            remote.send(RemoteWire.action("home"))
        case .homeTwice:
            Haptics.thud()
            remote.send(RemoteWire.action("recenter"))
        case .homeHeld:
            Haptics.thud()
            remote.send(RemoteWire.action("head"))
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
            pad.stop()
            remote.forget()
        case .apps:
            // An empty cell of the miniature: Home, on the glasses and here.
            remote.send(RemoteWire.action("apps"))
            mode = .apps
        case let .launcher(action):
            remote.send(RemoteWire.home(action))
        case let .panel(id, action):
            remote.send(RemoteWire.panel(id, action))
        case let .page(by):
            Haptics.tick()
            remote.send(RemoteWire.action(by < 0 ? "prev" : "next"))
        case .openSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
    }

    /// The gyroscope runs only while it is pointing the cursor.
    private func updateMotion() {
        pad.remoteMode = mode == .remote
        if mode == .remote, model.usable, phase == .active {
            pad.motion.start()
        } else {
            pad.motion.stop()
        }
        if !model.usable || phase != .active || mode == .apps { pad.stop() }
    }
}
