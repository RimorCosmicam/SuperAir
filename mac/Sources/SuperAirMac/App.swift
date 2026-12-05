import AppKit
import IOKit.pwr_mgt
import ServiceManagement
import MacLink

/// SuperAir on the Mac: an icon in the menu bar, and the link to the Flip behind it. The Mac tool
/// on the glasses' Home puts the Mac on the desk or takes it off; the menu here does the same, and
/// shows what macOS still has to allow (Screen Recording for the picture, Accessibility for the
/// phone to work the Mac), each a click away from being asked for.
///
/// The Mac's display for the glasses outlives the showing: closing the Mac's panel, the Flip going
/// away, the glasses being unplugged and a restart all leave the display (and the windows on it)
/// where they are, at its last size. Anything in the way, a permission macOS wants given, is said
/// on the panel on the glasses, since that is where you are looking.
@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var linkState: FlipConnection.State = .unpaired
    private let link = FlipConnection()
    private let screen = VirtualScreen()
    private let streamer = Streamer()
    private let injector = Injector()
    private let pair = PairWindow()
    /// The panel's size on the glasses, while it is up.
    private var want: (width: Int, height: Int)?
    private var awake: IOPMAssertionID = 0
    private var trustWatch: Timer?
    private let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        refresh()
        link.onState = { [weak self] state in self?.linkChanged(state) }
        link.onMessage = { [weak self] message in self?.received(message) }
        streamer.output = { [link] body, key, done in link.sendVideo(body, key: key, done: done) }
        streamer.stopped = { [weak self] reason in
            self?.say("The Mac stopped sending: \(reason)")
            self?.stopStreaming()
        }

        // Always there: it opens at login, once asked; turning it off in Login Items is respected.
        if !defaults.bool(forKey: "loginSet") {
            defaults.set(true, forKey: "loginSet")
            try? SMAppService.mainApp.register()
        }

        // The display from last time, back at its size, so windows left on it are still there.
        if let w = defaults.object(forKey: "width") as? Int, let h = defaults.object(forKey: "height") as? Int {
            screen.ensure(width: w, height: h)
        }
        if let pairing = PairingStore.load() {
            link.use(pairing)
        } else {
            pairAgain()
        }
    }

    /// Opening the app again (Finder, Spotlight) pairs again, as the menu's Pair Again does.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        pairAgain()
        return false
    }

    private func pairAgain() {
        pair.show { [weak self] pairing in
            PairingStore.save(pairing)
            self?.link.use(pairing)
        }
    }

    // ------------------------------------------------------------------ the Flip

    private func linkChanged(_ state: FlipConnection.State) {
        linkState = state
        refresh()
        if case .connected = state {
            // For testing from a terminal: ask the glasses to show the Mac, as Home's Mac tool does.
            if ProcessInfo.processInfo.environment["SUPERAIR_SHOW"] != nil { link.send(["t": "show"]) }
            return
        }
        // The Flip went away: stop sending. The display stays.
        stopStreaming()
    }

    private func received(_ message: [String: Any]) {
        switch message["t"] as? String {
        case "want":
            guard let w = message["w"] as? Int, let h = message["h"] as? Int, w > 0, h > 0 else { return }
            let changed = want.map { $0 != (w, h) } ?? true
            want = (w, h)
            if !streamer.running { startStreaming() } else if changed { resize() }
        case "keyframe":
            streamer.keyFrame()
        case "closed":
            // The Mac's panel was closed on the glasses or the cover. The display stays.
            want = nil
            stopStreaming()
        case "mouse", "right", "scroll", "text", "key":
            if Injector.trusted { injector.handle(message) }
        default:
            break
        }
    }

    /// A line on the Mac's panel on the glasses; nil clears it.
    private func say(_ text: String?) {
        link.send(["t": "status", "text": text ?? ""])
    }

    // ------------------------------------------------------------------ the menu bar

    /// The glasses, gold while the Mac is on them; dim while no Flip is there.
    private func refresh() {
        guard let button = item?.button else { return }
        let image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: "SuperAir")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        if streamer.running, let image {
            let gold = NSColor(red: 0xD8 / 255, green: 0xA6 / 255, blue: 0x28 / 255, alpha: 1)
            button.image = image.withSymbolConfiguration(.init(paletteColors: [gold]))
            button.image?.isTemplate = false
        } else {
            image?.isTemplate = true
            button.image = image
        }
        button.appearsDisabled = !connected
    }

    private var connected: Bool { if case .connected = linkState { true } else { false } }

    /// Built each time it opens, so the permissions it shows are as they are now.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status: String = switch linkState {
        case .unpaired: "Not paired with a Flip"
        case .looking: "Looking for the Flip (glasses plugged in?)"
        case let .connected(name): streamer.running ? "On the glasses of \(name)" : "Connected to \(name)"
        }
        menu.addItem(disabled(status))
        let show = action(streamer.running ? "Take Off the Glasses" : "Show on the Glasses", #selector(toggleShow))
        show.isEnabled = connected
        menu.addItem(show)

        menu.addItem(.separator())
        let recording = CGPreflightScreenCaptureAccess()
        menu.addItem(recording ? disabled("✓ Screen Recording allowed")
                               : action("Allow Screen Recording…", #selector(allowRecording)))
        menu.addItem(Injector.trusted ? disabled("✓ Accessibility allowed")
                                      : action("Allow Accessibility…", #selector(allowControl)))

        menu.addItem(.separator())
        let remove = action("Remove the Glasses Display", #selector(removeDisplay))
        remove.isEnabled = screen.exists && !streamer.running
        menu.addItem(remove)
        menu.addItem(action(linkState == .unpaired ? "Pair with the Flip…" : "Pair Again…", #selector(pairFromMenu)))
        let login = action("Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit SuperAir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    /// The same as the Mac tool on the glasses.
    @objc private func toggleShow() {
        link.send(["t": streamer.running ? "hide" : "show"])
        if streamer.running { want = nil; stopStreaming() }
    }

    @objc private func allowRecording() {
        CGRequestScreenCaptureAccess()
        openPrivacy("Privacy_ScreenCapture")
    }

    @objc private func allowControl() {
        Injector.askForTrust()
        openPrivacy("Privacy_Accessibility")
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func removeDisplay() {
        guard !streamer.running else { return }
        screen.remove()
        defaults.removeObject(forKey: "width")
        defaults.removeObject(forKey: "height")
    }

    @objc private func pairFromMenu() { pairAgain() }

    @objc private func toggleLogin() {
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
        else { try? SMAppService.mainApp.register() }
    }

    // ------------------------------------------------------------------ streaming

    private func startStreaming() {
        guard let want, let id = screen.ensure(width: want.width, height: want.height) else {
            say("macOS would not make a display for the glasses")
            return
        }
        defaults.set(screen.size.width, forKey: "width")
        defaults.set(screen.size.height, forKey: "height")
        let size = screen.size
        Task {
            do {
                try await streamer.start(display: id, width: size.width, height: size.height)
                injector.displayID = id
                injector.content = streamer.content
                holdAwake(true)
                checkTrust()
                refresh()
            } catch {
                if !CGPreflightScreenCaptureAccess() {
                    CGRequestScreenCaptureAccess()
                    say("On the Mac: allow SuperAir in Privacy & Security, Screen Recording, then Quit & Reopen")
                } else {
                    say("The Mac could not capture its display: \(error.localizedDescription)")
                }
            }
        }
    }

    /// The phone moves the Mac's cursor only with Accessibility: asked for, and said on the panel
    /// until it is given.
    private func checkTrust() {
        trustWatch?.invalidate()
        if Injector.trusted { say(nil); return }
        Injector.askForTrust()
        say("On the Mac: allow SuperAir in Privacy & Security, Accessibility, to work it from the phone")
        trustWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard Injector.trusted else { return }
            timer.invalidate()
            MainActor.assumeIsolated { self?.say(nil); self?.refresh() }
        }
    }

    private func resize() {
        guard let want, screen.ensure(width: want.width, height: want.height) != nil else { return }
        defaults.set(screen.size.width, forKey: "width")
        defaults.set(screen.size.height, forKey: "height")
        let size = screen.size
        Task {
            await streamer.resize(width: size.width, height: size.height)
            injector.content = streamer.content
        }
    }

    private func stopStreaming() {
        trustWatch?.invalidate()
        injector.displayID = nil
        holdAwake(false)
        Task { await streamer.stop(); refresh() }
    }

    /// The Mac's screen does not sleep while it is on the glasses: nobody is touching this Mac.
    private func holdAwake(_ on: Bool) {
        if on, awake == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "SuperAir is showing this Mac on the glasses" as CFString, &awake)
        } else if !on, awake != 0 {
            IOPMAssertionRelease(awake)
            awake = 0
        }
    }
}
