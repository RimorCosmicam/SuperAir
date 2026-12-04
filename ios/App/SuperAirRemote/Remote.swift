import SwiftUI
import Security
import ImageIO
import AirRemote

/// The app's one piece of state: the Flip it is paired with, the link to it, and what the Flip
/// last said about itself.
@MainActor
final class Remote: ObservableObject {
    @Published private(set) var status: RemoteLink.Status = .off
    @Published private(set) var problem: RemoteLink.Problem?
    @Published private(set) var state = RemoteState()
    @Published private(set) var pairing: Pairing?
    /// The open apps' icons, by package, as the Flip sent them.
    @Published private(set) var icons: [String: CGImage] = [:]

    private let link = RemoteLink()

    init() {
        link.onStatus = { [weak self] in self?.status = $0 }
        link.onProblem = { [weak self] in self?.problem = $0 }
        link.onState = { [weak self] in self?.state = $0 }
        link.onIcon = { [weak self] pkg, png in
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
            self?.icons[pkg] = image
        }
        pairing = PairingStore.load()
    }

    var connected: Bool { link.isConnected }

    var flipName: String {
        if case let .connected(name) = status { return name }
        return "Flip"
    }

    /// A code scanned off the Flip's cover.
    func pair(_ new: Pairing) {
        PairingStore.save(new)
        pairing = new
        link.connect(new)
    }

    func forget() {
        PairingStore.save(nil)
        pairing = nil
        state = RemoteState()
        link.disconnect()
    }

    /// iOS takes the socket away in the background; the link is let go and made again on return.
    func resume() {
        if let pairing, !link.isConnected { link.connect(pairing) }
    }

    func suspend() {
        guard pairing != nil else { return }
        link.disconnect()
        state = RemoteState()
    }

    func send(_ message: [String: Any]) { link.send(message) }
}

/// The pairing lives in the Keychain: it holds the key that types into the Flip.
enum PairingStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.superair.remote",
        kSecAttrAccount as String: "pairing",
    ]

    static func load() -> Pairing? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Pairing.self, from: data)
    }

    static func save(_ pairing: Pairing?) {
        SecItemDelete(query as CFDictionary)
        guard let pairing, let data = try? JSONEncoder().encode(pairing) else { return }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

enum Haptics {
    static func tick() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func thud() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
}
