import Foundation
import CoreAudio
import AudioToolbox

/// The Mac's sound, taken off its speakers and sent to the glasses: the glasses as headphones.
///
/// A Core Audio process tap on everything the Mac plays, muted where it would have played, read
/// through a private aggregate device. What arrives is float; it goes out as 16-bit PCM in an 'A'
/// frame (channels, sample rate, then the samples), about a hundredth of a second at a time.
///
/// The tap takes the sound before the Mac's volume, so the Mac's volume (and mute) is applied
/// here: the volume keys work as they do with headphones.
@available(macOS 14.2, *)
final class SystemSound: @unchecked Sendable {
    /// A whole 'A' frame, on the audio queue.
    var output: (Data) -> Void = { _ in }

    private let queue = DispatchQueue(label: "superair.sound", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var rate: Double = 48_000
    private var channels = 2
    private var interleaved = true
    /// The Mac's volume as a gain, read on the main queue, used on the audio queue.
    private var gain: Float = 1
    private var volumeWatch: Timer?
    private var outputWatch: AudioObjectPropertyListenerBlock?

    var running: Bool { proc != nil }

    func start() throws {
        guard proc == nil else { return }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "SuperAir"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description, &tap), "make the tap")

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "read the tap's format")
        rate = format.mSampleRate
        channels = Int(format.mChannelsPerFrame)
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0

        let output = try Self.defaultOutputUID()
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SuperAir",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "make the device")
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { [weak self] _, input, _, _, _ in
            self?.take(input)
        }, "listen")
        try check(AudioDeviceStart(aggregate, proc), "start")

        readVolume()
        volumeWatch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.readVolume() }
        // Headphones plugged into the Mac, or another output chosen: start again on it.
        var defaultOutput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                       mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let watch: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.running else { return }
            self.stop()
            try? self.start()
        }
        outputWatch = watch
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultOutput, DispatchQueue.main, watch)
    }

    func stop() {
        volumeWatch?.invalidate()
        volumeWatch = nil
        if let watch = outputWatch {
            var defaultOutput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultOutput, DispatchQueue.main, watch)
            outputWatch = nil
        }
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        proc = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    // ------------------------------------------------------------------ the samples

    private func take(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = buffers.first, let base = first.mData else { return }
        let gain = self.gain
        var frame = Data(capacity: 6 + Int(first.mDataByteSize))
        frame.append(UInt8(ascii: "A"))
        frame.append(UInt8(min(channels, 2)))
        withUnsafeBytes(of: UInt32(rate).bigEndian) { frame.append(contentsOf: $0) }
        let out = min(channels, 2)
        if interleaved {
            let samples = base.assumingMemoryBound(to: Float.self)
            let frames = Int(first.mDataByteSize) / 4 / max(channels, 1)
            for i in 0..<frames {
                for c in 0..<out { append(samples[i * channels + c] * gain, to: &frame) }
            }
        } else {
            let frames = Int(first.mDataByteSize) / 4
            let planes = (0..<out).compactMap { buffers.count > $0 ? buffers[$0].mData?.assumingMemoryBound(to: Float.self) : nil }
            guard planes.count == out else { return }
            for i in 0..<frames {
                for c in 0..<out { append(planes[c][i] * gain, to: &frame) }
            }
        }
        if frame.count > 6 { output(frame) }
    }

    private func append(_ sample: Float, to data: inout Data) {
        let value = Int16(max(-1, min(1, sample)) * 32767)
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    // ------------------------------------------------------------------ the Mac's volume

    private func readVolume() {
        guard let device = try? Self.defaultOutput() else { return }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr, muted != 0 {
            queue.async { self.gain = 0 }
            return
        }
        // The volume as decibels, as the Mac would play it; the main control, or the first channel's.
        var decibels: Float32 = 0
        size = UInt32(MemoryLayout<Float32>.size)
        for element in [kAudioObjectPropertyElementMain, 1] {
            address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeDecibels,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &decibels) == noErr {
                let gain = decibels <= -96 ? 0 : powf(10, decibels / 20)
                queue.async { self.gain = gain }
                return
            }
        }
        queue.async { self.gain = 1 }
    }

    // ------------------------------------------------------------------ devices

    private static func defaultOutput() throws -> AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device), "find the output")
        return device
    }

    private static func defaultOutputUID() throws -> String {
        let device = try defaultOutput()
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid), "name the output")
        guard let uid else { throw SoundError("The Mac has no sound output") }
        return uid.takeRetainedValue() as String
    }
}

struct SoundError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private func check(_ status: OSStatus, _ what: String) throws {
    guard status == noErr else { throw SoundError("Could not \(what) (\(status))") }
}
