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
    /// Home as the cover's APPS tab shows it.
    @Published private(set) var home = HomeState()
    /// Home's round icons, by package: kept on disk, asked of the Flip once for each new one.
    @Published private(set) var rounds: [String: CGImage] = [:]

    private let link = RemoteLink()
    /// Packages asked for on this connection, so each is asked for once.
    private var asked = Set<String>()

    init() {
        link.onProblem = { [weak self] in self?.problem = $0 }
        link.onState = { [weak self] in self?.state = $0 }
        link.onIcon = { [weak self] pkg, png in
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
            self?.icons[pkg] = image
        }
        link.onHome = { [weak self] in
            self?.home = $0
            self?.askForRounds()
        }
        link.onRound = { [weak self] pkg, png in
            guard let image = Self.image(png) else { return }
            self?.rounds[pkg] = image
            RoundCache.save(pkg, png)
        }
        link.onStatus = { [weak self] status in
            self?.status = status
            if case .connected = status {} else { self?.asked = [] }
        }
        rounds = RoundCache.loadAll()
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
        home = HomeState()
        link.disconnect()
    }

    /// The round icons Home draws and this phone has not got, asked for in one line.
    private func askForRounds() {
        let missing = home.packages.subtracting(rounds.keys).subtracting(asked).filter { !$0.isEmpty }
        guard !missing.isEmpty else { return }
        asked.formUnion(missing)
        link.send(RemoteWire.icons(missing.sorted()))
    }

    private static func image(_ png: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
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

/// Home's round icons on disk, one PNG a package, in Caches: the Flip draws them once.
enum RoundCache {
    private static var folder: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let folder = caches.appendingPathComponent("rounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func file(_ pkg: String) -> URL? {
        let name = pkg.replacingOccurrences(of: "/", with: "_")
        return folder?.appendingPathComponent(name + ".png")
    }

    static func save(_ pkg: String, _ png: Data) {
        guard let file = file(pkg) else { return }
        try? png.write(to: file, options: .atomic)
    }

    static func loadAll() -> [String: CGImage] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [:] }
        var all: [String: CGImage] = [:]
        for file in files where file.pathExtension == "png" {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            all[file.deletingPathExtension().lastPathComponent] = image
        }
        return all
    }
}

enum Haptics {
    static func tick() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func thud() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
}
