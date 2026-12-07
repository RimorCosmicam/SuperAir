import Foundation
import CoreGraphics
import CGVirtualDisplay

/// The Mac's display for the glasses: a monitor macOS believes in, with no cable behind it.
///
/// It is as many pixels as the panel on the glasses, at 1x, so nothing is scaled on either side,
/// and it follows the panel when it is resized on the cover. It lives as long as this object does:
/// hiding the Mac from the glasses keeps it (and the windows on it) unless asked otherwise.
final class VirtualScreen {
    private var display: CGVirtualDisplay?
    private(set) var size: (width: Int, height: Int) = (0, 0)

    var id: CGDirectDisplayID? { display?.displayID }
    var exists: Bool { display != nil }

    /// The sizes the display offers, as macOS knows them.
    private var modes: [Size] = []

    struct Size: Hashable { let width: Int; let height: Int }

    /// Even, and within what the display can be: H.264 wants even sizes.
    static func fitted(_ width: Int, _ height: Int) -> Size {
        Size(width: min(max(width, 480), 3840) & ~1, height: min(max(height, 360), 2160) & ~1)
    }

    /// The display, made or set to this size.
    ///
    /// `sizes` is every size the panel could take. The display is given all of them as its modes,
    /// once, and a resize switches mode, as a monitor changes resolution, so the windows on it
    /// stay on it. Giving the display a new list of modes remakes it in macOS's eyes, and macOS
    /// moves its windows to the MacBook's screen, so that happens only for a size it lacks.
    @discardableResult
    func ensure(width: Int, height: Int, sizes: [(Int, Int)] = []) -> CGDirectDisplayID? {
        let target = Self.fitted(width, height)
        if display == nil {
            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.setDispatchQueue(DispatchQueue.main)
            descriptor.name = "SuperAir"
            descriptor.maxPixelsWide = 3840
            descriptor.maxPixelsHigh = 2160
            // A large screen a few metres off, as the glasses show it: about 30 pixels an inch,
            // so macOS offers no scaled modes of its own.
            descriptor.sizeInMillimeters = CGSize(width: 1818.0 / 30 * 25.4, height: 982.0 / 30 * 25.4)
            descriptor.vendorID = 0x5341
            descriptor.productID = 0x4952
            descriptor.serialNum = 1
            descriptor.terminationHandler = { _, _ in }
            display = CGVirtualDisplay(descriptor: descriptor)
            size = (0, 0)
            modes = []
        }
        guard let display else { return nil }
        let wanted = [target] + sizes.map { Self.fitted($0.0, $0.1) }
        if wanted.contains(where: { !modes.contains($0) }) {
            // The target first: a display takes the first of its modes.
            var all = [target]
            for size in wanted + modes where !all.contains(size) { all.append(size) }
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = 0
            settings.modes = all.prefix(40).map { CGVirtualDisplayMode(width: UInt($0.width), height: UInt($0.height), refreshRate: 60) }
            if display.applySettings(settings) { modes = Array(all.prefix(40)); size = (target.width, target.height) }
            arrange()
        }
        if current() != target {
            // macOS picks a mode of its own for a display given new ones, and offers them for a
            // switch a moment later: try until it takes.
            for attempt in 0..<30 {
                if switchMode(to: target), current() == target { break }
                if attempt < 29 { usleep(100_000) }
            }
            arrange()
        }
        size = current().map { ($0.width, $0.height) } ?? (target.width, target.height)
        return display.displayID
    }

    /// The display's size now, as macOS has it.
    private func current() -> Size? {
        guard let id = display?.displayID, let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        return Size(width: mode.pixelWidth, height: mode.pixelHeight)
    }

    private func switchMode(to target: Size) -> Bool {
        guard let id = display?.displayID,
              let all = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode],
              let mode = all.first(where: { $0.pixelWidth == target.width && $0.pixelHeight == target.height }) else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return false }
        CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    /// macOS puts a display that changed where it likes: put it back, now and again once macOS
    /// has finished arranging.
    private func arrange() {
        for delay in [0.0, 0.6, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.placeAbove() }
        }
    }

    /// Above the MacBook's own screen, centred on it: the glasses are where you look up to, so the
    /// cursor goes up off the top of the MacBook's screen onto them.
    func placeAbove() {
        guard let id = display?.displayID else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        let online = ids.prefix(Int(count)).filter { $0 != id }
        guard let below = online.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? online.first else { return }
        let base = CGDisplayBounds(below), mine = CGDisplayBounds(id)
        guard mine.width > 0 else { return }
        let x = Int32((base.midX - mine.width / 2).rounded()), y = Int32((base.minY - mine.height).rounded())
        if Int32(mine.minX) == x, Int32(mine.minY) == y { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayOrigin(config, id, x, y)
        CGCompleteDisplayConfiguration(config, .permanently)
    }

    func remove() {
        display = nil
        size = (0, 0)
        modes = []
    }
}
