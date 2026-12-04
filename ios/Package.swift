// swift-tools-version:5.9
import PackageDescription

// SuperAir Remote: the iPhone app that works SuperAir's glasses from an iPhone.
//
// Everything that is not UIKit lives in AirRemote and builds with only the Command Line Tools, so
// the input engine and the link to the Flip are compiled and tested on a Mac with no Xcode. The
// app itself (App/) is compiled only on a GitHub runner; see project.yml.
let package = Package(
    name: "SuperAirRemote",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "AirRemote", targets: ["AirRemote"]),
    ],
    targets: [
        // TheHud's input engine (Input/) and the link to the Flip (Link/).
        .target(name: "AirRemote"),

        // A Mac stand-in for the iPhone: pairs from a superair:// link, connects, and moves the
        // cursor, so the link is tested against the real phone without an iPhone.
        .executableTarget(name: "remotecli", dependencies: ["AirRemote"]),

        // An executable rather than a test target: XCTest ships with Xcode, and this machine has
        // only the Command Line Tools. It exits non-zero on failure, here and on a runner alike.
        .executableTarget(name: "remotetests", dependencies: ["AirRemote"]),
    ]
)
