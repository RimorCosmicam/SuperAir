import Foundation
import Network
import CryptoKit

// The link to SuperAir on the Flip, taken from TheHud's Remote Connect.
//
// The Flip listens on the local network and shows a QR code on its cover: its id, its address and
// a secret key. This end connects, answers the Flip's random challenge with an HMAC of it under
// the key and sends a nonce of its own. From then on every line both ways is sealed with
// ChaCha20-Poly1305, under keys derived from the secret and both nonces: this link types into any
// app on the Flip, passwords included. The Flip is also on Bonjour as `_superair._tcp`, named by
// its id, so it is found again when its address changes.

/// What the QR code says, kept once scanned.
public struct Pairing: Codable, Equatable, Sendable {
    public var id: String
    public var key: Data
    public var host: String
    public var port: UInt16

    public static let scheme = "superair"
    public static let service = "_superair._tcp"
    public static let defaultPort: UInt16 = 47826

    public init(id: String, key: Data, host: String, port: UInt16) {
        self.id = id
        self.key = key
        self.host = host
        self.port = port
    }

    /// `superair://pair?id=…&k=…&h=…&p=…`, the key in unpadded base64url.
    public init?(link: String) {
        guard let components = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == Self.scheme, components.host == "pair" else { return nil }
        let items = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                               uniquingKeysWith: { first, _ in first })
        guard let id = items["id"], !id.isEmpty, let k = items["k"], let key = Data(base64URL: k),
              key.count >= 16 else { return nil }
        self.init(id: id, key: key, host: items["h"] ?? "", port: UInt16(items["p"] ?? "") ?? Self.defaultPort)
    }

    /// The Bonjour name the Flip advertises.
    public var serviceName: String { "SuperAir-\(id)" }

    /// The answer to the Flip's challenge.
    public func proof(for nonce: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: nonce, using: SymmetricKey(data: key)))
    }
}

extension Data {
    init?(base64URL string: String) {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
}

/// The sealed lines after the challenge.
///
/// Each line is the base64 of ChaCha20-Poly1305's ciphertext and tag. The nonce is never sent: it is
/// a counter each end keeps, one per direction, so a line replayed, dropped or reordered does not
/// open, and the connection ends.
public struct Sealer: Sendable {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    /// Keys for this end. `isFlip` is false for the iPhone, which sends c2s and receives s2c.
    public init(secret: Data, flipNonce: Data, phoneNonce: Data, isFlip: Bool = false) {
        let salt = flipNonce + phoneNonce
        func derive(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt,
                                   info: Data(info.utf8), outputByteCount: 32)
        }
        let c2s = derive("superair c2s"), s2c = derive("superair s2c")
        sendKey = isFlip ? s2c : c2s
        receiveKey = isFlip ? c2s : s2c
    }

