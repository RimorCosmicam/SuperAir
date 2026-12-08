import AppKit
import ScreenCaptureKit

/// A window of the Mac's, shown where it is while its row in the Mac App list is under the mouse:
/// the screen dims and the window's own picture sits over it, outlined in gold, even if other
/// windows cover it. So two windows of one app with the same name are told apart by looking.
///
/// A window on the glasses' display (or off every screen) is shown in the middle of the screen
/// the list is on instead. Nothing here takes a click: it all goes through to what is under it.
@MainActor
final class WindowPeek {
    private var panel: NSPanel?
    private var shown: Int?
    private var pictures: [Int: CGImage] = [:]
    private var content: SCShareableContent?

    /// A new list: its windows are captured afresh.
    func reset() {
        hide()
        pictures = [:]
        content = nil
    }

    func show(_ id: Int, near screen: NSScreen?) {
        shown = id
        Task {
            guard let picture = await picture(id), shown == id,
                  let frame = Self.frame(of: id) else { return }
            present(picture, frame: frame, near: screen ?? NSScreen.main)
        }
    }

    /// Off a row: hidden, unless the mouse is already on another one.
    func hide(_ id: Int) {
        if shown == id { hide() }
    }

    func hide() {
        shown = nil
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    // ------------------------------------------------------------------ the picture

    private func picture(_ id: Int) async -> CGImage? {
        if let picture = pictures[id] { return picture }
        if content == nil { content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) }
        guard let window = content?.windows.first(where: { Int($0.windowID) == id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(Int(window.frame.width * scale), 1)
        config.height = max(Int(window.frame.height * scale), 1)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        pictures[id] = image
        return image
    }

    /// The window's frame in AppKit's coordinates (from the bottom left of the main screen).
    private static func frame(of id: Int) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? [String: CGFloat],
              let main = NSScreen.screens.first else { return nil }
        let x = b["X"] ?? 0, y = b["Y"] ?? 0, w = b["Width"] ?? 0, h = b["Height"] ?? 0
        return CGRect(x: x, y: main.frame.maxY - y - h, width: w, height: h)
    }

    // ------------------------------------------------------------------ the overlay

    private func present(_ picture: CGImage, frame: CGRect, near list: NSScreen?) {
        // Where it is, if that is the screen the list is on; otherwise in the middle of that screen.
        guard let screen = list ?? NSScreen.screens.first else { return }
        var at = frame
        if !screen.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
            let room = screen.visibleFrame.insetBy(dx: screen.visibleFrame.width * 0.15, dy: screen.visibleFrame.height * 0.15)
            let fit = min(room.width / frame.width, room.height / frame.height, 1)
            at.size = CGSize(width: frame.width * fit, height: frame.height * fit)
            at.origin = CGPoint(x: room.midX - at.width / 2, y: room.midY - at.height / 2)
        }

        let panel = self.panel ?? Self.makePanel()
        panel.setFrame(screen.frame, display: false)
        let root = panel.contentView!
        root.subviews.forEach { $0.removeFromSuperview() }

        let local = at.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        let image = NSView(frame: local)
        image.wantsLayer = true
        image.layer?.contents = picture
        image.layer?.contentsGravity = .resizeAspect
        image.layer?.cornerRadius = 10
        image.layer?.masksToBounds = true
        let outline = NSView(frame: local.insetBy(dx: -3, dy: -3))
        outline.wantsLayer = true
        outline.layer?.cornerRadius = 13
        outline.layer?.borderWidth = 3
        outline.layer?.borderColor = NSColor(red: 0xD8 / 255, green: 0xA6 / 255, blue: 0x28 / 255, alpha: 1).cgColor
        outline.layer?.shadowColor = NSColor.black.cgColor
        outline.layer?.shadowOpacity = 0.6
        outline.layer?.shadowRadius = 24
        root.addSubview(image)
        root.addSubview(outline)

        if self.panel == nil {
            self.panel = panel
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.45)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // Over the windows, under the list.
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSView()
        return panel
    }
}
