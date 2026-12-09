import AppKit
import SwiftUI
import AirRemote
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
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    private var item: NSStatusItem!
    private var menu: NSMenu!
    /// The desk in miniature, under the icon: a click opens it; a right click, the menu.
    private let desk = DeskModel()
    private let peek = WindowPeek()
    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        let host = NSHostingController(rootView: DeskPanel(model: desk) { [weak self] in self?.deskEvent($0) })
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        return popover
    }()
    private var linkState: FlipConnection.State = .unpaired
    private let link = FlipConnection()
    private let screen = VirtualScreen()
    private let streamer = Streamer()
    private let injector = Injector()
    private let pair = PairWindow()
    /// The Mac's sound on the glasses, while the Flip is there and it is wanted.
    private var sound: AnyObject?
    /// The glasses as a sound device, once its driver is installed.
    private let glassesAudio = GlassesAudio()
    /// The Mac's windows, each on the glasses as an app of its own.
    private lazy var windows = MacWindows(link: link)
    private var soundProblem: String?
    /// The panel's size on the glasses, while it is up.
    private var want: (width: Int, height: Int)?
    /// Every size the panel could take, as the Flip last said; kept, so the display is made with
    /// all of them at launch too.
    private var sizes: [(Int, Int)] = []
    private var awake: IOPMAssertionID = 0
    private var trustWatch: Timer?
    /// A resize waiting for the panel to settle: a drag on the cover asks for each size it passes.
    private var resizeLater: DispatchWorkItem?
    private let defaults = UserDefaults.standard
    /// The Flip's battery, as it last said, while it is connected.
    private var battery: (level: Int, charging: Bool)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.button?.target = self
        item.button?.action = #selector(iconClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        refresh()
        link.onState = { [weak self] state in self?.linkChanged(state) }
        link.onMessage = { [weak self] message in self?.received(message) }
        desk.askRounds = { [link] pkgs in link.send(RemoteWire.icons(pkgs)) }
        streamer.output = { [link] body, key, done in link.sendVideo(body, key: key, done: done) }
        defaults.register(defaults: ["sound": true])
        windows.gone = { [link] id in link.send(["t": "gone", "id": Int(id)]) }
        glassesAudio.sound = { [link] frame in link.sendSound(frame) }
        glassesAudio.micWanted = { [weak self] on in self?.link.send(["t": "mic", "on": on]) }
        link.onMic = { [glassesAudio] frame in glassesAudio.mic(frame) }
        if GlassesAudio.installed { glassesAudio.start() }
        GlassesAudio.watchDevices { [weak self] in
            self?.glassesAudio.devicesChanged()
            self?.updateSound()
        }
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
        sizes = (defaults.array(forKey: "sizes") as? [[Int]] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
        if let w = defaults.object(forKey: "width") as? Int, let h = defaults.object(forKey: "height") as? Int {
            screen.ensure(width: w, height: h, sizes: sizes)
        }
        if let pairing = PairingStore.load() {
            link.use(pairing)
        } else {
            pairAgain()
        }
    }

    /// The Mac's sound back where it was: nothing is left playing to glasses no one is sending to.
    func applicationWillTerminate(_ notification: Notification) {
        glassesAudio.useGlasses(false)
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
        desk.connected = connected
        if connected, popover.isShown { link.send(["t": "desk", "on": true]) }
        refresh()
        updateSound()
        windows.reset()
        holdAwake(streamer.running)
        if case .connected = state {
            // The Flip's mic, on if something here is already recording from the glasses.
            if GlassesAudio.installed { link.send(["t": "mic", "on": glassesAudio.micInUse]) }
            // For testing from a terminal: ask the glasses to show the Mac, as Home's Mac tool does.
            if ProcessInfo.processInfo.environment["SUPERAIR_SHOW"] != nil { link.send(["t": "show"]) }
            return
        }
        // The Flip went away: stop sending. The display stays.
        battery = nil
        refresh()
        stopStreaming()
    }

    private func received(_ message: [String: Any]) {
        switch message["t"] as? String {
        case "want":
            guard let w = message["w"] as? Int, let h = message["h"] as? Int, w > 0, h > 0 else { return }
            if let list = message["sizes"] as? [[Int]] {
                let given = list.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
                if !given.isEmpty {
                    sizes = given
                    defaults.set(given.map { [$0.0, $0.1] }, forKey: "sizes")
                }
            }
            let changed = want.map { $0 != (w, h) } ?? true
            want = (w, h)
            if !streamer.running { startStreaming() } else if changed { resize() }
        case "keyframe":
            if let win = message["win"] as? Int { windows.keyFrame(CGWindowID(win)) } else { streamer.keyFrame() }
        case "shot":
            saveShot(message)
        case "windows":
            Task { await windows.list() }
        case "window":
            guard let id = message["id"] as? Int, let w = message["w"] as? Int, let h = message["h"] as? Int, w > 0, h > 0 else { return }
            Task {
                await windows.want(CGWindowID(id), width: w, height: h)
                holdAwake(true)
            }
        case "unwindow":
            if let id = message["id"] as? Int { windows.close(CGWindowID(id)) }
            if !windows.running && !streamer.running { holdAwake(false) }
        case "state", "icon", "home", "round":
            desk.received(message)
        case "battery":
            guard let level = message["level"] as? Int else { return }
            battery = (level, message["charging"] as? Bool ?? false)
            refresh()
        case "closed":
            // The Mac's panel was closed on the glasses or the cover. The display stays.
            want = nil
            stopStreaming()
        case "mouse", "right", "scroll", "text", "key":
            guard Injector.trusted else { return }
            if let win = message["win"] as? Int {
                // Moving over a window does not bring it forward; anything else does.
                let raise = !(message["t"] as? String == "mouse" && message["p"] as? String == "move")
                guard let target = windows.target(CGWindowID(win), raise: raise) else { return }
                injector.window = target
            } else {
                injector.window = nil
                if message["t"] as? String != "mouse" || message["p"] as? String != "move" { windows.screenUsed() }
            }
            injector.handle(message)
        default:
            break
        }
    }

    /// A line on the Mac's panel on the glasses; nil clears it.
    private func say(_ text: String?) {
        link.send(["t": "status", "text": text ?? ""])
    }

    // ------------------------------------------------------------------ the menu bar

    /// The glasses, gold while the Mac is on them; dim while no Flip is there; the Flip's battery
    /// under them while it is connected, with a bolt while it charges.
    private func refresh() {
        guard let button = item?.button else { return }
        button.image = icon(gold: streamer.running)
        button.appearsDisabled = !connected
        button.toolTip = battery.map { "SuperAir: the Flip at \($0.level)%\($0.charging ? ", charging" : "")" } ?? "SuperAir"
    }

    private static let gold = NSColor(red: 0xD8 / 255, green: 0xA6 / 255, blue: 0x28 / 255, alpha: 1)

    /// Template (black, tinted by the menu bar) unless gold. A gold icon draws its text in the menu
    /// bar's own text colour, resolved each time it is drawn.
    private func icon(gold: Bool) -> NSImage? {
        guard let battery else {
            let image = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: "SuperAir")?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
            if gold { return image?.withSymbolConfiguration(.init(paletteColors: [Self.gold])) }
            image?.isTemplate = true
            return image
        }
        let tint: NSColor = gold ? Self.gold : .black
        guard let glasses = NSImage(systemSymbolName: "eyeglasses", accessibilityDescription: "SuperAir")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .bold).applying(.init(paletteColors: [tint]))) else { return nil }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        let text = "\(battery.level)%" as NSString
        let bolt = battery.charging
            ? NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 6.5, weight: .bold).applying(.init(paletteColors: [tint])))
            : nil
        let textSize = text.size(withAttributes: [.font: font])
        let boltWidth = bolt.map { $0.size.width + 1 } ?? 0
        let height = NSStatusBar.system.thickness
        let width = ceil(max(glasses.size.width, textSize.width + boltWidth)) + 2
        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
            // Glasses on top, the percentage under them, the pair centred in the bar.
            let gap: CGFloat = 0
            let total = glasses.size.height + gap + textSize.height - 2
            let top = ((height - total) / 2).rounded()
            glasses.draw(in: NSRect(x: ((width - glasses.size.width) / 2).rounded(), y: top,
                                    width: glasses.size.width, height: glasses.size.height))
            let textTop = top + glasses.size.height + gap - 2
            var x = ((width - textSize.width - boltWidth) / 2).rounded()
            if let bolt {
                bolt.draw(in: NSRect(x: x, y: textTop + (textSize.height - bolt.size.height) / 2,
                                     width: bolt.size.width, height: bolt.size.height))
                x += boltWidth
            }
            text.draw(at: NSPoint(x: x, y: textTop),
                      withAttributes: [.font: font, .foregroundColor: gold ? NSColor.labelColor : NSColor.black])
            return true
        }
        image.isTemplate = !gold
        image.accessibilityDescription = "SuperAir, the Flip at \(battery.level)%"
        return image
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
        let charge = battery.map { "  ·  \($0.level)%\($0.charging ? " charging" : "")" } ?? ""
        menu.addItem(disabled(status + charge))
        let show = action(streamer.running ? "Take Off the Glasses" : "Show on the Glasses", #selector(toggleShow))
        show.isEnabled = connected
        menu.addItem(show)
        let shot = action("Screenshot of the Glasses", #selector(glassesShot))
        shot.isEnabled = connected
        menu.addItem(shot)

        let soundItem = action("Sound on the Glasses", #selector(toggleSound))
        soundItem.state = defaults.bool(forKey: "sound") ? .on : .off
        menu.addItem(soundItem)
        if let soundProblem { menu.addItem(disabled(soundProblem)) }
        if !GlassesAudio.installed {
            menu.addItem(action("Install the Glasses as a Sound Device…", #selector(installAudio)))
        }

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

    // ------------------------------------------------------------------ the desk under the icon

    @objc private func iconClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
            return
        }
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        link.send(["t": "desk", "on": true])
    }

    func popoverDidClose(_ notification: Notification) {
        peek.reset()
        link.send(["t": "desk", "on": false])
    }

    private func showMenu() {
        if popover.isShown { popover.performClose(nil) }
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    private func deskEvent(_ event: DeskEvent) {
        switch event {
        case let .desk(pad):
            switch pad {
            case let .panel(id, action): link.send(RemoteWire.panel(id, action))
            case let .page(by): link.send(RemoteWire.action(by < 0 ? "prev" : "next"))
            case .apps: link.send(RemoteWire.action("apps"))
            default: break
            }
        case .macScreen:
            toggleShow()
        case let .macApp(frame):
            dropdown(windowsMenu(), under: frame)
        case let .widgets(frame):
            dropdown(widgetsMenu(), under: frame)
        case let .hover(window, inside):
            if inside { peek.show(window.id, near: popover.contentViewController?.view.window?.screen) }
            else { peek.hide(window.id) }
        case let .window(window):
            peek.hide()
            var message: [String: Any] = ["t": "toggleWindow", "id": window.id, "app": window.app,
                                          "title": window.title, "bundle": window.bundle]
            // Its icon, for the cover and the glasses, which may not have it yet.
            if let running = NSRunningApplication(processIdentifier: window.pid), let png = MacWindows.icon(running) {
                message["icon"] = png.base64EncodedString()
            }
            link.send(message)
        case .home:
            link.send(RemoteWire.action("home"))
        case let .launcher(action):
            link.send(RemoteWire.home(action))
        case let .tool(tool):
            switch tool {
            case .desk: link.send(RemoteWire.action("home"))
            case .mac: toggleShow()
            case .macWindows: deskEvent(.macApp(nil))
            case .widgets: deskEvent(.widgets(nil))
            }
        case let .key(key):
            switch key {
            case let .text(text): link.send(RemoteWire.text(text))
            case .delete: link.send(RemoteWire.key("delete"))
            case .enter: link.send(RemoteWire.key("enter"))
            }
        case .menu:
            showMenu()
        }
    }

    // ------------------------------------------------------------------ the dropdowns

    /// A menu opened from the desk: under the circle it came from, or at the mouse.
    private func dropdown(_ menu: NSMenu, under frame: CGRect?) {
        guard let view = popover.contentViewController?.view else { return }
        let point: NSPoint
        if let frame {
            let y = frame.maxY + 4
            point = NSPoint(x: frame.minX, y: view.isFlipped ? y : view.bounds.height - y)
        } else if let window = view.window {
            point = view.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        } else { return }
        menu.popUp(positioning: nil, at: point, in: view)
    }

    /// The Mac's windows, fresh each time: a tick on those on the glasses; a pick puts one there
    /// or takes it off. Highlighting one shows where it is on the Mac.
    private func windowsMenu() -> NSMenu {
        peek.reset()
        desk.windows = DeskModel.windowList()
        for w in desk.windows where desk.icons["mac:\(w.bundle)"] == nil {
            desk.icons["mac:\(w.bundle)"] = DeskModel.appIcon(bundle: w.bundle)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(disabled("Mac windows"))
        if desk.windows.isEmpty { menu.addItem(disabled("No windows open on the Mac")) }
        for (index, window) in desk.windows.enumerated() {
            let title = window.title.isEmpty ? window.app : "\(window.app) — \(window.title)"
            let item = NSMenuItem(title: title, action: #selector(windowPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = desk.macWindows.contains(window.id) ? .on : .off
            if let icon = desk.icons["mac:\(window.bundle)"] {
                item.image = NSImage(cgImage: icon, size: NSSize(width: 18, height: 18))
            }
            menu.addItem(item)
        }
        menuPeek.windows = desk.windows
        menuPeek.show = { [weak self] id in
            guard let self else { return }
            if let id { self.peek.show(id, near: self.popover.contentViewController?.view.window?.screen) }
            else { self.peek.hide() }
        }
        menu.delegate = menuPeek
        return menu
    }

    @objc private func windowPicked(_ item: NSMenuItem) {
        guard desk.windows.indices.contains(item.tag) else { return }
        deskEvent(.window(desk.windows[item.tag]))
    }

    /// The widgets, each onto the desk in the first free cells of its shape.
    private func widgetsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(disabled("Add a widget"))
        for w in GlassesHome.widgets {
            let item = NSMenuItem(title: w.title, action: #selector(widgetPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = w.id
            item.image = NSImage(systemSymbolName: w.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func widgetPicked(_ item: NSMenuItem) {
        guard let kind = item.representedObject as? String else { return }
        link.send(["t": "widget", "kind": kind])
    }

    private let menuPeek = MenuPeek()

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

    /// What the glasses show now, asked of the Flip; it comes back as a "shot" and is saved here.
    @objc private func glassesShot() {
        link.send(["t": "shot"])
    }

    /// The glasses' picture from the Flip, saved where the Mac saves its own screenshots and named
    /// as they are, with the Mac's shutter sound.
    private func saveShot(_ message: [String: Any]) {
        guard let text = message["png"] as? String, let png = Data(base64Encoded: text) else {
            let alert = NSAlert()
            alert.messageText = "No screenshot of the glasses"
            alert.informativeText = message["error"] as? String ?? "The Flip sent nothing back."
            alert.runModal()
            return
        }
        let folder = (UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"))
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let file = folder.appendingPathComponent("Glasses Screenshot \(f.string(from: Date())).png")
        do {
            try png.write(to: file)
            NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
                    byReference: true)?.play()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    /// The same as the Mac tool on the glasses.
    @objc private func toggleShow() {
        link.send(["t": streamer.running ? "hide" : "show"])
        if streamer.running { want = nil; stopStreaming() }
    }

    @objc private func toggleSound() {
        defaults.set(!defaults.bool(forKey: "sound"), forKey: "sound")
        updateSound()
    }

    /// The glasses are the Mac's headphones while the Flip is connected (it is only there while
    /// the glasses are plugged in) and sound is on; otherwise the Mac plays as it always does.
    ///
    /// With SuperAir's driver installed, the glasses are a sound device of their own and the Mac's
    /// output moves to them and back. Without it, a tap takes the Mac's sound off its speakers.
    private func updateSound() {
        let wanted = connected && defaults.bool(forKey: "sound")
        if GlassesAudio.installed {
            stopTap()
            glassesAudio.start()
            glassesAudio.useGlasses(wanted)
            soundProblem = nil
            return
        }
        guard #available(macOS 14.2, *) else { soundProblem = "Sound on the glasses needs macOS 14.2"; return }
        if wanted, sound == nil {
            let tap = SystemSound()
            tap.output = { [link] frame in link.sendSound(frame) }
            do {
                try tap.start()
                sound = tap
                soundProblem = nil
            } catch {
                tap.stop()
                soundProblem = "Sound: \(error.localizedDescription)"
            }
        } else if !wanted {
            stopTap()
        }
    }

    private func stopTap() {
        if #available(macOS 14.2, *), let tap = sound as? SystemSound { tap.stop() }
        sound = nil
    }

    @objc private func installAudio() {
        stopTap()
        do {
            // Core Audio comes back with the new devices, and the device watch takes it from there.
            try GlassesAudio.install()
        } catch {
            soundProblem = "Sound device: \(error.localizedDescription)"
            updateSound()
        }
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
        guard let want, let id = screen.ensure(width: want.width, height: want.height, sizes: sizes) else {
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
        resizeLater?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.resizeNow() }
        resizeLater = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func resizeNow() {
        guard streamer.running, let want, screen.ensure(width: want.width, height: want.height, sizes: sizes) != nil else { return }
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
        if !windows.running { holdAwake(false) }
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

/// The Mac Apps dropdown's highlight: the window under it shown where it is on the Mac.
@MainActor
final class MenuPeek: NSObject, NSMenuDelegate {
    var windows: [DeskModel.MacWindow] = []
    var show: (Int?) -> Void = { _ in }

    nonisolated func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        let tag = item?.action == nil ? nil : item?.tag
        MainActor.assumeIsolated {
            if let tag, windows.indices.contains(tag) { show(windows[tag].id) } else { show(nil) }
        }
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated { show(nil) }
    }
}
