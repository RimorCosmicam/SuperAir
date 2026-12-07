import Foundation
import Network
import VideoToolbox
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import MacLink

// A stand-in for SuperAir on the Flip: `fakeflip <key> <out.png> [seconds] [width] [height]`.
// Listens where the Flip would, answers as the Flip does, asks for the screen at a panel's size,
// decodes what arrives with VideoToolbox, writes the first picture to a PNG, and reports the frame
// rate and the bit rate. The key is the pairing link's `k`, base64url.

let args = CommandLine.arguments
guard args.count >= 3, let key = Data(base64URL: args[1]) else {
    print("usage: fakeflip <key> <out.png> [seconds] [width] [height]")
    exit(2)
}
let outPath = args[2]
let seconds = Double(args.count > 3 ? args[3] : "8") ?? 8
let width = Int(args.count > 4 ? args[4] : "1280") ?? 1280
let height = Int(args.count > 5 ? args[5] : "720") ?? 720

extension Data {
    init?(base64URL string: String) {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }
}

final class Fake: @unchecked Sendable {
    let key: Data
    init(key: Data) { self.key = key }
    let queue = DispatchQueue(label: "fakeflip")
    var sealer: Sealer?
    var connection: NWConnection?
    var frames = 0, keys = 0, bytes = 0
    var firstFrame: Date?
    var wrotePicture = false
    var size = (0, 0)
    var decoder: VTDecompressionSession?
    var format: CMVideoFormatDescription?

    func accept(_ c: NWConnection) {
        connection = c
        c.start(queue: queue)
        var nonce = Data(count: 16)
        _ = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let hello: [String: Any] = ["t": "hello", "v": 1, "id": "fake", "name": "Fake Flip", "nonce": nonce.base64EncodedString()]
        c.send(content: Wire.frame(Wire.json(hello)), completion: .contentProcessed { _ in })
        Wire.read(c) { data in
            self.queue.async {
                guard let data, let auth = Wire.object(data), let mac = Data(base64Encoded: auth["mac"] as? String ?? ""),
                      let theirs = Data(base64Encoded: auth["nonce"] as? String ?? "") else { print("bad auth"); exit(1) }
                let pairing = Pairing(id: "fake", key: self.key, host: "")
                guard mac == pairing.proof(for: nonce) else { print("FAIL: wrong proof"); exit(1) }
                print("auth ok from \(auth["name"] as? String ?? "?")")
                self.sealer = Sealer(secret: self.key, flipNonce: nonce, macNonce: theirs, isFlip: true)
                self.send(["t": "welcome", "name": "Fake Flip"])
                self.read()
            }
        }
    }

    func send(_ message: [String: Any]) {
        guard let c = connection, sealer != nil else { return }
        c.send(content: Wire.frame(sealer!.seal(Data("J".utf8) + Wire.json(message))), completion: .contentProcessed { _ in })
    }

    func read() {
        Wire.read(connection!) { data in
            self.queue.async {
                guard let data, let plain = self.sealer?.open(data) else { print("connection ended"); return }
                if plain.first == UInt8(ascii: "J"), let m = Wire.object(plain.dropFirst()) {
                    print("message: \(m)")
                    if m["t"] as? String == "show" { self.send(["t": "want", "w": width, "h": height]) }
                } else if let head = VideoHead(plain) {
                    self.video(head, plain.dropFirst(VideoHead.size))
                } else if plain.first == UInt8(ascii: "A"), plain.count > 6 {
                    self.sound(plain)
                }
                self.read()
            }
        }
    }

    var soundFrames = 0, soundSamples = 0, soundPeak: Int16 = 0, soundRate = 0, soundChannels = 0

