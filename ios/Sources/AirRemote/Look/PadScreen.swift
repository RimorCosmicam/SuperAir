import SwiftUI

/// Where the link stands, as the pad shows it.
public enum LinkLook: Equatable, Sendable {
    case connected(String)
    /// Looking for the Flip, with the reason it hasn't answered if one is known.
    case looking(title: String, detail: String, canOpenSettings: Bool)
}

/// The Remote pad's zones, as on the cover.
public enum RemoteZone: Hashable, CaseIterable, Sendable { case click, scroll, right, centre, move }
public enum ZonePhase: Sendable { case began, moved, ended }

/// What the screen shows. Everything is a value: the app fills it from the link, and the Mac's
/// pictures of the screens fill it by hand.
public struct PadModel {
    public var link: LinkLook
    public var state: RemoteState
    public var mode: PointerMode
    public var typing: Bool
    public var railActive = false
    public var clickPressed = false
    public var backPressed = false
    public var pressed: Set<RemoteZone> = []
    public var menuOpen = false

    public init(link: LinkLook, state: RemoteState = RemoteState(), mode: PointerMode = .touchpad,
                typing: Bool = false) {
        self.link = link
        self.state = state
        self.mode = mode
        self.typing = typing
    }

    public var connected: Bool { if case .connected = link { true } else { false } }
    /// The pads work only with the Flip there and the glasses on it.
    public var usable: Bool { connected && state.glasses }
}

public enum PadEvent: Sendable {
    case mode(PointerMode)
    case home, back, keyboard
    case menu(Bool)
    case forget, openSettings
    case zone(RemoteZone, ZonePhase, CGFloat)
}

/// The remote: SuperAir's cover screen at iPhone size. GLASSES and the desk in miniature at the
/// top; TOUCHPAD and REMOTE with Home, Back and the keyboard; the pad.
public struct PadScreen<TouchLayer: View>: View {
    var model: PadModel
    var still: CGImage?
    var send: (PadEvent) -> Void
    var touchLayer: TouchLayer