    public static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        for i in 0..<8 { bytes[4 + i] = UInt8(truncatingIfNeeded: counter >> (56 - 8 * UInt64(i))) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    public mutating func seal(_ plain: Data) -> String {
        let box = try! ChaChaPoly.seal(plain, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        return (box.ciphertext + box.tag).base64EncodedString()
    }

    public mutating func open(_ line: String) -> Data? {
        guard let sealed = Data(base64Encoded: line), sealed.count >= 16 else { return nil }
        let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(received),
                                            ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        guard let box, let plain = try? ChaChaPoly.open(box, using: receiveKey) else { return nil }
        received += 1
        return plain
    }
}

/// The Flip, as the iPhone draws it.
public struct RemoteState: Equatable, Sendable {
    public struct App: Equatable, Sendable, Identifiable {
        /// The Flip's key for the panel: what a panel action names.
        public var id: Int64
        public var label: String
        public var pkg: String
        public var focused: Bool
        /// Filling the whole glasses; its cells are kept for when it comes back.
        public var full: Bool
        /// Off the glasses for now, kept in its cells; a tap brings it back.
        public var hidden: Bool
        public var x: Int, y: Int, w: Int, h: Int

        public init(id: Int64 = 0, label: String, pkg: String = "", focused: Bool = false, full: Bool = false,
                    hidden: Bool = false, x: Int, y: Int, w: Int = 1, h: Int = 1) {
            self.id = id
            self.hidden = hidden
            self.label = label
            self.pkg = pkg
            self.focused = focused
            self.full = full
            self.x = x
            self.y = y
            self.w = w
            self.h = h
        }
    }
    public var glasses = false
    public var home = false
    public var carrying = false
    /// Home's search or a folder's name wants the keyboard.
    public var typing = false
    public var apps: [App] = []
    /// The desk's page in view (Left, Home, Right, then a page for each fullscreen app), how many
    /// there are, and its name. `apps` are the page's.
    public var page = 1
    public var pages = 3
    public var pageName = "Home"

    public init() {}

    public init(_ o: [String: Any]) {
        glasses = o["glasses"] as? Bool ?? false
        home = o["home"] as? Bool ?? false
        carrying = o["carrying"] as? Bool ?? false
        typing = o["typing"] as? Bool ?? false
        page = o["page"] as? Int ?? 1
        pages = o["pages"] as? Int ?? 3
        pageName = o["pageName"] as? String ?? "Home"
        apps = (o["apps"] as? [[String: Any]] ?? []).map {
            App(id: ($0["id"] as? NSNumber)?.int64Value ?? 0, label: $0["label"] as? String ?? "",
                pkg: $0["pkg"] as? String ?? "", focused: $0["focused"] as? Bool ?? false,
                full: $0["full"] as? Bool ?? false, hidden: $0["hidden"] as? Bool ?? false,
                x: $0["x"] as? Int ?? 0, y: $0["y"] as? Int ?? 0, w: $0["w"] as? Int ?? 1, h: $0["h"] as? Int ?? 1)
        }
    }
}

/// What the miniature does to an app on the glasses, as the cover's does.
public enum PanelAction: Equatable, Sendable {
    /// A tap: focus, or, on the focused app, hide it; a hidden one comes back.
    case tap
    case focus, full, close
    case place(column: Int, row: Int)
    case size(columns: Int, rows: Int)
    /// Carried onto an arrow and held: to the grid page that way (-1 left, 1 right).
    case turn(by: Int)
}

/// The messages to the Flip, as plain JSON objects.
public enum RemoteWire {
    public static func message(for event: GestureEvent) -> [String: Any] {
        func g(_ name: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            ["t": "gesture", "g": name].merging(extra) { $1 }
        }
        switch event {
        case let .move(dx, dy, dragging): return g("move", ["dx": dx, "dy": dy, "drag": dragging])
        case let .click(button, down): return g("click", ["button": button == .left ? 1 : 2, "down": down])
        case let .scroll(v, h): return g("scroll", ["v": v, "h": h])
        case let .scrollFling(vx, vy): return g("fling", ["vx": Double(vx), "vy": Double(vy)])
        case let .pinch(scale): return g("pinch", ["s": Double(scale)])
        case .tapClick: return g("tap")
        case .rightClick: return g("right")
        case .doubleTapDragStart: return g("dragStart")
        case .dragEnd: return g("dragEnd")
        }
    }

    /// The rail: whole scroll notches, as two-finger scrolling sends them.
    public static func rail(_ ticks: Int) -> [String: Any] { ["t": "gesture", "g": "scroll", "v": ticks, "h": 0] }
    /// Remote: the phone pointed, in whole glasses pixels.
    public static func air(dx: Int, dy: Int) -> [String: Any] { ["t": "air", "dx": dx, "dy": dy] }
    /// CLICK held on Remote, or the click corner: down until it is let go.
    public static func button(down: Bool) -> [String: Any] { ["t": "button", "down": down] }
    public static func centre() -> [String: Any] { ["t": "gesture", "g": "centre"] }
    public static func text(_ s: String) -> [String: Any] { ["t": "text", "s": s] }
    public static func key(_ k: String) -> [String: Any] { ["t": "key", "k": k] }
    /// home, back, move (pick up the app under the cursor, or put it down).
    public static func action(_ a: String) -> [String: Any] { ["t": "action", "a": a] }

    /// The miniature's gestures, on the panel the state named.
    public static func panel(_ id: Int64, _ action: PanelAction) -> [String: Any] {
        var o: [String: Any] = ["t": "panel", "id": id]
        switch action {
        case .tap: o["a"] = "tap"
        case .focus: o["a"] = "focus"
        case .full: o["a"] = "full"
        case .close: o["a"] = "close"
        case let .place(c, r): o["a"] = "place"; o["c"] = c; o["r"] = r
        case let .size(w, h): o["a"] = "size"; o["w"] = w; o["h"] = h
        case let .turn(by): o["a"] = "turn"; o["by"] = by
        }
        return o
    }

    static func json(_ object: [String: Any]) -> Data? { try? JSONSerialization.data(withJSONObject: object) }
}

/// The connection to the Flip: kept up while paired, found again by Bonjour when its address
/// changes, retried when it drops.
@MainActor
public final class RemoteLink {
    public enum Status: Equatable, Sendable {
        case off
        case connecting
        /// In, with the Flip's name.
        case connected(String)
        /// Refused: the code was replaced on the Flip, and only scanning the new one gets back in.
        case refused
    }

    public private(set) var status: Status = .off {
        didSet { if status != oldValue { onStatus?(status) } }
    }
    public var onStatus: ((Status) -> Void)?
    public var onState: ((RemoteState) -> Void)?
    /// An app's icon, as PNG, sent once a connection before the first state that names it.
    public var onIcon: ((String, Data) -> Void)?
    /// Home, whenever it changes on the Flip.
    public var onHome: ((HomeState) -> Void)?
    /// A round icon for Home, as PNG, in answer to `RemoteWire.icons`.
    public var onRound: ((String, Data) -> Void)?

    /// Why the Flip has not been reached yet.
    public enum Problem: Equatable, Sendable {
        case localNetworkOff
        case noAnswer(String)
        case notListening
        case offline

        public var title: String {
            switch self {
            case .localNetworkOff: "LOCAL NETWORK IS OFF"
            case .noAnswer: "NO ANSWER FROM THE FLIP"
            case .notListening: "SUPERAIR ISN'T RUNNING"
            case .offline: "THIS IPHONE ISN'T ON WI-FI"
            }
        }

        public var detail: String {
            switch self {
            case .localNetworkOff:
                "Turn on Local Network for SuperAir Remote in Settings, then come back: it keeps trying."
            case let .noAnswer(address):
                "Nothing answered\(address.isEmpty ? "" : " at \(address)"). Both phones need the same Wi-Fi, and the glasses plugged into the Flip."
            case .notListening:
                "SuperAir runs while the glasses are plugged into the Flip. Plug them in: it keeps trying."
            case .offline:
                "Join the same Wi-Fi as the Flip: it keeps trying."
            }
        }
    }

    public private(set) var problem: Problem? {
        didSet { if problem != oldValue { onProblem?(problem) } }
    }
    public var onProblem: ((Problem?) -> Void)?
    public private(set) var pairing: Pairing?

    private let queue = DispatchQueue(label: "superair.remote")
    private var connection: NWConnection?
    private var buffer = Data()
    private var sealer: Sealer?
    private var authed = false
    private var awaitingWelcome = false
    private var attempt = 0
    private var retry: Task<Void, Never>?
    private var pendingName = ""

    public init() {}

    public var isConnected: Bool {
        if case .connected = status { return true }
        return false
    }

    /// Connects, and keeps connecting, until `disconnect`.
    public func connect(_ pairing: Pairing) {
        disconnect()
        self.pairing = pairing
        attempt = 0
        open()
    }

    public func disconnect() {
        retry?.cancel()
        retry = nil
        pairing = nil
        close()
        status = .off
        problem = nil
    }

    public func send(_ object: [String: Any]) {
        guard authed, var sealer, let connection, let data = RemoteWire.json(object) else { return }
        let line = sealer.seal(data) + "\n"
        self.sealer = sealer
        connection.send(content: Data(line.utf8), completion: .idempotent)
    }

    private static var parameters: NWParameters {
        let parameters = NWParameters.tcp
        if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.connectionTimeout = 4
        }
        return parameters
    }

    private func open() {
        guard let pairing else { return }
        status = .connecting
        // The address in the code first, then the name on Bonjour, in turn: the address is
        // quickest, the name survives the Flip getting a new one.
        let endpoint: NWEndpoint
        if attempt % 2 == 0, !pairing.host.isEmpty, let port = NWEndpoint.Port(rawValue: pairing.port) {
            endpoint = .hostPort(host: NWEndpoint.Host(pairing.host), port: port)
        } else {
            endpoint = .service(name: pairing.serviceName, type: Pairing.service, domain: "local.", interface: nil)
        }
        attempt += 1
        let connection = NWConnection(to: endpoint, using: Self.parameters)
        self.connection = connection
        buffer = Data()
        sealer = nil
        authed = false
        connection.stateUpdateHandler = { [weak self, weak connection] update in
            Task { @MainActor in
                guard let self, let connection, connection === self.connection else { return }
                switch update {
                case let .failed(error), let .waiting(error):
                    var found = Self.problem(error, at: endpoint)
                    if #available(iOS 14.2, macOS 11.0, *), connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        found = .localNetworkOff
                    }
                    // Tries alternate the address and the name: keep the address once seen.
                    if case .noAnswer("") = found, case .noAnswer = self.problem {} else { self.problem = found }
                    self.dropped()
                case .cancelled: self.dropped()
                default: break
                }
            }
        }
        connection.start(queue: queue)
        receive(on: connection)
    }

