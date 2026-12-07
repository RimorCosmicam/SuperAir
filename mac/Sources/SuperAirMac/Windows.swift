import AppKit
import ScreenCaptureKit
import ApplicationServices
import os

/// The Mac's windows, each on the glasses as an app of its own.
///
/// The Flip asks for the list (each window's app, title and the app's icon) and picks; each
/// picked window gets a stream of its own, captured on its own so what covers it on the Mac does
/// not matter, and is made the size of its panel (a point of the window for each pixel of the
/// panel, as the Mac's own display for the glasses is at 1x), so it lays itself out for the panel
/// rather than being shrunk into it. Input for a window brings it to the front first, so a click
/// or a key goes to it and not to whatever is over it on the Mac.
@MainActor
final class MacWindows {
    private static let log = Logger(subsystem: "dev.superair.mac", category: "windows")
    private let link: FlipConnection
    private var streams: [CGWindowID: Streamer] = [:]
    private var sizes: [CGWindowID: (Int, Int)] = [:]
    /// Icons already sent this connection, by bundle id.
    private var iconsSent = Set<String>()
    private var raised: CGWindowID?
    /// A window that went away (closed on the Mac): the Flip closes its panel.
    var gone: (CGWindowID) -> Void = { _ in }

    init(link: FlipConnection) { self.link = link }

    var running: Bool { !streams.isEmpty }

    /// A new connection: the Flip has no icons yet, and no streams are going to it.
    func reset() {
        iconsSent = []
        raised = nil
        for (_, stream) in streams { Task { await stream.stop() } }
        streams = [:]
        sizes = [:]
    }

    // ------------------------------------------------------------------ the list

    func list() async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            link.send(["t": "windows", "list": [], "error": "Screen Recording is not allowed"])
            return
        }
        let me = ProcessInfo.processInfo.processIdentifier
        var list: [[String: Any]] = []
        var icons: [String: String] = [:]
        for window in content.windows {
            guard window.windowLayer == 0, window.isOnScreen, window.frame.width >= 120, window.frame.height >= 80,
                  let app = window.owningApplication, app.processID != me else { continue }
            let bundle = app.bundleIdentifier
            list.append(["id": Int(window.windowID), "app": app.applicationName, "title": window.title ?? "",
                         "bundle": bundle, "w": Int(window.frame.width), "h": Int(window.frame.height)])
            if !iconsSent.contains(bundle), icons[bundle] == nil,
               let running = NSRunningApplication(processIdentifier: app.processID), let png = Self.icon(running) {
                icons[bundle] = png.base64EncodedString()
            }
        }
        iconsSent.formUnion(icons.keys)
        link.send(["t": "windows", "list": list, "icons": icons])
    }

    /// The app's icon, 128 pixels square, as PNG.
    private static func icon(_ app: NSRunningApplication) -> Data? {
        guard let image = app.icon else { return nil }
        let size = NSSize(width: 128, height: 128)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // ------------------------------------------------------------------ the streams

    /// The window on the glasses at this size, or at a new one.
    func want(_ id: CGWindowID, width: Int, height: Int) async {
        let changed = sizes[id].map { $0 != (width, height) } ?? true
        sizes[id] = (width, height)
        fit(id, width, height)
        if let stream = streams[id] {
            if changed {
                await stream.resize(width: width, height: height)
                settle(id)
            }
            return
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              let window = content.windows.first(where: { $0.windowID == id }) else {
            gone(id)
            return
        }
        let stream = Streamer()
        let window32 = UInt32(id)
        stream.output = { [link] body, key, done in link.sendVideo(body, key: key, window: window32, done: done) }
        stream.stopped = { [weak self] _ in self?.close(id); self?.gone(id) }
        streams[id] = stream
        do {
            try await stream.start(window: window, width: width, height: height)
            settle(id)
        } catch {
            streams[id] = nil
            gone(id)
        }
    }

    func keyFrame(_ id: CGWindowID) { streams[id]?.keyFrame() }

    func close(_ id: CGWindowID) {
        sizes[id] = nil
        if raised == id { raised = nil }
        guard let stream = streams.removeValue(forKey: id) else { return }
        Task { await stream.stop() }
    }

    /// A moment after a resize, the window has its new size: where it sits in its frames.
    private func settle(_ id: CGWindowID) {
        for delay in [0.15, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let stream = self.streams[id], let frame = Self.frame(id) else { return }
                stream.windowResized(to: frame.size)
            }
        }
    }

    // ------------------------------------------------------------------ input

    /// Where input for this window goes: the window's place on the Mac, and its picture in the
    /// frames. Brings it to the front first, if another window was the last one used.
    func target(_ id: CGWindowID, raise: Bool) -> (frame: CGRect, content: CGRect)? {
        guard let frame = Self.frame(id), let stream = streams[id] else { return nil }
        if raise, raised != id {
            raised = id
            bringForward(id)
        }
        return (frame, stream.content)
    }

    /// The Mac's own screen was used: the next window used comes to the front again.
    func screenUsed() { raised = nil }

    static func frame(_ id: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
        return rect
    }

    private static func owner(_ id: CGWindowID) -> pid_t? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first else { return nil }
        return info[kCGWindowOwnerPID as String] as? pid_t
    }

    /// The window as Accessibility knows it, to move, size and raise.
    private static func element(_ id: CGWindowID) -> AXUIElement? {
        guard let pid = owner(id) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { window in
            var number: CGWindowID = 0
            return _AXUIElementGetWindow(window, &number) == .success && number == id
        }
    }

    /// The window made the panel's shape: a point for each pixel of the panel, or, where that
    /// would not fit on the window's screen, as large as fits there in the panel's proportions
    /// (apps refuse a size their screen cannot hold). It is moved, if it has to be, to be wholly
    /// on that screen. It is captured at the screen's own resolution, so a smaller window is
    /// still sharp on the glasses, its text a little larger.
    private func fit(_ id: CGWindowID, _ width: Int, _ height: Int) {
        guard Injector.trusted else { Self.log.error("fit \(id): Accessibility not allowed"); return }
        guard let window = Self.element(id), let frame = Self.frame(id) else { Self.log.error("fit \(id): no window"); return }
        let visible = Self.visibleArea(around: frame)
        let scale = max(1, CGFloat(width) / visible.width, CGFloat(height) / visible.height)
        var size = CGSize(width: (CGFloat(width) / scale).rounded(.down), height: (CGFloat(height) / scale).rounded(.down))
        var origin = CGPoint(x: min(max(frame.minX, visible.minX), visible.maxX - size.width),
                             y: min(max(frame.minY, visible.minY), visible.maxY - size.height))
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        let result = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        // Some apps keep their place until their size has changed: once more, now it has.
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        Self.log.notice("fit \(id) to \(Int(size.width))x\(Int(size.height)) for \(width)x\(height): \(result.rawValue)")
    }

    /// The part of the window's screen windows may use (no menu bar, no Dock), in the top-left
    /// coordinates windows are placed in.
    private static func visibleArea(around frame: CGRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.height ?? 0
        func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height) }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first { flipped($0.frame).contains(centre) } ?? NSScreen.main ?? NSScreen.screens.first
        return screen.map { flipped($0.visibleFrame) } ?? frame
    }

    private func bringForward(_ id: CGWindowID) {
        guard let pid = Self.owner(id) else { return }
        NSRunningApplication(processIdentifier: pid)?.activate()
        if let window = Self.element(id) {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }
}

/// The window number behind an Accessibility window: private, and what every window manager uses.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
