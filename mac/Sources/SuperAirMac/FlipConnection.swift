import Foundation
import Network
import MacLink

/// The connection to SuperAir on the Flip: found on Bonjour (or at the address the pairing link
/// gave), challenged, sealed, and tried again every few seconds while it is not there. SuperAir on
/// the Flip runs only while the glasses are plugged in, so "not there" is the usual state.
final class FlipConnection: @unchecked Sendable {
    enum State: Equatable {
        case unpaired
        case looking
        case connected(String)
    }

    /// Called on the main queue.
    var onState: (State) -> Void = { _ in }
    /// A JSON message from the Flip, on the main queue.
    var onMessage: ([String: Any]) -> Void = { _ in }
    /// The glasses' microphone: a whole 'M' frame, on the link's queue.
    var onMic: (Data) -> Void = { _ in }

    private let queue = DispatchQueue(label: "superair.link")
    private var pairing: Pairing?
    private var browser: NWBrowser?
    private var found: NWEndpoint?
    private var connection: NWConnection?
    private var sealer: Sealer?
    private var retry: DispatchWorkItem?
    /// Video frames handed to the network and not yet sent, for each picture (0 the screen,
    /// otherwise a window's id).
    private var inFlight: [UInt32: Int] = [:]
    private(set) var state: State = .unpaired

    func use(_ pairing: Pairing?) {
        queue.async { [self] in
            self.pairing = pairing
            stopAll()
            guard pairing != nil else { return set(.unpaired) }
            set(.looking)
            browse()
            attempt()
        }
    }

    // ------------------------------------------------------------------ sending

    func send(_ message: [String: Any]) {
        queue.async { [self] in
            guard let connection, sealer != nil else { return }
            let sealed = sealer!.seal(Data("J".utf8) + Wire.json(message))
            connection.send(content: Wire.frame(sealed), completion: .contentProcessed { _ in })
        }
    }

    /// A video frame. A frame that is not a key frame is dropped while the network is behind
    /// (returns false), so the picture stays live rather than falling further behind; the caller
    /// then makes the next one a key frame.
    func sendVideo(_ body: Data, key: Bool, window: UInt32 = 0, done: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            guard let connection, sealer != nil else { return done(false) }
            if !key && inFlight[window, default: 0] >= 3 { return done(false) }
            inFlight[window, default: 0] += 1
            // A window's frames are a 'W', its id, then the frame as the screen's would be.
            var frame = body
            if window != 0 {
                var head = Data([UInt8(ascii: "W")])
                withUnsafeBytes(of: window.bigEndian) { head.append(contentsOf: $0) }
                frame = head + body
            }
            let sealed = sealer!.seal(frame)
            connection.send(content: Wire.frame(sealed), completion: .contentProcessed { [weak self] _ in
                self?.queue.async { self?.inFlight[window, default: 1] -= 1 }
            })
            done(true)
        }
    }

    /// Sound frames handed to the network and not yet sent.
    private var soundInFlight = 0

    /// An 'A' frame. Dropped while a fifth of a second of sound is already waiting, so the sound
    /// stays as late as the network is, and no later.
    func sendSound(_ frame: Data) {
        queue.async { [self] in
            guard let connection, sealer != nil, soundInFlight < 20 else { return }
            soundInFlight += 1
            connection.send(content: Wire.frame(sealer!.seal(frame)), completion: .contentProcessed { [weak self] _ in
                self?.queue.async { self?.soundInFlight -= 1 }
            })
        }
    }

    // ------------------------------------------------------------------ finding the Flip

    private func browse() {
        let browser = NWBrowser(for: .bonjour(type: Pairing.service, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, let pairing = self.pairing else { return }
            self.found = results.first { result in
                if case let .service(name, _, _, _) = result.endpoint { return name == pairing.serviceName }
                return false
            }?.endpoint
            if self.found != nil, self.connection == nil { self.attempt() }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func attempt() {
        retry?.cancel()
        guard let pairing, connection == nil else { return }
        let endpoint: NWEndpoint
        if let override = ProcessInfo.processInfo.environment["SUPERAIR_FLIP"] {
            endpoint = .hostPort(host: NWEndpoint.Host(override), port: NWEndpoint.Port(rawValue: Pairing.port)!)
        } else if let found {
            endpoint = found
        } else if !pairing.host.isEmpty {
            endpoint = .hostPort(host: NWEndpoint.Host(pairing.host), port: NWEndpoint.Port(rawValue: Pairing.port)!)
        } else {
            return later()
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 4
        let connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, connection === self.connection else { return }
            switch state {
            case .ready: self.challenge(connection, pairing)
            case .failed, .cancelled, .waiting: self.drop(connection)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func challenge(_ connection: NWConnection, _ pairing: Pairing) {
        Wire.read(connection) { [weak self] data in
            guard let self else { return }
            self.queue.async {
                guard let data, let hello = Wire.object(data), hello["t"] as? String == "hello",
                      let nonceText = hello["nonce"] as? String, let flipNonce = Data(base64Encoded: nonceText) else {
                    return self.drop(connection)
                }
                var mine = Data(count: 16)
                _ = mine.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
                let auth: [String: Any] = ["t": "auth", "v": 1, "name": Host.current().localizedName ?? "Mac",
                                           "mac": pairing.proof(for: flipNonce).base64EncodedString(),
                                           "nonce": mine.base64EncodedString()]
                connection.send(content: Wire.frame(Wire.json(auth)), completion: .contentProcessed { _ in })
                self.sealer = Sealer(secret: pairing.key, flipNonce: flipNonce, macNonce: mine, isFlip: false)
                self.inFlight = [:]
                self.soundInFlight = 0
                self.read(connection)
            }
        }
    }

    private func read(_ connection: NWConnection) {
        Wire.read(connection) { [weak self] data in
            guard let self else { return }
            self.queue.async {
                guard connection === self.connection else { return }
                guard let data, let plain = self.sealer?.open(data) else { return self.drop(connection) }
                if plain.first == UInt8(ascii: "J"), let message = Wire.object(plain.dropFirst()) {
                    if message["t"] as? String == "welcome" {
                        self.set(.connected(message["name"] as? String ?? "Flip"))
                    }
                    DispatchQueue.main.async { self.onMessage(message) }
                } else if plain.first == UInt8(ascii: "M") {
                    self.onMic(plain)
                }
                self.read(connection)
            }
        }
    }

    private func drop(_ connection: NWConnection) {
        guard connection === self.connection else { return }
        connection.cancel()
        self.connection = nil
        sealer = nil
        if pairing != nil { set(.looking) }
        later()
    }

    private func later() {
        let work = DispatchWorkItem { [weak self] in self?.attempt() }
        retry = work
        queue.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func stopAll() {
        retry?.cancel()
        browser?.cancel()
        browser = nil
        found = nil
        connection?.cancel()
        connection = nil
        sealer = nil
    }

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        DispatchQueue.main.async { self.onState(new) }
    }
}
