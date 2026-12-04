import SwiftUI
import AirRemote

/// The remote: what is on the glasses at the top, the pad in the middle, Home and the keyboard
/// at the bottom. TOUCHPAD and REMOTE are the cover's two pads.
struct PadView: View {
    @EnvironmentObject private var remote: Remote
    @Environment(\.scenePhase) private var phase
    @StateObject private var pad = PadInput()
    @StateObject private var buttons = RemoteButtons()
    @AppStorage("mode") private var mode: PointerMode = .touchpad
    @State private var typing = false
    @State private var confirmForget = false

    var body: some View {
        VStack(spacing: 12) {
            header
            if let problem = remote.problem, !remote.connected { banner(problem) }
            if remote.connected { GlassesMap(state: remote.state) }
            modes
            Group {
                switch mode {
                case .touchpad: TrackpadSurface(input: pad)
                case .remote: RemotePad(buttons: buttons, carrying: remote.state.carrying)
                }
            }
            .frame(maxHeight: .infinity)
            .opacity(remote.connected ? 1 : 0.4)
            .allowsHitTesting(remote.connected)
            bottom
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(KeyboardProxy(active: $typing, send: remote.send).frame(width: 1, height: 1).opacity(0))
        .onAppear {
            pad.attach(remote)
            buttons.attach(remote)
            updateMotion()
        }
        .onChange(of: mode) { _, _ in updateMotion() }
        .onChange(of: phase) { _, _ in updateMotion() }
        .onChange(of: remote.connected) { _, _ in updateMotion() }
        // Home asks for typing (search, renaming): the keyboard comes up by itself.
        .onChange(of: remote.state.typing) { _, now in typing = now }
        .onDisappear { buttons.stop() }
        .confirmationDialog("Forget \(remote.flipName)?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { remote.forget() }
        } message: {
            Text("To use the remote again, scan the code on the Flip's cover.")
        }
    }

    /// The gyroscope runs only while it is being used to point.
    private func updateMotion() {
        if mode == .remote, remote.connected, phase == .active {
            buttons.motion.start()
        } else {
            buttons.stop()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(dotColor).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Caps(remote.connected ? remote.flipName : "SuperAir", size: 14)
                Text(statusText).font(Theme.font(12, .semibold)).foregroundStyle(Theme.inkDim)
            }
            Spacer()
            Menu {
                Button("Forget this Flip", systemImage: "xmark.circle", role: .destructive) { confirmForget = true }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.ink)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
        }
    }

    private var dotColor: Color {
        switch remote.status {
        case .connected: remote.state.glasses ? Theme.accent : Theme.inkDim
        case .connecting: Theme.inkFaint
        default: Color(red: 0.94, green: 0.42, blue: 0.35)
        }
    }

    private var statusText: String {
        switch remote.status {
        case .connected:
            if !remote.state.glasses { return "Connected · the glasses aren't plugged in" }
            let n = remote.state.apps.count
            return remote.state.home ? "Connected · Home" : "Connected · \(n) app\(n == 1 ? "" : "s") open"
        case .connecting: return "Looking for the Flip…"
        case .refused: return "The Flip refused this iPhone"
        default: return "Not connected"
        }
    }

    private func banner(_ problem: RemoteLink.Problem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Caps(problem.title, size: 11, color: Theme.accent)
            Text(problem.detail).font(Theme.font(12, .semibold)).foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.accent.opacity(0.5), lineWidth: 1))
    }

    private var modes: some View {
        HStack(spacing: 6) {
            ForEach(PointerMode.allCases, id: \.self) { m in
                Button {
                    mode = m
                    Haptics.tick()
                } label: {
                    Caps(m.title, size: 11, color: mode == m ? .black : Theme.inkDim)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(Capsule().fill(mode == m ? Theme.accent : Color.clear))
                }
            }
        }
        .padding(4)
        .background(Capsule().fill(Theme.card))
        .overlay(Capsule().stroke(Theme.edge, lineWidth: 1))
    }

    private var bottom: some View {
        HStack(spacing: 10) {
            pill(remote.state.home && !remote.state.apps.isEmpty ? "Apps" : "Home", lit: remote.state.home) {
                remote.send(RemoteWire.action("home"))
            }
            pill("Back") { remote.send(RemoteWire.action("back")) }
            pill(typing ? "Done" : "Keyboard", lit: typing) { typing.toggle() }
        }
        .disabled(!remote.connected)
        .opacity(remote.connected ? 1 : 0.4)
    }

    private func pill(_ title: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tick()
            action()
        } label: {
            Caps(title, size: 11, color: lit ? Theme.accent : Theme.ink)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(Capsule().fill(Color.white.opacity(lit ? 0.18 : 0.12)))
        }
    }
}

/// The glasses in miniature: SuperAir's grid, with each open app in its cells and the focused one
/// in gold.
struct GlassesMap: View {
    let state: RemoteState

    var body: some View {
        let columns = max(6, state.apps.map { $0.x + $0.w }.max() ?? 0)
        let rows = max(3, state.apps.map { $0.y + $0.h }.max() ?? 0)
        GeometryReader { geo in
            let cw = geo.size.width / CGFloat(columns), ch = geo.size.height / CGFloat(rows)
            ZStack(alignment: .topLeading) {
                ForEach(0..<columns * rows, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 5).stroke(Theme.edge, lineWidth: 1)
                        .frame(width: cw - 4, height: ch - 4)
                        .offset(x: CGFloat(i % columns) * cw + 2, y: CGFloat(i / columns) * ch + 2)
                }
                ForEach(state.apps) { app in
                    ZStack {
                        RoundedRectangle(cornerRadius: 7).fill(app.focused ? Theme.accent : Color.white.opacity(0.16))
                        Text(app.label.uppercased())
                            .font(Theme.font(9)).tracking(1)
                            .foregroundStyle(app.focused ? .black : Theme.ink)
                            .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 4)
                    }
                    .frame(width: CGFloat(app.w) * cw - 4, height: CGFloat(app.h) * ch - 4)
                    .offset(x: CGFloat(app.x) * cw + 2, y: CGFloat(app.y) * ch + 2)
                }
                if !state.glasses || state.home || state.apps.isEmpty {
                    Caps(!state.glasses ? "Glasses unplugged" : state.home ? "Home" : "No apps open",
                         size: 10, color: Theme.inkDim)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .aspectRatio(CGFloat(columns) / CGFloat(rows) * 1.35, contentMode: .fit)
        .frame(maxHeight: 110)
        .frame(maxWidth: .infinity)
    }
}
