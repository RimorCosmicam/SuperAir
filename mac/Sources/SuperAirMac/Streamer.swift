import Foundation
import ScreenCaptureKit
import VideoToolbox
import CoreMedia
import MacLink

/// A display, captured and encoded: ScreenCaptureKit hands over each new frame, VideoToolbox makes
/// it H.264 in its low-latency mode, and each frame goes out as Annex B with its head.
///
/// ScreenCaptureKit sends nothing while the screen is still, so the last frame is kept: when the
/// Flip asks for a key frame (a new decoder, a dropped frame) it is encoded again at once rather
/// than waiting for something on the Mac to move.
final class Streamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// A whole 'V' frame and whether it is a key frame. Calls back with whether it went out.
    var output: (Data, Bool, @escaping @Sendable (Bool) -> Void) -> Void = { _, _, done in done(false) }
    var stopped: (String) -> Void = { _ in }

    private let queue = DispatchQueue(label: "superair.capture", qos: .userInteractive)
    private var stream: SCStream?
    private var session: VTCompressionSession?
    private var width = 0
    private var height = 0
    private var wantKey = true
    private var last: CVPixelBuffer?
    private(set) var displayID: CGDirectDisplayID?
    /// The size the frames were last asked to be.
    private var target = (0, 0)
    /// The window captured, for a stream of one window rather than a display.
    private(set) var windowID: CGWindowID?
    /// Where the display's picture sits in the frame, 0..1: all of it, unless the Mac's own screen
    /// is fitted into a panel of another shape.
    private(set) var content = CGRect(x: 0, y: 0, width: 1, height: 1)

    var running: Bool { stream != nil }

    func start(display id: CGDirectDisplayID, width: Int, height: Int) async throws {
        await stop()
        var found: SCDisplay?
        // A display made a moment ago takes a little while to be offered for capture.
        for _ in 0..<24 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            found = content.displays.first { $0.displayID == id }
            if found != nil { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard let found else { throw NSError(domain: "SuperAir", code: 1, userInfo: [NSLocalizedDescriptionKey: "The display is not there to capture"]) }
        let filter = SCContentFilter(display: found, excludingApplications: [], exceptingWindows: [])
        let w = width & ~1, h = height & ~1
        let stream = SCStream(filter: filter, configuration: configuration(w, h), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        queue.sync {
            self.displayID = id
            self.content = fit(display: CGDisplayBounds(id).size, into: CGSize(width: w, height: h))
            self.makeEncoder(w, h)
        }
        try await stream.startCapture()
        self.stream = stream
    }

    /// One window, wherever it is and whatever covers it, scaled into frames of this size.
    func start(window: SCWindow, width: Int, height: Int) async throws {
        await stop()
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let w = width & ~1, h = height & ~1
        // With the Mac's own cursor, as the Mac's screen has it: its shape says what a click there
        // would do (text, a link, a window's edge), which the glasses' arrow cannot.
        let config = configuration(w, h)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        queue.sync {
            self.windowID = window.windowID
            self.content = fit(display: window.frame.size, into: CGSize(width: w, height: h))
            self.makeEncoder(w, h)
        }
        try await stream.startCapture()
        self.stream = stream
    }

    /// The window's own size changed (it was resized to its panel): where it sits in the frame.
    func windowResized(to size: CGSize) {
        queue.sync { self.content = fit(display: size, into: CGSize(width: width, height: height)) }
    }

    /// A new size for the frames (the panel was resized, and the display with it): the capture
    /// follows the display at its new size, and the encoder follows the frames.
    ///
    /// A capture keeps the size its display had when it began, so it is pointed at the display
    /// again once macOS offers it at the new size; until then it would squeeze the old size in.
    func resize(width: Int, height: Int) async {
        guard let stream else { return }
        let w = width & ~1, h = height & ~1
        if windowID != nil {
            try? await stream.updateConfiguration(configuration(w, h))
            queue.sync { self.makeEncoder(w, h) }
            return
        }
        guard let id = displayID else { return }
        target = (w, h)
        let display = await Self.display(id, width: w, height: h, tries: 20)
        guard self.stream === stream else { return }
        if let display {
            try? await stream.updateContentFilter(SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []))
        }
        try? await stream.updateConfiguration(configuration(w, h))
        queue.sync {
            self.content = fit(display: CGDisplayBounds(id).size, into: CGSize(width: w, height: h))
            self.makeEncoder(w, h)
        }
        guard display.map({ $0.width != w || $0.height != h }) ?? true else { return }
        // macOS is slow to give the display a size it has not had before (a resolution new to
        // it): until it does, the capture would stretch the old size into the new frames. Point
        // the capture at the display again once it has the size, if the size is still wanted.
        Task { [weak self] in
            guard let late = await Self.display(id, width: w, height: h, tries: 100),
                  late.width == w, late.height == h, let self, self.stream === stream, self.target == (w, h) else { return }
            try? await stream.updateContentFilter(SCContentFilter(display: late, excludingApplications: [], exceptingWindows: []))
            self.queue.sync {
                self.content = self.fit(display: CGDisplayBounds(id).size, into: CGSize(width: w, height: h))
                self.wantKey = true
            }
        }
    }

    /// The display as ScreenCaptureKit offers it, once it has this size, or as it is after the tries.
    private static func display(_ id: CGDirectDisplayID, width: Int, height: Int, tries: Int) async -> SCDisplay? {
        var display: SCDisplay?
        for _ in 0..<tries {
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            display = content?.displays.first { $0.displayID == id }
            if let display, display.width == width, display.height == height { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return display
    }

    func stop() async {
        let stream = self.stream
        self.stream = nil
        if let stream { try? await stream.stopCapture() }
        queue.sync {
            if let session { VTCompressionSessionInvalidate(session) }
            session = nil
            last = nil
            displayID = nil
            windowID = nil
        }
    }

    func keyFrame() {
        queue.async { [self] in
            wantKey = true
            if let last { encode(last) }
        }
    }

    private func configuration(_ w: Int, _ h: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = w
        c.height = h
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.showsCursor = true
        c.queueDepth = 4
        c.scalesToFit = true
        c.preservesAspectRatio = true
        c.backgroundColor = .black
        return c
    }

    private func fit(display: CGSize, into frame: CGSize) -> CGRect {
        guard display.width > 0, display.height > 0, frame.width > 0, frame.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let scale = min(frame.width / display.width, frame.height / display.height)
        let w = display.width * scale / frame.width, h = display.height * scale / frame.height
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    // ------------------------------------------------------------------ encoding

    private func makeEncoder(_ w: Int, _ h: Int) {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        width = w
        height = h
        wantKey = true
        last = nil
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        var made: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: spec,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard status == noErr, let made else { return }
        func set(_ key: CFString, _ value: CFTypeRef) { VTSessionSetProperty(made, key: key, value: value) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
        // About a tenth of a bit a pixel at 60 frames: text stays crisp on Wi-Fi without flooding it.
        let bitrate = max(4_000_000, min(30_000_000, w * h * 60 / 8))
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, 60 as CFNumber)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 10 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(made)
        session = made
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let infos = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = infos.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        last = pixels
        encode(pixels)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.stopped(error.localizedDescription) }
    }

    private func encode(_ pixels: CVPixelBuffer) {
        guard let session else { return }
        // The encoder is made for one size; a frame from before a resize is not for it.
        guard CVPixelBufferGetWidth(pixels) == width, CVPixelBufferGetHeight(pixels) == height else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let properties = wantKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        wantKey = false
        let w = width, h = height
        VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: now,
                                        duration: .invalid, frameProperties: properties,
                                        infoFlagsOut: nil) { [weak self] status, _, sample in
            guard let self, status == noErr, let sample, let (data, key) = Self.annexB(sample) else { return }
            let micros = Int64(CMTimeGetSeconds(now) * 1_000_000)
            let body = VideoHead(key: key, width: w, height: h, micros: micros).bytes + data
            self.output(body, key) { sent in
                if !sent { self.queue.async { self.wantKey = true } }
            }
        }
    }

    private static let start = Data([0, 0, 0, 1])

    /// VideoToolbox's AVCC (lengths before each NAL unit) as Annex B (start codes), with the
    /// parameter sets in front of every key frame so a decoder can begin there.
    static func annexB(_ sample: CMSampleBuffer) -> (Data, Bool)? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var out = Data()
        if key, let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                               nalUnitHeaderLengthOut: nil)
            for i in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &pointer,
                                                                   parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                   nalUnitHeaderLengthOut: nil)
                if let pointer { out += start; out += Data(bytes: pointer, count: size) }
            }
        }
        let length = CMBlockBufferGetDataLength(block)
        var raw = Data(count: length)
        let copied = raw.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        guard copied == noErr else { return nil }
        var i = 0
        while i + 4 <= raw.count {
            let n = Int(raw[i]) << 24 | Int(raw[i + 1]) << 16 | Int(raw[i + 2]) << 8 | Int(raw[i + 3])
            i += 4
            guard n > 0, i + n <= raw.count else { break }
            out += start
            out += raw[i..<(i + n)]
            i += n
        }
        return (out, key)
    }
}
