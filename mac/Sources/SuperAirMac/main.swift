import AppKit
import MacLink

// `SuperAir --pair` pairs from a superair:// link on standard input, without the camera, and exits.
if CommandLine.arguments.contains("--pair") {
    let text = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard let pairing = Pairing(link: text) else {
        FileHandle.standardError.write(Data("That is not a superair:// pairing link.\n".utf8))
        exit(1)
    }
    PairingStore.save(pairing)
    print("Paired with \(pairing.serviceName)")
    exit(PairingStore.load() == pairing ? 0 : 1)
}

// A menu-bar app: no Dock icon, no window, one icon by the clock.
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { App() }
application.delegate = delegate
application.run()