    nonisolated static func problem(_ error: NWError, at endpoint: NWEndpoint) -> Problem {
        let address: String = if case let .hostPort(host, _) = endpoint { "\(host)" } else { "" }
        switch error {
        case let .dns(code) where code == -65570: // kDNSServiceErr_PolicyDenied
            return .localNetworkOff
        case let .posix(code):
            switch code {
            case .ECONNREFUSED: return .notListening
            case .ENETDOWN, .ENETUNREACH: return .offline
            default: return .noAnswer(address)
            }
        default:
            if "\(error)".lowercased().contains("policy") { return .localNetworkOff }
            return .noAnswer(address)
        }
    }

    private func close() {
        let connection = self.connection
        self.connection = nil
        authed = false
        sealer = nil
        connection?.cancel()
    }

    private func dropped(after delay: Double? = nil) {
        // Shut on the proof: the key was replaced on the Flip.
        let refused = awaitingWelcome
        awaitingWelcome = false
        close()
        if refused, pairing != nil {
            retry?.cancel()
            status = .refused
            return
        }
        guard pairing != nil, status != .refused else { return }
        status = .connecting
        retry?.cancel()
        let wait = delay ?? min(1.0 + Double(attempt) * 0.5, 5)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.open()
        }
    }

    private nonisolated func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, connection === self.connection else { return }
                if let data, !data.isEmpty { self.feed(data) }
                if complete || error != nil {
                    self.dropped()
                } else {
                    self.receive(on: connection)
                }
            }
        }
    }

    private func feed(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if sealer == nil {
                guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                hello(object)
            } else {
                guard let text = String(data: line, encoding: .utf8), let plain = sealer?.open(text),
                      let object = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else {
                    // A line that does not open was not sealed with our key: give up on it.
                    dropped()
                    return
                }
                handle(object)
            }
        }
    }

    /// The challenge, in clear: the only line that is.
    private func hello(_ o: [String: Any]) {
        guard o["t"] as? String == "hello", let pairing, let connection,
              let nonce = (o["nonce"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return }
        pendingName = o["name"] as? String ?? "Flip"
        var mine = Data(count: 16)
        _ = mine.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let auth: [String: Any] = ["t": "auth", "mac": pairing.proof(for: nonce).base64EncodedString(),
                                   "nonce": mine.base64EncodedString(), "name": Self.deviceName]
        guard var line = RemoteWire.json(auth) else { return }
        line.append(0x0A)
        connection.send(content: line, completion: .idempotent)
        sealer = Sealer(secret: pairing.key, flipNonce: nonce, phoneNonce: mine)
        awaitingWelcome = true
    }

    private func handle(_ o: [String: Any]) {
        switch o["t"] as? String {
        case "welcome":
            awaitingWelcome = false
            authed = true
            attempt = 0
            problem = nil
            status = .connected(o["name"] as? String ?? pendingName)
        case "state":
            guard authed else { return }
            onState?(RemoteState(o))
        case "icon":
            guard authed, let pkg = o["pkg"] as? String,
                  let png = (o["png"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return }
            onIcon?(pkg, png)
        case "home":
            guard authed else { return }
            onHome?(HomeState(o))
        case "round":
            guard authed, let pkg = o["pkg"] as? String,
                  let png = (o["png"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return }
            onRound?(pkg, png)
        default:
            break
        }
    }

    /// What the Flip shows as connected.
    public static var deviceName: String {
        #if os(iOS)
        return "iPhone"
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }
}
