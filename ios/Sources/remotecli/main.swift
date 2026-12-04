import Foundation
import AirRemote

// A Mac standing in for the iPhone, to try the link against the real Flip.
//
//   remotecli 'superair://pair?id=…&k=…&h=…&p=…'
//
// The link is what the cover's QR code says (Settings → iPhone remote). Once connected it reads
// commands, one a line:
//
//   m DX DY     move the cursor, as the touchpad would (points)
//   a DX DY     move it as Remote would (glasses pixels)
//   tap | right | centre | home | back | grab
//   down | up   hold the button, and let it go
//   s N         scroll N notches
//   t TEXT      type
//   enter | del
//   focus ID | full ID | close ID | place ID C R | size ID W H | apps
//   square      move the cursor round a square
//   q           quit

setvbuf(stdout, nil, _IONBF, 0)
guard CommandLine.arguments.count > 1, let pairing = Pairing(link: CommandLine.arguments[1]) else {
    print("usage: remotecli 'superair://pair?id=…&k=…&h=…&p=…'")
    exit(2)
}

@MainActor
func run() {
    let link = RemoteLink()
    link.onStatus = { print("status: \($0)") }
    link.onProblem = { if let p = $0 { print("problem: \(p.title): \(p.detail)") } }
    link.onState = { s in
        let apps = s.apps.map { "#\($0.id) \($0.label)\($0.focused ? "*" : "")\($0.full ? " FULL" : "") \($0.w)x\($0.h)@\($0.x),\($0.y)" }
        print("state: glasses=\(s.glasses) home=\(s.home) carrying=\(s.carrying) typing=\(s.typing) apps=\(apps)")
    }
    link.onIcon = { pkg, png in print("icon: \(pkg) \(png.count) bytes") }
    link.connect(pairing)

    Thread.detachNewThread {
        while let line = readLine() {
            let words = line.split(separator: " ").map(String.init)
            guard let word = words.first else { continue }
            let rest = words.dropFirst().joined(separator: " ")
            let n = words.dropFirst().compactMap { Int($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch word {
                    case "q": exit(0)
                    case "m" where n.count == 2: link.send(RemoteWire.message(for: .move(dx: n[0], dy: n[1], isDragging: false)))
                    case "a" where n.count == 2: link.send(RemoteWire.air(dx: n[0], dy: n[1]))
                    case "tap": link.send(RemoteWire.message(for: .tapClick))
                    case "right": link.send(RemoteWire.message(for: .rightClick))
                    case "centre": link.send(RemoteWire.centre())
                    case "home", "back": link.send(RemoteWire.action(word))
                    case "grab": link.send(RemoteWire.action("move"))
                    case "down": link.send(RemoteWire.button(down: true))
                    case "up": link.send(RemoteWire.button(down: false))
                    case "s" where n.count == 1: link.send(RemoteWire.rail(n[0]))
                    case "t": link.send(RemoteWire.text(rest))
                    case "focus" where n.count == 1: link.send(RemoteWire.panel(Int64(n[0]), .focus))
                    case "full" where n.count == 1: link.send(RemoteWire.panel(Int64(n[0]), .full))
                    case "close" where n.count == 1: link.send(RemoteWire.panel(Int64(n[0]), .close))
                    case "place" where n.count == 3: link.send(RemoteWire.panel(Int64(n[0]), .place(column: n[1], row: n[2])))
                    case "size" where n.count == 3: link.send(RemoteWire.panel(Int64(n[0]), .size(columns: n[1], rows: n[2])))
                    case "apps": link.send(RemoteWire.action("apps"))
                    case "enter": link.send(RemoteWire.key("enter"))
                    case "del": link.send(RemoteWire.key("delete"))
                    case "square":
                        for (i, step) in [(1, 0), (0, 1), (-1, 0), (0, -1)].enumerated() {
                            for j in 0..<20 {
                                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i * 20 + j) * 0.016) {
                                    MainActor.assumeIsolated {
                                        link.send(RemoteWire.message(for: .move(dx: step.0 * 8, dy: step.1 * 8, isDragging: false)))
                                    }
                                }
                            }
                        }
                    default: print("?")
                    }
                }
            }
        }
        exit(0)
    }
}

DispatchQueue.main.async { MainActor.assumeIsolated { run() } }
dispatchMain()
