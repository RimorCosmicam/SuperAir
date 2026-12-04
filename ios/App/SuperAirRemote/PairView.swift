import SwiftUI
import VisionKit
import AirRemote

/// Pairing: the package's `PairScreen`, with the camera reading the code on the Flip's cover.
struct PairView: View {
    @EnvironmentObject private var remote: Remote
    @State private var note: String?

    var body: some View {
        PairScreen(refused: remote.status == .refused, note: note, paste: paste) {
            if QRScanner.isAvailable {
                QRScanner { found($0) }
            } else {
                Detail("This iPhone can't scan codes. Copy the link from the Flip and paste it below.", size: 12)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.08))
            }
        }
    }

    private func found(_ text: String) {
        guard let pairing = Pairing(link: text) else {
            note = "That code isn't SuperAir's."
            return
        }
        note = nil
        Haptics.thud()
        remote.pair(pairing)
    }

    private func paste() {
        guard let text = UIPasteboard.general.string, Pairing(link: text) != nil else {
            note = "There's no SuperAir link on the clipboard."
            return
        }
        found(text)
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
