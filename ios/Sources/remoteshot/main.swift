import SwiftUI
import AirRemote

// Pictures of the remote's screens, drawn on a Mac with the app's own views: the look is checked
// here, and only the device build waits for a runner.
//
//   swift run remoteshot out/

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "out", isDirectory: true)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let phone = CGSize(width: 393, height: 852)
let renderer = HalftoneRenderer()
let still = renderer?.still(width: 393 * 3, height: 600 * 3)

/// An iPhone's outline: the status bar's room above, the home indicator's below.
struct Phone<Content: View>: View {
    var content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("9:41").font(.system(size: 16, weight: .semibold)).frame(width: 100)
                Spacer()
                Image(systemName: "wifi").frame(width: 100)
            }
            .foregroundStyle(.white).frame(height: 59, alignment: .bottom).padding(.bottom, 6)
            content
            Color.black.frame(height: 34)
        }
        .frame(width: phone.width, height: phone.height)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 55, style: .continuous))
    }
}

let desk = {
    var s = RemoteState()
    s.glasses = true
    s.apps = [RemoteState.App(id: 1, label: "The Bazaar", pkg: "bazaar", x: 0, y: 0, w: 2, h: 2),
              RemoteState.App(id: 2, label: "iFood", pkg: "ifood", focused: true, full: true, x: 2, y: 0, w: 2, h: 3),
              RemoteState.App(id: 3, label: "YouTube", pkg: "youtube", x: 4, y: 0, w: 2, h: 1)]
    return s
}()

/// Home as the user keeps it: their folders on the first row, a row of four under it.
let homeState: HomeState = {
    var h = HomeState()
    let apps: [(String, String, String)] = [
        ("chrome", "Chrome", "globe"), ("drive", "Drive", "triangle.fill"), ("maps", "Maps", "map.fill"),
        ("gemini", "Gemini", "sparkle"), ("bixby", "Bixby", "b.circle.fill"), ("browser", "Internet", "safari.fill"),
        ("notes", "Notes", "note.text"), ("music", "Music", "music.note"), ("tv", "TV", "tv.fill"),
        ("gallery", "Gallery", "photo.fill"), ("files", "My Files", "folder.fill"), ("clock", "Clock", "clock.fill"),
        ("discord", "Discord", "gamecontroller.fill"), ("whatsapp", "WhatsApp", "phone.fill"),
        ("instagram", "Instagram", "camera.fill"), ("camera", "Camera", "camera.aperture"),
        ("settings", "Settings", "gearshape.fill"), ("youtube", "YouTube", "play.rectangle.fill"),
        ("ifood", "iFood", "fork.knife"), ("bazaar", "The Bazaar", "bag.fill"),
    ]
    for (pkg, label, _) in apps { h.apps["\(pkg)/.Main"] = HomeState.App(label: label, pkg: pkg) }
    func k(_ pkg: String) -> String { "\(pkg)/.Main" }
    h.pages = [[
        .folder(id: 1, name: "Google", apps: ["chrome", "drive", "maps", "gemini"].map(k)),
        .folder(id: 2, name: "Samsung", apps: ["bixby", "browser", "notes", "clock", "files"].map(k)),
        .folder(id: 3, name: "My apps", apps: ["ifood", "bazaar"].map(k)),
        .folder(id: 4, name: "Media", apps: ["music", "tv", "gallery", "youtube"].map(k)),
        .folder(id: 5, name: "Tools", apps: ["files", "clock", "settings"].map(k)),
        .folder(id: 6, name: "Social", apps: ["discord", "whatsapp", "instagram"].map(k)),
        .app(k("camera")), .app(k("settings")), .app(k("youtube")), nil,
    ], Array(repeating: nil, count: 10)]
    h.battery = 53
    h.weather = "21°  Mostly clear"
    h.notes = [
        HomeState.Note(key: "a", pkg: "whatsapp", app: "WhatsApp", title: "Mãe", text: "Chega que horas?",
                       time: 1_796_390_000_000),
        HomeState.Note(key: "b", pkg: "discord", app: "Discord", title: "#superair", text: "the remote looks great",
                       time: 1_796_389_000_000),
        HomeState.Note(key: "c", pkg: "ifood", app: "iFood", title: "Pedido a caminho", text: "Chega em 12 min",
                       time: 1_796_380_000_000, clearable: false),
    ]
    return h
}()

/// Stand-ins for the Flip's round icons: a coloured disc and a glyph.
@MainActor
func rounds(_ home: HomeState) -> [String: CGImage] {
    let glyphs = ["chrome": "globe", "drive": "triangle.fill", "maps": "map.fill", "gemini": "sparkle",
                  "bixby": "b.circle.fill", "browser": "safari.fill", "notes": "note.text", "music": "music.note",
                  "tv": "tv.fill", "gallery": "photo.fill", "files": "folder.fill", "clock": "clock.fill",
                  "discord": "gamecontroller.fill", "whatsapp": "phone.fill", "instagram": "camera.fill",
                  "camera": "camera.aperture", "settings": "gearshape.fill", "youtube": "play.rectangle.fill",
                  "ifood": "fork.knife", "bazaar": "bag.fill"]
    var out: [String: CGImage] = [:]
    for (i, pkg) in glyphs.keys.sorted().enumerated() {
        let hue = Double(i) / Double(glyphs.count)
        let view = ZStack {
            Circle().fill(Color(hue: hue, saturation: 0.6, brightness: 0.85))
            Image(systemName: glyphs[pkg]!).font(.system(size: 90, weight: .bold)).foregroundStyle(.white)
        }.frame(width: 200, height: 200)
        let r = ImageRenderer(content: view)
        r.scale = 1
        if let cg = r.cgImage { out[pkg] = cg }
    }
    return out
}

