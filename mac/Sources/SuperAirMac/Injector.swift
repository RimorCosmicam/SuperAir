import AppKit
import CoreGraphics
import ApplicationServices

/// The cover's touchpad and keyboard, as the Mac's own mouse and keys on the shown display.
///
/// The Flip sends where the cursor is as 0..1 of the panel; that becomes a point on the display
/// (through the letterbox, when the Mac's own screen is fitted into a panel of another shape).
/// Posting events needs Accessibility, which macOS asks for the first time.
final class Injector {
    var displayID: CGDirectDisplayID?
    /// Where the display's picture sits in the panel, 0..1.
    var content = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// While set, input is for one window: where it is on the Mac, and where it sits in its frames.
    var window: (frame: CGRect, content: CGRect)?

    private var down = false
    private var clicks = 1
    private var lastDown: (time: TimeInterval, at: CGPoint)?
    private let source = CGEventSource(stateID: .hidSystemState)

    static var trusted: Bool { AXIsProcessTrusted() }

    static func askForTrust() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    private func point(_ x: Double, _ y: Double) -> CGPoint? {
        if let window {
            let u = min(max((x - window.content.minX) / window.content.width, 0), 0.9999)
            let v = min(max((y - window.content.minY) / window.content.height, 0), 0.9999)
            return CGPoint(x: window.frame.minX + u * window.frame.width, y: window.frame.minY + v * window.frame.height)
        }
        guard let displayID else { return nil }
        let bounds = CGDisplayBounds(displayID)
        let u = min(max((x - content.minX) / content.width, 0), 0.9999)
        let v = min(max((y - content.minY) / content.height, 0), 0.9999)
        return CGPoint(x: bounds.minX + u * bounds.width, y: bounds.minY + v * bounds.height)
    }

    func handle(_ m: [String: Any]) {
        let x = m["x"] as? Double ?? 0, y = m["y"] as? Double ?? 0
        switch m["t"] as? String {
        case "mouse":
            guard let at = point(x, y) else { return }
            switch m["p"] as? String {
            case "move": post(down ? .leftMouseDragged : .mouseMoved, at, .left)
            case "drag": post(.leftMouseDragged, at, .left)
            case "down":
                let now = ProcessInfo.processInfo.systemUptime
                if let last = lastDown, now - last.time < NSEvent.doubleClickInterval,
                   abs(last.at.x - at.x) < 6, abs(last.at.y - at.y) < 6 {
                    clicks += 1
                } else {
                    clicks = 1
                }
                lastDown = (now, at)
                down = true
                post(.leftMouseDown, at, .left)
            case "up":
                down = false
                post(.leftMouseUp, at, .left)
            default: break
            }
        case "right":
            guard let at = point(x, y) else { return }
            clicks = 1
            post(.rightMouseDown, at, .right)
            post(.rightMouseUp, at, .right)
        case "scroll":
            if let at = point(x, y) { post(.mouseMoved, at, .left) }
            // The touchpad counts in notches, as Android's wheel does; a notch is about 32 points.
            let dy = (m["dy"] as? Double ?? 0) * 32, dx = (m["dx"] as? Double ?? 0) * 32
            CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                    wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)?.post(tap: .cghidEventTap)
        case "text":
            type(m["s"] as? String ?? "")
        case "key":
            key(m["code"] as? Int ?? 0, meta: m["meta"] as? Int ?? 0)
        default: break
        }
    }

    private func post(_ type: CGEventType, _ at: CGPoint, _ button: CGMouseButton) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button) else { return }
        if type == .leftMouseDown || type == .leftMouseUp || type == .rightMouseDown || type == .rightMouseUp {
            event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        }
        event.post(tap: .cghidEventTap)
    }

    private func type(_ text: String) {
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            i += chunk.count
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                event.post(tap: .cghidEventTap)
            }
        }
    }

    /// An Android key code and meta state, as the Mac's key. Control becomes Command, so the
    /// shortcuts typed on the phone (copy, paste, undo) do on the Mac what they did there.
    private func key(_ code: Int, meta: Int) {
        guard let mac = Self.keys[code] else { return }
        var flags: CGEventFlags = []
        if meta & 0x1 != 0 { flags.insert(.maskShift) }
        if meta & 0x2 != 0 { flags.insert(.maskAlternate) }
        if meta & 0x1000 != 0 { flags.insert(.maskCommand) }
        if meta & 0x10000 != 0 { flags.insert(.maskCommand) }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: mac, keyDown: down) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    /// Android's key codes to the Mac's virtual keys.
    private static let keys: [Int: CGKeyCode] = {
        var k: [Int: CGKeyCode] = [
            66: 0x24, 160: 0x4C,           // enter, numpad enter
            67: 0x33, 112: 0x75,           // backspace, forward delete
            61: 0x30, 62: 0x31, 111: 0x35, // tab, space, escape
            19: 0x7E, 20: 0x7D, 21: 0x7B, 22: 0x7C, // arrows
            122: 0x73, 123: 0x77, 92: 0x74, 93: 0x79, // home, end, page up, page down
        ]
        // A to Z, Android 29...54.
        let letters: [CGKeyCode] = [0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
                                    0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06]
        for (i, code) in letters.enumerated() { k[29 + i] = code }
        // 0 to 9, Android 7...16.
        let digits: [CGKeyCode] = [0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]
        for (i, code) in digits.enumerated() { k[7 + i] = code }
        return k
    }()
}
