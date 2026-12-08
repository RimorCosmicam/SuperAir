import AppKit
import SwiftUI
import AirRemote

/// What the menu-bar desk draws: the Flip's desk as it last said, the icons for it, and the Mac's
/// windows, for the list the Mac App circle opens.
@MainActor
final class DeskModel: ObservableObject {
    @Published var connected = false
    @Published var state = RemoteState()
    @Published var icons: [String: CGImage] = [:]
    /// The Mac's own screen is on the glasses.
    @Published var macShown = false
    /// The ids of the Mac's windows on the glasses, on any page.
    @Published var macWindows: Set<Int> = []
    /// How many apps are on the desk, on every page.
    @Published var panels = 0
    /// Home as the cover shows it, while it is up on the glasses, and its round icons.
    @Published var home = HomeState()
    @Published var rounds: [String: CGImage] = [:]
    /// The weather's code (WMO, as the Flip has it) and whether it is day; -1 for none.
    @Published var weatherCode = -1
    @Published var day = true
    /// Round icons asked for and not come yet.
    var askedRounds = Set<String>()
    /// Asks the Flip for round icons Home draws and this Mac has not got.
    var askRounds: ([String]) -> Void = { _ in }

    /// The Mac's windows, front to back, while the Mac App list is open.
    @Published var windows: [MacWindow] = []
    @Published var listing = false

    struct MacWindow: Equatable, Identifiable {
        var id: Int
        var pid: Int32
        var app: String
        var title: String
        var bundle: String
    }

    var usable: Bool { connected && state.glasses }

    func received(_ o: [String: Any]) {
        switch o["t"] as? String {
        case "state":
            state = RemoteState(o)
            macShown = o["macShown"] as? Bool ?? false
            macWindows = Set(o["macWindows"] as? [Int] ?? [])
            panels = o["panels"] as? Int ?? state.apps.count
            // The Mac's windows carry the Mac app's own icon, drawn here.
            for app in state.apps where app.pkg.hasPrefix("mac:") && icons[app.pkg] == nil {
                if let image = Self.appIcon(bundle: String(app.pkg.dropFirst(4))) { icons[app.pkg] = image }
            }
        case "home":
            home = HomeState(o)
            weatherCode = o["weatherCode"] as? Int ?? -1
            day = o["day"] as? Bool ?? true
            let missing = home.packages.subtracting(rounds.keys).subtracting(askedRounds).filter { !$0.isEmpty }
            if !missing.isEmpty {
                askedRounds.formUnion(missing)
                askRounds(missing.sorted())
            }
        case "icon", "round":
            guard let pkg = o["pkg"] as? String, let png = (o["png"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
            if o["t"] as? String == "round" { rounds[pkg] = image } else { icons[pkg] = image }
        default:
            break
        }
    }

    static func appIcon(bundle: String) -> CGImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        var rect = CGRect(x: 0, y: 0, width: 96, height: 96)
        return NSWorkspace.shared.icon(forFile: url.path).cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// The Mac's ordinary windows, front to back, as Home's list of them on the glasses has them.
    static func windowList() -> [MacWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? Int,
                  let bounds = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) >= 120, (bounds["Height"] ?? 0) >= 80,
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return nil }
            return MacWindow(id: id, pid: pid, app: app.localizedName ?? w[kCGWindowOwnerName as String] as? String ?? "App",
                             title: w[kCGWindowName as String] as? String ?? "", bundle: app.bundleIdentifier ?? "")
        }
    }
}

/// What the menu-bar desk can do.
enum DeskEvent {
    case desk(PadEvent)
    case macScreen, macApp, home, menu
    /// Home's taps, each the cover's own call on the Flip.
    case launcher(HomeAction)
    /// Home's Desk, Mac and Mac windows tools.
    case tool(GlassesHome.Tool)
    /// Typing into Home's search.
    case key(GlassesHome.Key)
    /// A window picked in the Mac App list: onto the glasses, or off them.
    case window(DeskModel.MacWindow)
    /// The mouse onto a window's row, or off it: the window shown where it is on the Mac.
    case hover(DeskModel.MacWindow, Bool)
}

