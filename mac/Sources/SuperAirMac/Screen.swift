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

    /// The display, made or set to this size. Sizes are even: H.264 wants them so.
    @discardableResult
    func ensure(width: Int, height: Int) -> CGDirectDisplayID? {
        let w = min(max(width, 640), 3840) & ~1
        let h = min(max(height, 360), 2160) & ~1
        if display == nil {
            let descriptor = CGVirtualDisplayDescriptor()
            descriptor.setDispatchQueue(DispatchQueue.main)
            descriptor.name = "SuperAir"
            descriptor.maxPixelsWide = 3840
            descriptor.maxPixelsHigh = 2160
            // A large screen a few metres off, as the glasses show it: about 30 pixels an inch,
            // so macOS offers no scaled modes of its own.
            descriptor.sizeInMillimeters = CGSize(width: Double(w) / 30 * 25.4, height: Double(h) / 30 * 25.4)
            descriptor.vendorID = 0x5341
            descriptor.productID = 0x4952
            descriptor.serialNum = 1
            descriptor.terminationHandler = { _, _ in }
            display = CGVirtualDisplay(descriptor: descriptor)
            size = (0, 0)
        }
        guard let display else { return nil }
        if size != (w, h) {
            let settings = CGVirtualDisplaySettings()
            settings.hiDPI = 0
            settings.modes = [CGVirtualDisplayMode(width: UInt(w), height: UInt(h), refreshRate: 60)]
            if display.applySettings(settings) { size = (w, h) }
            // macOS puts a new display (or one that changed size) where it likes: put it back,
            // now and again once macOS has finished arranging.
            for delay in [0.0, 0.6, 2.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.placeAbove() }
            }
        }
        return display.displayID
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
    }
}
