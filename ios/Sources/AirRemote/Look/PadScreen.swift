import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Where the link stands, as the pad shows it.
public enum LinkLook: Equatable, Sendable {
    case connected(String)
    /// Looking for the Flip, with the reason it hasn't answered if one is known.
    case looking(title: String, detail: String, canOpenSettings: Bool)
}

/// What the screen shows. Everything is a value: the app fills it from the link, and the Mac's
/// pictures of the screens fill it by hand.
public struct PadModel {
    public var link: LinkLook
    public var state: RemoteState
    public var mode: PointerMode
    public var typing: Bool
    public var railActive = false
    /// The corners under a thumb.
    public var corners: Set<PadCorner> = []
    public var menuOpen = false
    /// Each app's icon, by package, as the Flip sent them.
    public var icons: [String: CGImage] = [:]
    /// Home, for the APPS tab, and its round icons by package.
    public var home = HomeState()
    public var rounds: [String: CGImage] = [:]
    /// Fixed for the Mac's pictures; nil keeps Home's clock live.
    public var now: Date?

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
    /// Home held: head tracking on the glasses, on or off.
    case homeHeld
    /// Home tapped twice: the desk back in front of you.
    case homeTwice
    case menu(Bool)
    case forget, openSettings
    /// A tap on an empty cell: Home on the glasses.
    case apps
    case panel(Int64, PanelAction)
    /// The arrows beside the miniature: the desk's page to the left (-1) or the right (1).
    case page(Int)
    /// The APPS tab's taps, each the cover's own call on the Flip.
    case launcher(HomeAction)
}