/// The desk in miniature, as the iPhone's remote and the Flip's cover draw it: the page's name and
/// dots, the grid with its arrows, and under it three circles: the Mac's screen, the app in front
/// on the Mac, and Home on the glasses.
struct DeskPanel: View {
    @ObservedObject var model: DeskModel
    var send: (DeskEvent) -> Void

    static let width: CGFloat = 420

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.usable && model.state.home {
                // Home up on the glasses: Home here, as the iPhone's APPS tab has it, to open things from.
                GlassesHome(home: model.home, rounds: model.rounds, weatherCode: model.weatherCode, day: model.day,
                            macShown: model.macShown,
                            deskEmpty: model.panels == 0, listing: model.listing,
                            send: { send(.launcher($0)) }, tool: { send(.tool($0)) }, key: { send(.key($0)) })
                    .frame(height: 380)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                HStack(spacing: 0) {
                    pageArrow(-1)
                    Miniature(apps: model.state.apps, icons: model.icons, enabled: model.usable, page: model.state.page) {
                        send(.desk($0))
                    }
                    pageArrow(1)
                }
                .frame(height: 110)
                .overlay { if !model.usable { note } }
            }
            circles.padding(.top, 14)
            if model.listing { windowList.padding(.top, 12) }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(width: Self.width)
        .background(Color.black)
    }

    // ------------------------------------------------------------------ header

    private var header: some View {
        HStack(spacing: 0) {
            Caps("Glasses", size: 15, tracking: 4, color: Look.inkDim)
            Circle().fill(model.usable ? Look.accent : Look.inkFaint).frame(width: 7, height: 7).padding(.leading, 8)
            Spacer(minLength: 8)
            if model.usable {
                Caps(model.state.pageName, size: 10, tracking: 2, color: Look.accent)
                    .lineLimit(1).frame(maxWidth: 130, alignment: .trailing).padding(.trailing, 8)
                ForEach(0..<max(model.state.pages, 1), id: \.self) { i in
                    Circle().fill(i == model.state.page ? Look.accent : i >= 3 ? Look.inkDim : Look.inkFaint)
                        .frame(width: i == model.state.page ? 6 : 4, height: i == model.state.page ? 6 : 4)
                        .padding(.horizontal, 2)
                }
            }
            // The rest of the menu: sound, permissions, pairing, quit.
            Button { send(.menu) } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(Look.inkDim)
                    .frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)
            .accessibilityLabel("More")
        }
        .frame(height: 32)
    }

    private var note: some View {
        Caps(model.connected ? "No glasses" : "Looking for the Flip", size: 11, tracking: 2, color: Look.inkDim)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.85)))
            .allowsHitTesting(false)
    }

    private func pageArrow(_ by: Int) -> some View {
        let can = model.usable && (by < 0 ? model.state.page > 0 : model.state.page < model.state.pages - 1)
        return Button { send(.desk(.page(by))) } label: {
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

    // ------------------------------------------------------------------ the circles

    private var circles: some View {
        HStack(alignment: .top, spacing: 0) {
            circle("Mac Screen", symbol: "display", lit: model.macShown, can: model.usable) { send(.macScreen) }
            circle("Mac App", symbol: "macwindow", lit: model.listing, can: model.usable) { send(.macApp) }
            circle("Home", symbol: "house.fill", lit: model.state.home, can: model.usable) { send(.home) }
        }
    }

    private func circle(_ title: String, symbol: String, lit: Bool, can: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    Circle().fill(Look.chip)
                    Circle().strokeBorder(lit ? Look.accent : Look.edge, lineWidth: lit ? 2 : 1)
                    Image(systemName: symbol).font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(lit ? Look.accent : Look.ink)
                }
                .frame(width: 52, height: 52)
                Caps(title, size: 9, tracking: 1.5, color: lit ? Look.accent : Look.inkDim)
                    .frame(maxWidth: 110)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .opacity(can ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .disabled(!can)
    }
}

extension DeskPanel {
    // ------------------------------------------------------------------ the Mac App list

    /// The Mac's windows, each a row: its app's icon, the app and the window's title. Gold while
    /// it is on the glasses; a click puts it there, or takes it off.
    var windowList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Caps("Mac windows", size: 10, tracking: 2, color: Look.inkFaint).padding(.leading, 6).padding(.bottom, 6)
            if model.windows.isEmpty {
                Detail("No windows open on the Mac", size: 12, color: Look.inkFaint).padding(6)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.windows) { window in windowRow(window) }
                    }
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func windowRow(_ window: DeskModel.MacWindow) -> some View {
        let on = model.macWindows.contains(window.id)
        return Button { send(.window(window)) } label: {
            HStack(spacing: 10) {
                if let icon = model.icons["mac:\(window.bundle)"] {
                    Image(decorative: icon, scale: 1).resizable().interpolation(.high).frame(width: 26, height: 26)
                } else {
                    Circle().fill(Color(white: 0x2A / 255)).frame(width: 26, height: 26)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Caps(window.app, size: 10, tracking: 1.5, color: on ? Look.accent : Look.ink)
                    if !window.title.isEmpty {
                        Text(window.title).font(Look.mont(11, .semibold)).foregroundStyle(Look.inkDim).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if on { Circle().fill(Look.accent).frame(width: 6, height: 6) }
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Look.chip : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(on ? Look.accent : Look.edge, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in send(.hover(window, inside)) }
    }

    /// A picture of the desk, for checking it without a Flip: two Flip apps and a Mac window.
    @MainActor static func shot(to url: URL, home: Bool = false) -> Bool {
        let model = DeskModel()
        model.connected = true
        var o: [String: Any] = ["t": "state", "glasses": true, "home": false, "page": 1, "pages": 4, "pageName": "Home",
                                "macShown": true, "macWindows": [7]]
        o["apps"] = [
            ["id": 1, "label": "MacBook", "pkg": "dev.superair.mac", "focused": true, "x": 1, "y": 0, "w": 4, "h": 3],
            ["id": 2, "label": "Safari", "pkg": "mac:com.apple.Safari", "x": 5, "y": 0, "w": 1, "h": 2],
            ["id": 3, "label": "Spotify", "pkg": "com.spotify.music", "x": 0, "y": 1, "w": 1, "h": 1],
        ]
        o["home"] = home
        model.received(o)
        if home {
            var h = HomeState()
            for (pkg, label) in [("chrome", "Chrome"), ("maps", "Maps"), ("music", "Music"), ("camera", "Camera"),
                                 ("settings", "Settings"), ("youtube", "YouTube"), ("whatsapp", "WhatsApp")] {
                h.apps["\(pkg)/.Main"] = HomeState.App(label: label, pkg: pkg)
            }
            let some = ["chrome/.Main", "maps/.Main", "music/.Main", "camera/.Main"]
            h.pages = [["Google", "Samsung", "My apps", "Tools", "Social", "Games", "Media"].enumerated().map {
                HomeState.Item.folder(id: Int64($0.offset), name: $0.element, apps: some)
            } + [nil, nil, nil], Array(repeating: nil, count: 10)]
            h.notes = [HomeState.Note(key: "a", pkg: "whatsapp", app: "WhatsApp", title: "Hi", text: "", time: 0)]
            h.battery = 53
            h.weather = "21°  Mostly clear"
            model.weatherCode = 1
            model.day = false
            model.home = h
        }
        model.listing = !home
        model.windows = [
            .init(id: 7, pid: 0, app: "Safari", title: "SuperAir — GitHub", bundle: "com.apple.Safari"),
            .init(id: 8, pid: 0, app: "Finder", title: "Downloads", bundle: "com.apple.finder"),
            .init(id: 9, pid: 0, app: "Terminal", title: "", bundle: "com.apple.Terminal"),
        ]
        for w in model.windows { model.icons["mac:\(w.bundle)"] = DeskModel.appIcon(bundle: w.bundle) }
        // Drawn as the popover draws it, in a hosting view, not by ImageRenderer.
        let view = NSHostingView(rootView: DeskPanel(model: model) { _ in })
        view.appearance = NSAppearance(named: .darkAqua)
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let image = rep.cgImage,
              let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(out, image, nil)
        return CGImageDestinationFinalize(out)
    }
}
