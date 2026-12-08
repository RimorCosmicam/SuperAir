import SwiftUI
import CoreText

/// SuperAir's look, as the cover draws it: black, white carried by opacity, one gold accent that
/// always means a state, and Poppins (the Mont language's face) in Black for every label.
///
/// The numbers are the cover's own. The cover is about 400dp across and an iPhone about 393pt, so
/// the cover's dp are used as points unchanged, and the two screens are the same design.
public enum Look {
    public static let accent = Color(red: 0xD8 / 255, green: 0xA6 / 255, blue: 0x28 / 255)
    public static let ink = Color.white
    public static let inkDim = Color.white.opacity(0.55)
    public static let inkFaint = Color.white.opacity(0.28)
    /// The hairline round a cell or a card.
    public static let edge = Color.white.opacity(0.09)
    /// A card on the Remote pad.
    public static let card = Color(red: 0x17 / 255, green: 0x17 / 255, blue: 0x17 / 255)
    /// An app in the miniature.
    public static let chip = Color(red: 0x24 / 255, green: 0x24 / 255, blue: 0x24 / 255)
    /// Mont's surface: black, with what is behind faintly through the last eight percent.
    public static let surface = Color.black.opacity(0.92)
    public static let danger = Color(red: 0xC0 / 255, green: 0x39 / 255, blue: 0x2B / 255)
    public static let live = Color(red: 0x2E / 255, green: 0x9E / 255, blue: 0x5B / 255)

    public enum Weight: String, CaseIterable {
        case thin = "Poppins-Thin", light = "Poppins-Light", regular = "Poppins-Regular"
        case semibold = "Poppins-SemiBold", black = "Poppins-Black"

        var file: String {
            switch self {
            case .thin: "poppins_thin"
            case .light: "poppins_light"
            case .regular: "poppins_regular"
            case .semibold: "poppins_semibold"
            case .black: "poppins_black"
            }
        }
    }

    private static let registered: Void = {
        // The Mac's menu-bar app carries the fonts in its Resources, where SwiftPM's own lookup
        // does not go (it wants them beside Contents, which would break the app's signature).
        let bundle = Bundle.main.url(forResource: "SuperAirRemote_AirRemote", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? Bundle.module
        for weight in Weight.allCases {
            guard let url = bundle.url(forResource: weight.file, withExtension: "ttf", subdirectory: "Fonts")
                ?? bundle.url(forResource: weight.file, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    /// Registers the fonts once; safe to call any number of times.
    public static func bootstrap() { _ = registered }

    /// Fixed size on purpose: Mont's sizes are designed, not scaled with Dynamic Type.
    public static func mont(_ size: CGFloat, _ weight: Weight = .black) -> Font {
        bootstrap()
        return .custom(weight.rawValue, fixedSize: size)
    }
}

/// A label in the cover's caps: Poppins Black, upper case, tracked.
public struct Caps: View {
    let text: String
    let size: CGFloat
    let tracking: CGFloat
    let color: Color

    public init(_ text: String, size: CGFloat = 12, tracking: CGFloat = 2, color: Color = Look.ink) {
        self.text = text
        self.size = size
        self.tracking = tracking
        self.color = color
    }

    public var body: some View {
        Text(text.uppercased()).font(Look.mont(size)).tracking(tracking).foregroundStyle(color)
            .lineLimit(1)
    }
}

/// A line of prose under a label: SemiBold, sentence case, dim.
public struct Detail: View {
    let text: String
    let size: CGFloat
    let color: Color

    public init(_ text: String, size: CGFloat = 13, color: Color = Look.inkDim) {
        self.text = text
        self.size = size
        self.color = color
    }

    public var body: some View {
        Text(text).font(Look.mont(size, .semibold)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}
