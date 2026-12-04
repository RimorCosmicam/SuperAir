import SwiftUI

/// Pairing, as a Mont full-screen moment: the stripes carry the state (mustard while pairing, red
/// when the Flip refused the old code), and on them one card with the wordmark, one detail line,
/// the camera, and the rows. No close in a corner: the last row is the way out.
public struct PairScreen<Scanner: View>: View {
    var refused: Bool
    var note: String?
    var travel: Double?
    var paste: () -> Void
    var scanner: Scanner

    public init(refused: Bool, note: String? = nil, travel: Double? = nil, paste: @escaping () -> Void,
                @ViewBuilder scanner: () -> Scanner) {
        self.refused = refused
        self.note = note
        self.travel = travel
        self.paste = paste
        self.scanner = scanner()
    }

    public var body: some View {
        ZStack {
            Stripes(refused ? Look.danger : Look.accent, .black, travel: travel).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                Wordmark(size: 40)
                Caps("iPhone remote", size: 11, tracking: 2, color: Look.inkDim).padding(.top, 2)
                Detail(refused
                       ? "The Flip has a new code, so this iPhone's is no longer accepted. On its cover, open Settings → iPhone remote and scan the new one."
                       : "On the Flip's cover, open Settings → iPhone remote and scan the code it shows. Both phones need the same Wi-Fi.",
                       size: 12, color: Color.white.opacity(0.62))
                    .padding(.top, 14)
                scanner
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .clipped()
                    .padding(.top, 16)
                if let note {
                    Detail(note, size: 12, color: Color(red: 0.94, green: 0.42, blue: 0.35)).padding(.top, 10)
                }
                Button(action: paste) {
                    Caps("Paste a link", size: 15, tracking: 0.5, color: Color.white.opacity(0.92))
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
            }
            .padding(.leading, 22)
            .padding(.top, 22)
            .padding(.trailing, 18)
            .padding(.bottom, 12)
            .background(Look.surface)
            .padding(.horizontal, 18)
        }
    }
}
