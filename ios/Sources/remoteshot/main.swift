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
    s.apps = [RemoteState.App(label: "The Bazaar", focused: false, x: 0, y: 0, w: 2, h: 2),
              RemoteState.App(label: "iFood", focused: true, x: 2, y: 0, w: 2, h: 3),
              RemoteState.App(label: "YouTube", x: 4, y: 0, w: 2, h: 1)]
    return s
}()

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

    var remote = PadModel(link: .connected("SM-F766B"), state: desk, mode: .remote)
    remote.pressed = [.click]
    shoot("pad-remote", PadScreen(model: remote, still: still, send: { _ in }) { Color.clear })

    var carrying = remote
    carrying.state.carrying = true
    carrying.pressed = []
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

    shoot("pair", PairScreen(refused: false, travel: 0.3, paste: {}) {
        ZStack { Color(white: 0.08); Image(systemName: "qrcode.viewfinder").font(.system(size: 60)).foregroundStyle(.white.opacity(0.3)) }
    })
    shoot("pair-refused", PairScreen(refused: true, note: "That code isn't SuperAir's.", travel: 0.3, paste: {}) {
        Color(white: 0.08)
    })
}
