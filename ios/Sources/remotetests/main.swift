import Foundation
import CryptoKit
import AirRemote

// Checks the parts of the link that have to agree with the Flip byte for byte. The Flip's side is
// Kotlin (app/.../remote/RemoteServer.kt); where it derives something its own way, that way is
// written out here too, and both have to give the same bytes.

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if ok { print("ok   \(what)") } else { print("FAIL \(what) (line \(line))"); failures += 1 }
}

// The QR code.
let key = Data((0..<32).map { UInt8($0) })
let k = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
let pairing = Pairing(link: "superair://pair?id=1a2b3c4d&k=\(k)&h=192.168.1.3&p=47826")
check(pairing?.id == "1a2b3c4d", "the id is read from the code")
check(pairing?.key == key, "the key is read from unpadded base64url")
check(pairing?.host == "192.168.1.3" && pairing?.port == 47826, "the address is read")
check(pairing?.serviceName == "SuperAir-1a2b3c4d", "the Bonjour name is the id")
check(Pairing(link: "superair://pair?id=1a2b3c4d&k=\(k)&h=&p=")?.port == Pairing.defaultPort, "no port means the usual one")
check(Pairing(link: "thehud://connect?id=x&k=\(k)") == nil, "TheHud's codes are not SuperAir's")
check(Pairing(link: "superair://pair?id=x&k=AAAA") == nil, "a short key is refused")

// The challenge: HMAC-SHA256 of the nonce under the key, as the Flip's javax Mac computes it.
let nonce = Data(repeating: 7, count: 16)
let proof = pairing!.proof(for: nonce)
check(proof.count == 32, "the proof is a SHA-256 HMAC")

// HKDF: the Flip writes HKDF-SHA256 out by hand for one block. It has to match CryptoKit.
func hmac(_ key: Data, _ data: Data) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
}
let salt = Data(repeating: 1, count: 16) + Data(repeating: 2, count: 16)
let byHand = hmac(hmac(salt, key), Data("superair c2s".utf8) + [1])
let byKit = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: salt,
                                   info: Data("superair c2s".utf8), outputByteCount: 32)
check(byKit.withUnsafeBytes { Data($0) } == byHand, "HKDF by hand (the Flip's) is CryptoKit's")

// The nonce: four zero bytes, then the counter big-endian.
let n = Sealer.nonce(0x0102030405060708).withUnsafeBytes { Data($0) }
check(n == Data([0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8]), "the nonce is the counter, big-endian, after four zeros")

// Both directions: what the iPhone seals the Flip opens, in order, and nothing else.
let flipNonce = Data(repeating: 1, count: 16), phoneNonce = Data(repeating: 2, count: 16)
var phone = Sealer(secret: key, flipNonce: flipNonce, phoneNonce: phoneNonce)
var flip = Sealer(secret: key, flipNonce: flipNonce, phoneNonce: phoneNonce, isFlip: true)
let first = phone.seal(Data("one".utf8)), second = phone.seal(Data("two".utf8))
check(Data(base64Encoded: first)?.count == 3 + 16, "a sealed line is the ciphertext and a 16-byte tag")
check(flip.open(first) == Data("one".utf8), "the Flip opens the iPhone's first line")
check(flip.open(second) == Data("two".utf8), "and its second")
var replay = Sealer(secret: key, flipNonce: flipNonce, phoneNonce: phoneNonce, isFlip: true)
_ = replay.open(first)
check(replay.open(first) == nil, "a line sent again does not open")
check(phone.open(flip.seal(Data("back".utf8))) == Data("back".utf8), "the iPhone opens the Flip's lines")
var stranger = Sealer(secret: Data(repeating: 9, count: 32), flipNonce: flipNonce, phoneNonce: phoneNonce, isFlip: true)
check(stranger.open(phone.seal(Data("x".utf8))) == nil, "a line under another key does not open")

// The messages the Flip reads (RemoteInput.kt).
let move = RemoteWire.message(for: .move(dx: 3, dy: -2, isDragging: false))
check(move["t"] as? String == "gesture" && move["g"] as? String == "move" && move["dx"] as? Int == 3, "a move")
check(RemoteWire.rail(-2)["v"] as? Int == -2, "the rail sends notches as a scroll")
check(RemoteWire.action("move")["a"] as? String == "move", "MOVE")

// The state the Flip sends.
let state = RemoteState(["glasses": true, "carrying": true,
                         "apps": [["label": "YouTube", "focused": true, "x": 0, "y": 0, "w": 2, "h": 3]]])
check(state.glasses && state.carrying && state.apps.first?.w == 2, "the Flip's state is read")

// Home, as the Flip sends it (RemoteInput.homeState) and as the APPS tab works it.
let home = HomeState(["t": "home", "page": 1, "arranged": true, "sort": "RECENT", "folder": 7, "renaming": -1,
                      "clock24": false, "battery": 53, "charging": true, "weather": "21°  Clear",
                      "pages": [[["a": "a/.A"], NSNull(), ["f": 7, "n": "Tools", "apps": ["a/.A", "b/.B"]]], []],
                      "apps": [["a/.A", "Alpha", "a"], ["b/.B", "Beta", "b"]],
                      "notes": [["key": "k", "pkg": "b", "app": "Beta", "title": "Hi", "text": "", "time": 1, "clearable": false]]])
check(home.pages.count == 2 && home.page == 1 && home.sort == .recent && !home.clock24, "Home's state is read")
check(home.pages[0][1] == nil && home.pages[0][0] == .app("a/.A"), "Home's slots keep their gaps")
check(home.openFolder()?.name == "Tools" && home.renaming == nil, "the open folder is found")
check(home.packages == ["a", "b"] && home.notes.first?.clearable == false, "Home's packages and notes")
let four: [HomeState.Item?] = [.app("1"), nil, .app("2"), .app("3"), .app("4")]
check(HomeState.rowPositions(four) == [0.5, nil, 1.5, 2.5, 3.5], "a row of four sits half a column in")
let drop = RemoteWire.home(.drop(fromPage: 0, fromSlot: 2, toPage: 1, toSlot: 4, into: true))
check(drop["t"] as? String == "home" && drop["a"] as? String == "drop" && drop["ts"] as? Int == 4
      && drop["into"] as? Bool == true, "a drop")
check(RemoteWire.home(.folder(nil))["id"] as? Int64 == -1, "closing a folder")
check(RemoteWire.home(.turnOff)["a"] as? String == "off", "TURN OFF")
check(RemoteWire.icons(["a"])["pkgs"] as? [String] == ["a"], "asking for round icons")

// The engine is TheHud's: a tap is a tap.
var events: [GestureEvent] = []
let recognizer = GestureRecognizer { events.append($0) }
recognizer.surfaceSize = CGSize(width: 390, height: 600)
recognizer.handle(TouchFrame(action: .down, touches: [TouchPoint(x: 200, y: 300, id: 0)], timeMs: 0))
recognizer.handle(TouchFrame(action: .up, touches: [TouchPoint(x: 200, y: 300, id: 0)], timeMs: 60))
check(events.contains(.tapClick), "a short touch is a tap")

print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