    /// An 'A' frame: channels, rate, then 16-bit PCM. Counted, with the loudest sample.
    func sound(_ frame: Data) {
        let bytes = [UInt8](frame)
        soundChannels = Int(bytes[1])
        soundRate = Int(bytes[2]) << 24 | Int(bytes[3]) << 16 | Int(bytes[4]) << 8 | Int(bytes[5])
        soundFrames += 1
        var i = 6
        while i + 1 < bytes.count {
            let v = Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)
            soundPeak = max(soundPeak, v == .min ? .max : abs(v))
            soundSamples += 1
            i += 2
        }
    }

    func video(_ head: VideoHead, _ data: Data) {
        if firstFrame == nil { firstFrame = Date(); print("first frame \(head.width)x\(head.height) key=\(head.key)") }
        frames += 1
        bytes += data.count
        if head.key { keys += 1 }
        let nals = Self.split(Data(data))
        if head.key {
            let sps = nals.first { $0.first.map { $0 & 0x1F == 7 } ?? false }
            let pps = nals.first { $0.first.map { $0 & 0x1F == 8 } ?? false }
            if let sps, let pps { makeDecoder(sps, pps) }
        }
        guard let decoder, let format else { return }
        var avcc = Data()
        for nal in nals where nal.first.map({ $0 & 0x1F != 7 && $0 & 0x1F != 8 }) ?? false {
            var n = UInt32(nal.count).bigEndian
            avcc.append(Data(bytes: &n, count: 4))
            avcc.append(nal)
        }
        var block: CMBlockBuffer?
        let count = avcc.count
        let memory = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
        avcc.copyBytes(to: memory.assumingMemoryBound(to: UInt8.self), count: count)
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: memory, blockLength: count, blockAllocator: kCFAllocatorDefault,
                                           customBlockSource: nil, offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &block)
        var sample: CMSampleBuffer?
        var sizes = [count]
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                  sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                  sampleSizeArray: &sizes, sampleBufferOut: &sample)
        guard let sample else { return }
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            guard status == noErr, let image else { if status != noErr { print("decode error \(status)") }; return }
            self.queue.async { self.picture(image) }
        }
    }

    func makeDecoder(_ sps: Data, _ pps: Data) {
        var made: CMVideoFormatDescription?
        sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                let pointers = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: pointers,
                                                                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &made)
            }
        }
        guard let made else { print("bad parameter sets"); return }
        if let format, CMFormatDescriptionEqual(format, otherFormatDescription: made), decoder != nil { return }
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        format = made
        var session: VTDecompressionSession?
        let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        VTDecompressionSessionCreate(allocator: nil, formatDescription: made, decoderSpecification: nil,
                                     imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &session)
        decoder = session
    }

    func picture(_ image: CVImageBuffer) {
        guard !wrotePicture else { return }
        wrotePicture = true
        let ci = CIImage(cvImageBuffer: image)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        print("decoded \(cg.width)x\(cg.height) -> \(outPath)")
        // The cursor to the middle, as the cover's touchpad would put it: only when asked, since it
        // moves this Mac's real cursor.
        if ProcessInfo.processInfo.environment["FAKEFLIP_INPUT"] != nil { send(["t": "mouse", "p": "move", "x": 0.5, "y": 0.5]) }
    }

    static func split(_ data: Data) -> [Data] {
        let b = [UInt8](data)
        var starts: [(Int, Int)] = []
        var i = 0
        while i + 3 <= b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 { starts.append((i, 3)); i += 3 }
            else if i + 4 <= b.count, b[i] == 0, b[i + 1] == 0, b[i + 2] == 0, b[i + 3] == 1 { starts.append((i, 4)); i += 4 }
            else { i += 1 }
        }
        return starts.enumerated().map { n, s in
            let from = s.0 + s.1, to = n + 1 < starts.count ? starts[n + 1].0 : b.count
            return Data(b[from..<to])
        }
    }
}

let fake = Fake(key: key)
let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Pairing.port)!)
listener.newConnectionHandler = { fake.accept($0) }
listener.start(queue: fake.queue)
print("listening on \(Pairing.port), asking for \(width)x\(height)")
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
    fake.queue.sync {
        let elapsed = fake.firstFrame.map { Date().timeIntervalSince($0) } ?? 0
        let fps = elapsed > 0 ? Double(fake.frames) / elapsed : 0
        let mbps = elapsed > 0 ? Double(fake.bytes) * 8 / elapsed / 1_000_000 : 0
        print(String(format: "frames %d (key %d), %.1f fps, %.2f Mbit/s, picture %@", fake.frames, fake.keys, fps, mbps,
                     fake.wrotePicture ? "yes" : "no"))
        print("sound frames \(fake.soundFrames), \(fake.soundSamples) samples, \(fake.soundChannels) ch at \(fake.soundRate) Hz, peak \(fake.soundPeak)")
        exit(fake.wrotePicture ? 0 : 1)
    }
}
dispatchMain()