/// The remote: SuperAir's cover screen at iPhone size. GLASSES and the desk in miniature at the
/// top; TOUCHPAD, REMOTE and APPS with Home, Back and the keyboard; the pad, or Home on APPS.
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
            // Home takes the whole screen below the tabs: it is a page of its own, as on the glasses.
            if model.mode != .apps || !model.usable {
                VStack(spacing: 8) {
                    header
                    HStack(spacing: 0) {
                        pageArrow(-1)
                        Miniature(apps: model.state.apps, icons: model.icons, enabled: model.usable,
                                  page: model.state.page) { event in
                            send(event)
                        }
                        pageArrow(1)
                    }
                    .frame(height: 96)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            tabs
            if model.mode == .apps && model.usable {
                AppsScreen(home: model.home, rounds: model.rounds, now: model.now,
                           send: { send(.launcher($0)) }, opened: { send(.mode(.touchpad)) },
                           remote: { send(.menu(true)) })
                    .frame(maxHeight: .infinity)
            } else {
                pad.frame(maxHeight: .infinity)
            }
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
            if model.usable {
                // The page in view, and a dot for each page.
                Caps(model.state.pageName, size: 10, tracking: 2, color: Look.accent)
                    .lineLimit(1).frame(maxWidth: 110, alignment: .trailing).padding(.trailing, 8)
                ForEach(0..<max(model.state.pages, 1), id: \.self) { i in
                    Circle().fill(i == model.state.page ? Look.accent : i >= 3 ? Look.inkDim : Look.inkFaint)
                        .frame(width: i == model.state.page ? 6 : 4, height: i == model.state.page ? 6 : 4)
                        .padding(.horizontal, 2)
                }
                Spacer().frame(width: 10)
            }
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

    /// Beside the miniature: the page to the left or the right, dim where there is none.
    private func pageArrow(_ by: Int) -> some View {
        let can = model.usable && (by < 0 ? model.state.page > 0 : model.state.page < model.state.pages - 1)
        return Button { send(.page(by)) } label: {
            Image(systemName: by < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Look.inkDim.opacity(can ? 1 : 0.25))
                .frame(width: 30)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!can)
        .accessibilityLabel(by < 0 ? "Page to the left" : "Page to the right")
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
            icon("house.fill", lit: model.state.home, hold: { send(.homeHeld) }, twice: { send(.homeTwice) }) {
                send(.home)
            }
            icon("chevron.left", lit: false) { send(.back) }
            icon(model.typing ? "keyboard.chevron.compact.down.fill" : "keyboard.fill", lit: model.typing) {
                send(.keyboard)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
        .disabled(!model.usable)
    }

    @ViewBuilder
    private func icon(_ symbol: String, lit: Bool, hold: (() -> Void)? = nil, twice: (() -> Void)? = nil,
                      action: @escaping () -> Void) -> some View {
        let glyph = Image(systemName: symbol)
            .font(.system(size: 21, weight: .bold))
            .foregroundStyle(lit ? Look.accent : model.usable ? Look.ink : Look.inkFaint)
            .frame(width: 48, height: 48)
            .contentShape(Rectangle())
        if let hold {
            // A tap and a hold, as the cover's Home: a Button would also fire on the hold's release.
            glyph
                .onTapGesture(count: 2) { (twice ?? action)() }
                .onTapGesture(perform: action)
                .onLongPressGesture(minimumDuration: 0.5, perform: hold)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Head tracking", hold)
        } else {
            Button(action: action) { glyph }.buttonStyle(.plain)
        }
    }

    // ------------------------------------------------------------------ the pad

    /// One surface for both: REMOTE is the touchpad too (a tap clicks, a finger moves the cursor),
    /// and pointing the phone moves it as well. Its two extra corners, CENTRE and MOVE, take the
    /// left edge's ends, and the rail runs between them.
    private var pad: some View {
        ZStack {
            Halftone(still: still)
            if model.usable {
                EdgeControls(railActive: model.railActive, pressed: model.corners,
                             leftCorners: model.mode == .remote, carrying: model.state.carrying)
                touchLayer
            } else {
                note
            }
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: model.typing ? 18 : 40,
                                          bottomTrailingRadius: model.typing ? 18 : 40, topTrailingRadius: 0,
                                          style: .continuous))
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

/// The desk, small: SuperAir's 6x3 grid, with each open app as a chip in its cells, worked as on
/// the cover. On an app: a tap focuses it, a second tap makes it fill the glasses (or puts it
/// back), a quick drag moves it, a hold and then a drag sizes it (its top-left corner stays, the
/// finger is the far corner), and a drag off the grid closes it. On an empty cell, a tap is Home.
public struct Miniature: View {
    public static let columns = 6
    public static let rows = 3
    static let gap: CGFloat = 4
    /// Held this long without moving, a drag sizes instead of moving.
    static let holdTime: TimeInterval = 0.38
    /// A second tap this soon on the same app is a double tap.
    static let doubleTime: TimeInterval = 0.26

    /// The arrows beside it, which an app carried onto and held there goes over.
    static let arrowWidth: CGFloat = 30
    static let pageHold: TimeInterval = 0.45
    static let gridPages = ["Left", "Home", "Right"]

    var apps: [RemoteState.App]
    var icons: [String: CGImage]
    var enabled: Bool
    /// The desk's page in view: the grid pages are 0 to 2, fullscreen apps' pages after.
    var page: Int
    var send: (PadEvent) -> Void

    public init(apps: [RemoteState.App], icons: [String: CGImage] = [:], enabled: Bool = true, page: Int = 1,
                send: @escaping (PadEvent) -> Void = { _ in }) {
        self.apps = apps
        self.icons = icons
        self.enabled = enabled
        self.page = page
        self.send = send
    }

    private enum Mode { case undecided, moving, sizing }

    private struct Press {
        var start: Date
        var at: CGPoint
        var app: RemoteState.App?
        var grab: (c: Int, r: Int)
        var mode: Mode = .undecided
        var closing = false
        var last: PanelAction?
        /// The arrow it is held on: -1, 1, or 0 for none.
        var side = 0
    }

    /// Where this phone last put an app, drawn at once rather than after the Flip's answer: the
    /// cover moves the chip under the finger, and so does this. Dropped once the Flip agrees, or
    /// after a moment if it did something else (a size that would not fit).
    private struct Kept { var x: Int, y: Int, w: Int, h: Int, since: Date }
    @State private var kept: [Int64: Kept] = [:]
    @State private var press: Press?
    @State private var lastTap: (id: Int64, at: Date)?
    @State private var pendingFocus: Task<Void, Never>?
    @State private var hint: String?
    @State private var arrowHold: Task<Void, Never>?

    public var body: some View {
        GeometryReader { geo in
            let cw = (geo.size.width - Self.gap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
            let ch = (geo.size.height - Self.gap * CGFloat(Self.rows - 1)) / CGFloat(Self.rows)
            ZStack(alignment: .topLeading) {
                ForEach(0..<Self.columns * Self.rows, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Look.edge, lineWidth: 1)
                        .frame(width: cw, height: ch)
                        .offset(x: CGFloat(i % Self.columns) * (cw + Self.gap), y: CGFloat(i / Self.columns) * (ch + Self.gap))
                }
                ForEach(shown) { app in
                    chip(app)
                        .frame(width: cw * CGFloat(app.w) + Self.gap * CGFloat(app.w - 1),
                               height: ch * CGFloat(app.h) + Self.gap * CGFloat(app.h - 1))
                        .offset(x: CGFloat(app.x) * (cw + Self.gap), y: CGFloat(app.y) * (ch + Self.gap))
                }
                if let hint {
                    Caps(hint, size: 12, tracking: 2, color: press?.closing == true ? Self.closeRed : Look.accent)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.85)))
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                }
            }
            // The whole grid, not only as far as its largest chip reaches from the corner: offsets
            // move what is drawn, not the stack's size, and touches outside its size never came.
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { changed($0, size: geo.size, cell: CGSize(width: cw + Self.gap, height: ch + Self.gap)) }
                .onEnded { _ in ended() })
            .allowsHitTesting(enabled)
        }
        .onChange(of: apps) { _, now in
            for app in now {
                if let k = kept[app.id], k.x == app.x, k.y == app.y, k.w == app.w, k.h == app.h,
                   press?.app?.id != app.id {
                    kept[app.id] = nil
                }
            }
        }
    }

    /// The apps as drawn: the Flip's, with what this phone has just done to them.
    private var shown: [RemoteState.App] {
        apps.map { app in
            guard let k = kept[app.id] else { return app }
            var a = app
            a.x = k.x; a.y = k.y; a.w = k.w; a.h = k.h
            return a
        }
    }

    private func keep(_ app: RemoteState.App, x: Int? = nil, y: Int? = nil, w: Int? = nil, h: Int? = nil) {
        let k = kept[app.id]
        kept[app.id] = Kept(x: x ?? k?.x ?? app.x, y: y ?? k?.y ?? app.y, w: w ?? k?.w ?? app.w,
                            h: h ?? k?.h ?? app.h, since: Date())
    }

    /// Let go: what was drawn gives way to the Flip's own state if it has not caught up shortly.
    private func settle(_ id: Int64) {
        guard let since = kept[id]?.since else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            if kept[id]?.since == since { kept[id] = nil }
        }
    }

    static let closeRed = Color(red: 0xEF / 255, green: 0x6A / 255, blue: 0x5A / 255)

    private func chip(_ app: RemoteState.App) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let lifted = press?.app?.id == app.id && press?.mode != .undecided
        let doomed = lifted && press?.closing == true
        return ZStack {
            shape.fill(doomed ? Color(red: 0x3A / 255, green: 0x17 / 255, blue: 0x14 / 255) : Look.chip)
            shape.strokeBorder(doomed ? Self.closeRed : app.focused || lifted ? Look.accent : Look.edge,
                               lineWidth: lifted ? 2 : 1)
            // The bar along the top, as TheHud marks what is on the glasses.
            Capsule().fill(app.focused ? Look.accent : Look.inkFaint).frame(height: 2.5).padding(.horizontal, 6)
                .frame(maxHeight: .infinity, alignment: .top)
            if let icon = icons[app.pkg] {
                Image(decorative: icon, scale: 1).resizable().interpolation(.high)
                    .frame(width: app.h > 1 ? 28 : 20, height: app.h > 1 ? 28 : 20)
            } else {
                Circle().fill(Color(white: 0x2A / 255)).frame(width: app.h > 1 ? 28 : 20, height: app.h > 1 ? 28 : 20)
            }
            if app.full {
                Caps("Full", size: 8, tracking: 1.5, color: Look.accent)
                    .padding(.top, 6).padding(.trailing, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            if app.w > 1 {
                Caps(app.label, size: 8.5, tracking: 1, color: app.focused ? Look.ink : Look.inkDim)
                    .padding(.horizontal, 6).padding(.bottom, 4)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .opacity(doomed ? 0.45 : app.hidden ? 0.38 : 1)
    }

    private func cell(_ p: CGPoint, _ step: CGSize) -> (c: Int, r: Int) {
        (min(max(Int(p.x / step.width), 0), Self.columns - 1), min(max(Int(p.y / step.height), 0), Self.rows - 1))
    }

    private func app(at c: Int, _ r: Int) -> RemoteState.App? {
        shown.last { c >= $0.x && c < $0.x + $0.w && r >= $0.y && r < $0.y + $0.h }
    }

    private func changed(_ value: DragGesture.Value, size: CGSize, cell step: CGSize) {
        // A touch that began somewhere else is a new one: the last ended without iOS saying so (a
        // gesture it cancelled, a finger run off the screen's edge), and is let go of, or this one
        // would carry it on and never start its own hold.
        if let p = press, p.at != value.startLocation { abandon(p) }
        guard var p = press else {
            let (c, r) = cell(value.startLocation, step)
            let under = app(at: c, r)
            press = Press(start: Date(), at: value.startLocation, app: under,
                          grab: (c - (under?.x ?? c), r - (under?.y ?? r)))
            // Held still past the hold time: it lifts to be sized, with a thud under the thumb.
            let started = press?.start
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.holdTime))
                // A fullscreen app is not sized: it fills its page.
                guard var p = press, p.start == started, p.mode == .undecided, let app = p.app, !app.full else { return }
                p.mode = .sizing
                p.last = .size(columns: app.w, rows: app.h)
                press = p
                Haptic.thud()
                send(.panel(app.id, .focus))
                hint = "\(app.w) × \(app.h)"
            }
            return
        }
        let travel = abs(value.location.x - p.at.x) + abs(value.location.y - p.at.y)
        if p.mode == .undecided {
            guard travel > 8, let app = p.app else { return }
            p.mode = .moving
            p.last = .place(column: app.x, row: app.y)
            Haptic.thud()
            send(.panel(app.id, .focus))
        }
        guard let app = p.app else { return }
        let (c, r) = cell(value.location, step)
        switch p.mode {
        case .sizing:
            let w = min(max(c - app.x + 1, 1), Self.columns - app.x)
            let h = min(max(r - app.y + 1, 1), Self.rows - app.y)
            if p.last != .size(columns: w, rows: h) {
                p.last = .size(columns: w, rows: h)
                Haptic.tick()
                keep(app, w: w, h: h)
                send(.panel(app.id, .size(columns: w, rows: h)))
            }
            hint = "\(w) × \(h)"
        case .moving:
            let outside: CGFloat = 22
            let at = value.location
            let within = at.y >= -outside && at.y <= size.height + outside
            // Past an arrow is off the side: the phone's edge is only a little beyond it.
            let off = !within || at.x < -Self.arrowWidth || at.x > size.width + Self.arrowWidth
            var over = off || app.full ? 0 : at.x < 0 ? -1 : at.x > size.width ? 1 : 0
            if page >= Self.gridPages.count || !Self.gridPages.indices.contains(page + over) { over = 0 }
            if over != p.side {
                p.side = over
                arrowHold?.cancel()
                if over != 0 { Haptic.tick(); holdOnArrow(app.id, over, started: p.start) }
            }
            if off != p.closing { p.closing = off; Haptic.tick() }
            hint = off ? "Release to close" : over != 0 ? "To \(Self.gridPages[page + over])" : nil
            if !off && over == 0 && !app.full {
                let column = min(max(c - p.grab.c, 0), Self.columns - app.w)
                let row = min(max(r - p.grab.r, 0), Self.rows - app.h)
                if p.last != .place(column: column, row: row) {
                    p.last = .place(column: column, row: row)
                    Haptic.tick()
                    keep(app, x: column, y: row)
                    send(.panel(app.id, .place(column: column, row: row)))
                }
            }
        case .undecided:
            break
        }
        press = p
    }

    /// Held on an arrow long enough: the app goes over to that page, and on again after another wait.
    private func holdOnArrow(_ id: Int64, _ side: Int, started: Date) {
        arrowHold = Task { @MainActor in
            var at = page
            while true {
                try? await Task.sleep(for: .seconds(Self.pageHold))
                guard !Task.isCancelled, let p = press, p.start == started, p.side == side,
                      Self.gridPages.indices.contains(at + side) else { return }
                Haptic.thud()
                send(.panel(id, .turn(by: side)))
                at += side
                hint = Self.gridPages.indices.contains(at + side) ? "To \(Self.gridPages[at + side])" : nil
            }
        }
    }

    /// A press that ended without an end: nothing it was doing is done.
    private func abandon(_ p: Press) {
        arrowHold?.cancel()
        press = nil
        hint = nil
        if let id = p.app?.id { settle(id) }
    }

    private func ended() {
        arrowHold?.cancel()
        guard let p = press else { return }
        press = nil
        hint = nil
        if let id = p.app?.id { settle(id) }
        switch p.mode {
        case .undecided:
            Haptic.tick()
            guard let app = p.app else {
                send(.apps)
                return
            }
            // A second tap soon after, on the same app: fullscreen on the glasses, or back.
            if let last = lastTap, last.id == app.id, Date().timeIntervalSince(last.at) < Self.doubleTime {
                pendingFocus?.cancel()
                lastTap = nil
                Haptic.thud()
                send(.panel(app.id, .full))
                return
            }
            lastTap = (app.id, Date())
            pendingFocus?.cancel()
            pendingFocus = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.doubleTime))
                guard !Task.isCancelled else { return }
                send(.panel(app.id, .tap))
            }
        case .moving where p.closing:
            if let app = p.app {
                Haptic.thud()
                send(.panel(app.id, .close))
            }
        default:
            break
        }
    }
}

/// The phone's taps under the thumb, kept ready so the first one lands with the touch. Nothing on
/// a Mac.
@MainActor
enum Haptic {
    #if os(iOS)
    private static let light: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .light); g.prepare(); return g
    }()
    private static let medium: UIImpactFeedbackGenerator = {
        let g = UIImpactFeedbackGenerator(style: .medium); g.prepare(); return g
    }()
    #endif

    static func tick() {
        #if os(iOS)
        light.impactOccurred()
        light.prepare()
        #endif
    }

    static func thud() {
        #if os(iOS)
        medium.impactOccurred()
        medium.prepare()
        #endif
    }
}