    public init(model: PadModel, still: CGImage? = nil, send: @escaping (PadEvent) -> Void,
                @ViewBuilder touchLayer: () -> TouchLayer) {
        self.model = model
        self.still = still
        self.send = send
        self.touchLayer = touchLayer()
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                header
                Miniature(apps: model.state.apps).frame(height: 96)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            tabs
            pad.frame(maxHeight: .infinity)
        }
        .background(Color.black)
        .overlay(alignment: .top) { if model.menuOpen { menu } }
    }

    // ------------------------------------------------------------------ header

    private var header: some View {
        HStack(spacing: 0) {
            Caps("Glasses", size: 17, tracking: 4, color: Look.inkDim)
            // The dot is the glasses: lit while SuperAir is drawing on them.
            Circle().fill(model.usable ? Look.accent : Look.inkFaint).frame(width: 7, height: 7)
                .padding(.leading, 8)
            Spacer(minLength: 8)
            Caps(status, size: 10, tracking: 2, color: Look.inkFaint)
        }
        .frame(height: 28)
        .contentShape(Rectangle())
        .onTapGesture { send(.menu(true)) }
    }

    private var status: String {
        guard model.connected else { return "Looking" }
        guard model.state.glasses else { return "No glasses" }
        switch model.state.apps.count {
        case 0: return "Empty desk"
        case 1: return "1 app"
        case let n: return "\(n) apps"
        }
    }

    // ------------------------------------------------------------------ tabs

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(PointerMode.allCases, id: \.self) { mode in
                let on = mode == model.mode
                Button { send(.mode(mode)) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Caps(mode.title, size: 12, tracking: 2, color: on ? Look.ink : Look.inkFaint)
                        Capsule().fill(on ? Look.accent : .clear).frame(height: 2.5)
                    }
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            icon("house.fill", lit: model.state.home) { send(.home) }
            icon("chevron.left", lit: false) { send(.back) }
            icon(model.typing ? "keyboard.chevron.compact.down.fill" : "keyboard.fill", lit: model.typing) {
                send(.keyboard)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .disabled(!model.usable)
    }

    private func icon(_ symbol: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(lit ? Look.accent : model.usable ? Look.ink : Look.inkFaint)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // ------------------------------------------------------------------ the pad

    @ViewBuilder private var pad: some View {
        if model.usable && model.mode == .remote {
            RemoteTiles(pressed: model.pressed, carrying: model.state.carrying, still: still) { zone, phase, y in
                send(.zone(zone, phase, y))
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 10)
        } else {
            ZStack {
                Halftone(still: still)
                if model.usable {
                    EdgeControls(railActive: model.railActive, clickPressed: model.clickPressed,
                                 backPressed: model.backPressed)
                    touchLayer
                } else {
                    note
                }
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: model.typing ? 18 : 40,
                                              bottomTrailingRadius: model.typing ? 18 : 40, topTrailingRadius: 0,
                                              style: .continuous))
        }
    }

    /// What stands between the pad and working: the Flip not answering, or no glasses on it.
    private var note: some View {
        let (title, detail, settings): (String, String, Bool) = switch model.link {
        case let .looking(title, detail, canOpenSettings): (title, detail, canOpenSettings)
        case .connected: ("Connect the glasses", "Plug them into the Flip's USB-C port.", false)
        }
        return VStack(spacing: 6) {
            Caps(title, size: 14, tracking: 2.5)
            Detail(detail).multilineTextAlignment(.center)
            if settings {
                Button { send(.openSettings) } label: {
                    Caps("Open Settings", size: 14, tracking: 2.5, color: Look.accent).padding(.top, 12)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(24)
    }

    // ------------------------------------------------------------------ the command bar

    /// Mont's touch menu: full width, anchored to the top, a word a line, no title.
    private var menu: some View {
        VStack(alignment: .leading, spacing: 1) {
            if case let .connected(name) = model.link {
                row("Flip", value: name, color: Look.inkDim) {}
            }
            row("Forget this Flip", color: Look.danger) { send(.forget) }
            row("Close") { send(.menu(false)) }
        }
        .padding(.leading, 22)
        .padding(.trailing, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.surface)
        .background(Color.black.opacity(0.001).frame(height: 4000).onTapGesture { send(.menu(false)) },
                    alignment: .top)
    }

    private func row(_ title: String, value: String? = nil, color: Color = Look.ink,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Caps(title, size: 15, tracking: 0.5, color: color)
                Spacer()
                if let value { Caps(value, size: 11, tracking: 0.5, color: Look.inkDim) }
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The desk, small: SuperAir's 6x3 grid, with each open app as a chip in its cells. The bar along
/// a chip's top is gold on the focused app.
public struct Miniature: View {
    public static let columns = 6
    public static let rows = 3
    var apps: [RemoteState.App]

    public init(apps: [RemoteState.App]) { self.apps = apps }

    public var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 4
            let cw = (geo.size.width - gap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
            let ch = (geo.size.height - gap * CGFloat(Self.rows - 1)) / CGFloat(Self.rows)
            ZStack(alignment: .topLeading) {
                ForEach(0..<Self.columns * Self.rows, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Look.edge, lineWidth: 1)
                        .frame(width: cw, height: ch)
                        .offset(x: CGFloat(i % Self.columns) * (cw + gap), y: CGFloat(i / Self.columns) * (ch + gap))
                }
                ForEach(apps) { app in
                    chip(app)
                        .frame(width: cw * CGFloat(app.w) + gap * CGFloat(app.w - 1),
                               height: ch * CGFloat(app.h) + gap * CGFloat(app.h - 1))
                        .offset(x: CGFloat(app.x) * (cw + gap), y: CGFloat(app.y) * (ch + gap))
                }
            }
        }
    }

    private func chip(_ app: RemoteState.App) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack(alignment: .top) {
            shape.fill(Look.chip)
            shape.strokeBorder(app.focused ? Look.accent : Look.edge, lineWidth: 1)
            Capsule().fill(app.focused ? Look.accent : Look.inkFaint).frame(height: 2.5).padding(.horizontal, 6)
            Caps(app.label, size: 8.5, tracking: 1, color: app.focused ? Look.ink : Look.inkDim)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Point the phone and the cursor follows: the big card clicks (held, it drags), the strip
/// scrolls, RIGHT right-clicks, CENTRE puts the cursor in the middle, and MOVE picks up the app
/// under the cursor until it is pressed again. The cover's Remote, card for card.
public struct RemoteTiles: View {
    var pressed: Set<RemoteZone>
    var carrying: Bool
    var still: CGImage?
    var touch: (RemoteZone, ZonePhase, CGFloat) -> Void

    public init(pressed: Set<RemoteZone>, carrying: Bool, still: CGImage? = nil,
                touch: @escaping (RemoteZone, ZonePhase, CGFloat) -> Void) {
        self.pressed = pressed
        self.carrying = carrying
        self.still = still
        self.touch = touch
    }

    public var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                card(.click) {
                    Halftone(still: still)
                    VStack(spacing: 2) {
                        Caps("Click", size: 16, tracking: 3)
                        Detail("Point the phone · hold to drag", size: 11)
                    }
                }
                VStack(spacing: 8) {
                    card(.scroll) {
                        VStack {
                            Image(systemName: "chevron.up")
                            Spacer()
                            Caps("Scroll", size: 10, tracking: 2, color: Look.inkDim)
                            Spacer()
                            Image(systemName: "chevron.down")
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Look.inkFaint)
                        .padding(.vertical, 14)
                    }
                    card(.right) { Caps("Right", size: 10, tracking: 2, color: Look.inkDim) }
                        .frame(height: 80)
                }
                .frame(width: 80)
            }
            HStack(spacing: 8) {
                card(.centre) { labelled("scope", "Centre", Look.ink) }
                card(.move, fill: carrying ? Look.accent : Look.card) {
                    labelled("arrow.up.and.down.and.arrow.left.and.right", carrying ? "Drop" : "Move",
                             carrying ? .black : Look.ink)
                }
            }
            .frame(height: 64)
        }
    }

    private func labelled(_ symbol: String, _ title: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 17, weight: .bold))
            Caps(title, size: 12, tracking: 2.5, color: color)
        }
        .foregroundStyle(color)
    }

    private func card<Content: View>(_ zone: RemoteZone, fill: Color = Look.card,
                                     @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let down = pressed.contains(zone)
        return ZStack {
            shape.fill(fill)
            content()
            // Pressed lightens for the length of the press, and that is all: feedback, not state.
            shape.fill(Color.white.opacity(down ? 0.1 : 0))
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Look.edge, lineWidth: 1))
        .contentShape(shape)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in touch(zone, pressed.contains(zone) ? .moved : .began, value.location.y) }
            .onEnded { value in touch(zone, .ended, value.location.y) })
    }
}