@MainActor
func shoot<V: View>(_ name: String, _ view: V) {
    let image = ImageRenderer(content: Phone { view }.environment(\.colorScheme, .dark))
    image.scale = 3
    guard let cg = image.cgImage, let dest = CGImageDestinationCreateWithURL(
        out.appendingPathComponent("\(name).png") as CFURL, "public.png" as CFString, 1, nil) else {
        print("failed: \(name)"); return
    }
    CGImageDestinationAddImage(dest, cg, nil)
    CGImageDestinationFinalize(dest)
    print("wrote \(name).png")
}

MainActor.assumeIsolated {
    var touchpad = PadModel(link: .connected("SM-F766B"), state: desk)
    touchpad.railActive = true
    shoot("pad-touchpad", PadScreen(model: touchpad, still: still, send: { _ in }) { Color.clear })

    // Two of the Mac's windows, as the cover shows them, to hold the two side by side.
    var macs = touchpad
    macs.state.apps = [RemoteState.App(id: 7, label: "(25) Marques Brownlee vs Nathie review on VR glasses", pkg: "mac:com.apple.Safari",
                                       focused: true, x: 0, y: 0, w: 4, h: 3),
                       RemoteState.App(id: 8, label: "Claude", pkg: "mac:com.anthropic.claudefordesktop", x: 4, y: 0, w: 2, h: 3)]
    shoot("pad-mac-windows", PadScreen(model: macs, still: still, send: { _ in }) { Color.clear })

    let remote = PadModel(link: .connected("SM-F766B"), state: desk, mode: .remote)
    shoot("pad-remote", PadScreen(model: remote, still: still, send: { _ in }) { Color.clear })

    var carrying = remote
    carrying.state.carrying = true
    carrying.corners = [.click]
    shoot("pad-remote-carrying", PadScreen(model: carrying, still: still, send: { _ in }) { Color.clear })

    let looking = PadModel(link: .looking(title: "Looking for the Flip",
                                          detail: "Both phones need the same Wi-Fi, with SuperAir running on the Flip.",
                                          canOpenSettings: false))
    shoot("pad-looking", PadScreen(model: looking, still: still, send: { _ in }) { Color.clear })

    var noGlasses = PadModel(link: .connected("SM-F766B"))
    noGlasses.state.glasses = false
    shoot("pad-no-glasses", PadScreen(model: noGlasses, still: still, send: { _ in }) { Color.clear })

    var menu = touchpad
    menu.menuOpen = true
    shoot("pad-menu", PadScreen(model: menu, still: still, send: { _ in }) { Color.clear })

    // APPS: Home, as the cover's tab draws it.
    var apps = PadModel(link: .connected("SM-F766B"), state: desk, mode: .apps)
    apps.home = homeState
    apps.rounds = rounds(homeState)
    apps.now = Date(timeIntervalSince1970: 1_796_390_520)
    shoot("apps-grid", PadScreen(model: apps, send: { _ in }) { Color.clear })

    var folder = apps
    folder.home.folder = 2
    shoot("apps-folder", PadScreen(model: folder, send: { _ in }) { Color.clear })

    var renaming = folder
    renaming.home.renaming = 2
    renaming.typing = true
    shoot("apps-rename", PadScreen(model: renaming, send: { _ in }) { Color.clear })

    var settings = apps
    settings.home.settings = true
    shoot("apps-settings", PadScreen(model: settings, send: { _ in }) { Color.clear })

    var notes = apps
    notes.home.notifications = true
    shoot("apps-notifications", PadScreen(model: notes, send: { _ in }) { Color.clear })

    var search = apps
    search.home.searching = true
    search.home.arranged = false
    search.home.query = "ca"
    search.home.sort = .name
    search.home.pages = [[.app("camera/.Main"), .app("clock/.Main"), .app("discord/.Main"), nil, nil,
                          nil, nil, nil, nil, nil]]
    shoot("apps-search", PadScreen(model: search, send: { _ in }) { Color.clear })

    shoot("pair", PairScreen(refused: false, travel: 0.3, paste: {}) {
        ZStack { Color(white: 0.08); Image(systemName: "qrcode.viewfinder").font(.system(size: 60)).foregroundStyle(.white.opacity(0.3)) }
    })
    shoot("pair-refused", PairScreen(refused: true, note: "That code isn't SuperAir's.", travel: 0.3, paste: {}) {
        Color(white: 0.08)
    })
}
