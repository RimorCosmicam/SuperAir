import Foundation
import Network
import CryptoKit

// The link between the Mac and SuperAir on the Flip.
//
// The Mac pairs with the same link the iPhone scans from the cover: the Flip's id, its address and
// a secret key. It answers the Flip's challenge with an HMAC of it under the key, and from then on
// every frame both ways is sealed with ChaCha20-Poly1305 under keys derived from the secret and
// both nonces. The Flip listens for Macs on 47827 and is on Bonjour as `_superairmac._tcp`.
//
// Frames, both ways: a 4-byte big-endian length, then the bytes. The challenge is plain JSON;
// every frame after it is sealed, and its first byte says what it is: 'J' JSON, 'V' video.

/// What the cover's QR code says, kept once read.
public struct Pairing: Codable, Equatable, Sendable {
    public var id: String
    public var key: Data
    public var host: String

    public static let service = "_superairmac._tcp"
    public static let port: UInt16 = 47827

    public init(id: String, key: Data, host: String) {
        self.id = id
        self.key = key
        self.host = host
    }

    /// `superair://pair?id=…&k=…&h=…&p=…`, the key in unpadded base64url. `p` is the iPhone's port.
    public init?(link: String) {
        guard let components = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "superair", components.host == "pair" else { return nil }
        let items = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                               uniquingKeysWith: { first, _ in first })
        guard let id = items["id"], !id.isEmpty, let k = items["k"], let key = Data(base64URL: k),
              key.count >= 16 else { return nil }
        self.init(id: id, key: key, host: items["h"] ?? "")
    }

    /// The Bonjour name the Flip advertises.
    public var serviceName: String { "SuperAir-\(id)" }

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

/// The sealed frames after the challenge. The nonce is a counter each end keeps, one per
/// direction, and is never sent: a frame replayed, dropped or reordered does not open.
public struct Sealer: Sendable {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    /// `isFlip` is false for the Mac, which sends c2s and receives s2c.
    public init(secret: Data, flipNonce: Data, macNonce: Data, isFlip: Bool) {
        let salt = flipNonce + macNonce
        func derive(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt,
                                   info: Data(info.utf8), outputByteCount: 32)
        }
        let c2s = derive("superair mac c2s"), s2c = derive("superair mac s2c")
        sendKey = isFlip ? s2c : c2s
        receiveKey = isFlip ? c2s : s2c
    }

    static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    /// Ciphertext and tag, as Java's ChaCha20-Poly1305 gives them.
    public mutating func seal(_ plain: Data) -> Data {
        let box = try! ChaChaPoly.seal(plain, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        return box.ciphertext + box.tag
    }

    public mutating func open(_ sealed: Data) -> Data? {
        guard sealed.count >= 16 else { return nil }
        let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(received),
                                            ciphertext: sealed.prefix(sealed.count - 16), tag: sealed.suffix(16))
        received += 1
        guard let box, let plain = try? ChaChaPoly.open(box, using: receiveKey) else { return nil }
        return plain
    }
}

public enum Wire {
    public static func frame(_ body: Data) -> Data {
        var length = UInt32(body.count).bigEndian
        return Data(bytes: &length, count: 4) + body
    }

    /// One whole frame from the connection, or nil when it ended. Over 16 MB is not a frame.
    public static func read(_ connection: NWConnection, _ done: @escaping @Sendable (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { head, _, _, error in
            guard error == nil, let head, head.count == 4 else { return done(nil) }
            let size = head.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard size <= 16 << 20 else { return done(nil) }
            if size == 0 { return done(Data()) }
            connection.receive(minimumIncompleteLength: size, maximumLength: size) { body, _, _, error in
                guard error == nil, let body, body.count == size else { return done(nil) }
                done(body)
            }
        }
    }

    public static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    public static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// A video frame's head: 'V', flags (1 = key frame), width and height, the time in microseconds.
public struct VideoHead: Equatable, Sendable {
    public var key: Bool
    public var width: Int
    public var height: Int
    public var micros: Int64

    public init(key: Bool, width: Int, height: Int, micros: Int64) {
        self.key = key
        self.width = width
        self.height = height
        self.micros = micros
    }

    public static let size = 14

    public var bytes: Data {
        var d = Data([UInt8(ascii: "V"), key ? 1 : 0])
        var w = UInt16(width).bigEndian, h = UInt16(height).bigEndian, t = micros.bigEndian
        d.append(Data(bytes: &w, count: 2))
        d.append(Data(bytes: &h, count: 2))
        d.append(Data(bytes: &t, count: 8))
        return d
    }

    public init?(_ data: Data) {
        guard data.count >= Self.size, data.first == UInt8(ascii: "V") else { return nil }
        let b = [UInt8](data.prefix(Self.size))
        key = b[1] & 1 == 1
        width = Int(b[2]) << 8 | Int(b[3])
        height = Int(b[4]) << 8 | Int(b[5])
        micros = b[6..<14].reduce(Int64(0)) { $0 << 8 | Int64($1) }
    }
}
