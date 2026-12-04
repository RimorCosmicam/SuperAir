import SwiftUI
import VisionKit
import AirRemote

/// Pairing: point the camera at the code on the Flip's cover (Settings → iPhone remote).
struct PairView: View {
    @EnvironmentObject private var remote: Remote
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Caps("SuperAir Remote", size: 17)
            Text(remote.status == .refused
                 ? "The code on the Flip was replaced. Scan the new one: Settings → iPhone remote on its cover."
                 : "On the Flip's cover, open Settings → iPhone remote, and scan the code it shows. Both phones need the same Wi-Fi.")
                .font(Theme.font(14, .semibold)).foregroundStyle(Theme.inkDim)
                .fixedSize(horizontal: false, vertical: true)

            ZStack {
                RoundedRectangle(cornerRadius: 22).fill(Theme.card)
                if QRScanner.isAvailable {
                    QRScanner { text in
                        if let pairing = Pairing(link: text) {
                            Haptics.thud()
                            remote.pair(pairing)
                        } else {
                            note = "That code isn't SuperAir's."
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                } else {
                    Text("This iPhone can't scan codes here. Copy the link from the Flip and paste it below.")
                        .font(Theme.font(13, .semibold)).foregroundStyle(Theme.inkDim)
                        .multilineTextAlignment(.center).padding(24)
                }
                RoundedRectangle(cornerRadius: 22).stroke(Theme.edge, lineWidth: 1)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)

            if let note { Text(note).font(Theme.font(13, .semibold)).foregroundStyle(Color(red: 0.94, green: 0.42, blue: 0.35)) }

            Spacer()

            // The camera is the way; a link pasted from elsewhere works too.
            Button {
                if let text = UIPasteboard.general.string, let pairing = Pairing(link: text) {
                    remote.pair(pairing)
                } else {
                    note = "There's no SuperAir link on the clipboard."
                }
            } label: {
                Caps("Paste a link", size: 12, color: Theme.accent)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
        }
        .padding(20)
    }
}

/// VisionKit's live scanner, for QR codes only.
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, recognizesMultipleItems: false,
                                                isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.found = found
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var found: (String) -> Void
        private var last: String?

        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in items {
                guard case let .barcode(code) = item, let text = code.payloadStringValue, text != last else { continue }
                last = text
                found(text)
                return
            }
        }
    }
}
