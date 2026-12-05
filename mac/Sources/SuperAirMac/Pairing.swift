import AppKit
import AVFoundation
import Vision
import Security
import MacLink

/// The pairing, in the Keychain: its key types into the Flip, so it is not left in a plist.
enum PairingStore {
    private static let service = "dev.superair.mac"
    private static let account = "flip"

    static func load() -> Pairing? {
        if let link = ProcessInfo.processInfo.environment["SUPERAIR_LINK"] { return Pairing(link: link) }
        var item: CFTypeRef?
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                      kSecAttrAccount: account, kSecReturnData: true]
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    static func save(_ pairing: Pairing?) {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(query as CFDictionary)
        guard let pairing, let data = try? JSONEncoder().encode(pairing) else { return }
        var add = query
        add[kSecValueData] = data
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Pairing with the Flip: the Mac's camera reads the QR code on the cover (Settings, iPhone
/// remote), the same one the iPhone scans. A superair:// link on the clipboard works too.
final class PairWindow: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "superair.scan")
    private var done: ((Pairing) -> Void)?
    private var note: NSTextField?
    private var finished = false

    func show(_ done: @escaping (Pairing) -> Void) {
        self.done = done
        finished = false
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }

        let size = NSSize(width: 440, height: 420)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.title = "Pair with the Flip"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.backgroundColor = .black
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor

        let camera = NSView(frame: NSRect(x: 20, y: 110, width: 400, height: 290))
        camera.wantsLayer = true
        camera.layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        camera.layer?.cornerRadius = 18
        camera.layer?.masksToBounds = true
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = camera.bounds
        camera.layer?.addSublayer(preview)
        view.addSubview(camera)

        let note = NSTextField(wrappingLabelWithString: "On the Flip's cover: APPS, Settings, iPhone remote. Hold the code up to the camera.")
        note.frame = NSRect(x: 20, y: 56, width: 400, height: 40)
        note.textColor = NSColor(white: 1, alpha: 0.55)
        note.font = .systemFont(ofSize: 12, weight: .semibold)
        view.addSubview(note)
        self.note = note

        let paste = NSButton(title: "Paste link", target: self, action: #selector(pasteLink))
        paste.frame = NSRect(x: 20, y: 16, width: 120, height: 30)
        paste.bezelStyle = .rounded
        view.addSubview(paste)

        window.contentView = view
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startCamera()
    }

    private func startCamera() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            guard granted, let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                DispatchQueue.main.async { self.note?.stringValue = "No camera to read the code with. Copy the link and paste it." }
                return
            }
            self.queue.async {
                self.session.beginConfiguration()
                if self.session.inputs.isEmpty, self.session.canAddInput(input) { self.session.addInput(input) }
                if self.session.outputs.isEmpty {
                    let output = AVCaptureVideoDataOutput()
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: self.queue)
                    if self.session.canAddOutput(output) { self.session.addOutput(output) }
                }
                self.session.commitConfiguration()
                self.session.startRunning()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finished, let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cvPixelBuffer: pixels).perform([request])
        for result in request.results ?? [] {
            if let text = result.payloadStringValue, let pairing = Pairing(link: text) {
                finished = true
                DispatchQueue.main.async { self.finish(pairing) }
                return
            }
        }
    }

    @objc private func pasteLink() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        if let pairing = Pairing(link: text) { finish(pairing) } else {
            note?.stringValue = "The clipboard has no superair:// link."
        }
    }

    private func finish(_ pairing: Pairing) {
        done?(pairing)
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        queue.async { self.session.stopRunning() }
    }
}
