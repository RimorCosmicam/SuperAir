// swift-tools-version:5.9
import PackageDescription

// SuperAir for the Mac: a menu-bar icon that puts the Mac on the glasses.
//
// It makes a display of its own (or takes the Mac's own screen), captures it, encodes it as H.264
// and sends it to SuperAir on the Flip, which shows it as a panel on the desk and sends the
// cover's touchpad back as the Mac's mouse and keyboard. Builds with the Command Line Tools:
// `scripts/bundle.sh` makes SuperAir.app.
let package = Package(
    name: "SuperAirMac",
    platforms: [.macOS(.v14)],
    // The iPhone remote's look and its miniature of the desk, which the menu-bar icon opens too.
    dependencies: [.package(path: "../ios")],
    targets: [
        // CoreGraphics' virtual displays: private API, declared here, as DeskPad and BetterDisplay do.
        .target(name: "CGVirtualDisplay"),

        // The link to the Flip and the video framing: no AppKit, so the fake Flip shares it.
        .target(name: "MacLink"),

        // The menu-bar app.
        .executableTarget(name: "SuperAirMac", dependencies: ["CGVirtualDisplay", "MacLink",
                                                            .product(name: "AirRemote", package: "ios")]),

        // A stand-in for the Flip on this Mac: takes the connection, asks for the screen, decodes
        // what arrives and writes it to a PNG, so the whole Mac side is tested without the phone.
        .executableTarget(name: "fakeflip", dependencies: ["MacLink"]),
    ]
)
