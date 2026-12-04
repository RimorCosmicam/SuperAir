import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Draws the app icon: SuperAir's own, the six cells of the grid on the glasses, two of them gold.
// The same rectangles as app/src/main/res/drawable/ic_launcher_foreground.xml, scaled up.
//
//   swift scripts/icon.swift App/SuperAirRemote/Assets.xcassets/AppIcon.appiconset/icon-1024.png

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

let gold = CGColor(red: 0xD8 / 255.0, green: 0xA6 / 255.0, blue: 0x28 / 255.0, alpha: 1)
let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
// The Android shapes span x 30…78 and y 38…69 of a 108 viewport. Fill about 62% of the icon.
let scale = CGFloat(size) * 0.62 / 48
let originX = (CGFloat(size) - 48 * scale) / 2 - 30 * scale
let originY = (CGFloat(size) - 31 * scale) / 2 - 38 * scale
let cells: [(CGFloat, CGFloat, CGFloat, CGColor)] = [
    (30, 38, 18, gold), (51, 38, 12, white), (66, 38, 12, white),
    (30, 55, 12, white), (45, 55, 18, gold), (66, 55, 12, white),
]
for (x, y, w, color) in cells {
    ctx.setFillColor(color)
    // CoreGraphics counts y up from the bottom; the Android drawing counts down from the top.
    let rect = CGRect(x: originX + x * scale, y: CGFloat(size) - (originY + (y + 14) * scale), width: w * scale, height: 14 * scale)
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 1.2 * scale, cornerHeight: 1.2 * scale, transform: nil))
    ctx.fillPath()
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("wrote \(out.path)")
