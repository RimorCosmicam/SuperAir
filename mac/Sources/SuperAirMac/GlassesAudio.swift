import Foundation
import AppKit
import CoreAudio
import os

/// The glasses as the Mac's sound device: "SuperAir Glasses" and "SuperAir Glasses Mic", made by
/// SuperAir's audio driver (Driver/), which talks to this app over UDP on this Mac only.
///
/// What is played to the glasses arrives here, already at the Mac's volume, and goes to the Flip
/// in 'A' frames. The glasses' microphone arrives from the Flip in 'M' frames and goes to the
/// driver. The Flip's microphone is on only while something on the Mac is recording from the
/// glasses, and the Mac's output moves to the glasses while they are on, and back after.
final class GlassesAudio: @unchecked Sendable {
    private static let log = Logger(subsystem: "dev.superair.mac", category: "audio")
    static let glassesUID = "dev.superair.audio.glasses"
    static let micUID = "dev.superair.audio.mic"
    static let driverPath = "/Library/Audio/Plug-Ins/HAL/SuperAirAudio.driver"
    private static let soundPort: UInt16 = 47828
    private static let micPort: UInt16 = 47829

    /// An 'A' frame for the Flip, from the receiving thread.
    var sound: (Data) -> Void = { _ in }
    /// Whether the Flip's microphone is wanted, on the main queue.
    var micWanted: (Bool) -> Void = { _ in }

    private var listening = false
    private var micSocket: Int32 = -1
    private var micPeak: UInt = 0
    private var micFrames = 0
    private var micWatch: AudioObjectPropertyListenerBlock?
    private var watchedMic = AudioObjectID(kAudioObjectUnknown)

    static var installed: Bool { device(GlassesAudio.glassesUID) != nil }

    // ------------------------------------------------------------------ installing

    /// Copies the driver from the app into the system's audio plug-ins and restarts Core Audio,
    /// after macOS asks for an administrator's password. Throws with what went wrong.
    static func install() throws {
        guard let source = Bundle.main.url(forResource: "SuperAirAudio", withExtension: "driver")?.path else {
            throw SoundError("The driver is not in this copy of SuperAir")
        }
        let quote = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let command = [
            "rm -rf \(quote(driverPath))",
            "cp -R \(quote(source)) \(quote(driverPath))",
            "chown -R root:wheel \(quote(driverPath))",
            "killall coreaudiod",
        ].joined(separator: " && ")
        let script = "do shell script \"\(command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error { throw SoundError(error[NSAppleScript.errorMessage] as? String ?? "Not installed") }
    }

    // ------------------------------------------------------------------ the sound and the mic

    /// Starts listening for what is played to the glasses, and watching whether their mic is in use.
    func start() {
        if !listening {
            listening = true
            Thread.detachNewThread { [weak self] in self?.receive() }
        }
        if micSocket < 0 {
            micSocket = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        }
        watchMic()
    }

    private func receive() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = Self.soundPort.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            Self.log.error("could not listen for the glasses' sound: \(String(cString: strerror(errno)), privacy: .public)")
            close(fd); listening = false; return
        }
        Self.log.info("listening for the glasses' sound")
        var buffer = [UInt8](repeating: 0, count: 8192)
        var head = Data([UInt8(ascii: "A"), 2])
        withUnsafeBytes(of: UInt32(48_000).bigEndian) { head.append(contentsOf: $0) }
        // The driver hands over a hundredth of a second at a time; the Flip is sent four at once.
        // A quarter as many packets over Wi-Fi, each sealed on the phone, lets its radio rest
        // between them, for 30 ms more delay, which a picture's frame or two already hides.
        let batch = 48_000 * 4 * 40 / 1000
        var pending = Data()
        while true {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count <= 0 { continue }
            // Silence is not sent: the device runs whenever it is the Mac's output, playing or not.
            // What was gathered before it goes at once, so a sound's end is not held back.
            if buffer[0..<count].allSatisfy({ $0 == 0 }) {
                if !pending.isEmpty { sound(head + pending); pending.removeAll(keepingCapacity: true) }
                continue
            }
            pending.append(contentsOf: buffer[0..<count])
            if pending.count >= batch { sound(head + pending); pending.removeAll(keepingCapacity: true) }
        }
    }

    /// An 'M' frame from the Flip: 'M', the sample rate, then 16-bit mono.
    func mic(_ frame: Data) {
        guard micSocket >= 0, frame.count > 5 else { return }
        let bytes = [UInt8](frame.prefix(5))
        let rate = Int(bytes[1]) << 24 | Int(bytes[2]) << 16 | Int(bytes[3]) << 8 | Int(bytes[4])
        guard rate == 48_000 else { return }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = Self.micPort.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let pcm = frame.dropFirst(5)
        // The loudest sample each second, in the log: how to tell a quiet mic from a dead one.
        pcm.withUnsafeBytes { raw in
            for v in raw.bindMemory(to: Int16.self) { micPeak = max(micPeak, Int(v.littleEndian).magnitude) }
        }
        micFrames += 1
        if micFrames % 25 == 0 {
            Self.log.info("glasses' mic, loudest this second: \(self.micPeak, privacy: .public)")
            micPeak = 0
        }
        pcm.withUnsafeBytes { raw in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(micSocket, raw.baseAddress, raw.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// The mic device is "running somewhere" while any app on the Mac records from it.
    private func watchMic() {
        guard watchedMic == kAudioObjectUnknown, let mic = Self.device(Self.micUID) else { return }
        Self.log.info("watching the glasses' mic")
        watchedMic = mic
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let watch: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.micChanged() }
        micWatch = watch
        AudioObjectAddPropertyListenerBlock(mic, &address, DispatchQueue.main, watch)
        micChanged()
    }

    private func micChanged() {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(watchedMic, &address, 0, nil, &size, &running)
        Self.log.info("glasses' mic in use: \(running != 0, privacy: .public)")
        micWanted(running != 0)
    }

    /// Whether the glasses' mic is being recorded on the Mac now.
    var micInUse: Bool {
        guard watchedMic != kAudioObjectUnknown else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(watchedMic, &address, 0, nil, &size, &running)
        return running != 0
    }

    // ------------------------------------------------------------------ the Mac's output

    /// The Mac's sound to the glasses, remembering where it was; or back to where it was.
    ///
    /// Only a real device is remembered and gone back to: a headset, speakers, a display. Never a
    /// virtual one (a loopback driver, SuperAir's own), so sound can't end up somewhere silent. If the
    /// one from before is gone, the Mac's own speakers. The input goes back the same way, if the
    /// glasses' mic was left as the Mac's microphone.
    func useGlasses(_ on: Bool) {
        guard let glasses = Self.device(Self.glassesUID) else { return }
        let output = Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        if on {
            if output == glasses { return }
            if let output, Self.isReal(output), let uid = Self.uid(output) {
                UserDefaults.standard.set(uid, forKey: "outputBefore")
            }
            if let input = Self.defaultDevice(kAudioHardwarePropertyDefaultInputDevice), Self.isReal(input),
               let uid = Self.uid(input) {
                UserDefaults.standard.set(uid, forKey: "inputBefore")
            }
            Self.setDefault(kAudioHardwarePropertyDefaultOutputDevice, glasses)
            Self.setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, glasses)
            return
        }
        if output == glasses, let back = Self.back("outputBefore", output: true) {
            Self.log.info("sound back to \(Self.uid(back) ?? "?", privacy: .public)")
            Self.setDefault(kAudioHardwarePropertyDefaultOutputDevice, back)
            Self.setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, back)
        }
        if let mic = Self.device(Self.micUID), Self.defaultDevice(kAudioHardwarePropertyDefaultInputDevice) == mic,
           let back = Self.back("inputBefore", output: false) {
            Self.log.info("microphone back to \(Self.uid(back) ?? "?", privacy: .public)")
            Self.setDefault(kAudioHardwarePropertyDefaultInputDevice, back)
        }
    }

    /// Where the Mac's output or input goes back to: the real device from before, if it is still
    /// here; else the Mac's own; else any real one.
    private static func back(_ key: String, output: Bool) -> AudioObjectID? {
        let candidates = devices(output: output).filter(isReal)
        if let uid = UserDefaults.standard.string(forKey: key), let before = device(uid), candidates.contains(before) {
            return before
        }
        return candidates.first { transport($0) == kAudioDeviceTransportTypeBuiltIn } ?? candidates.first
    }

    /// A device you can hear or speak into: not virtual, not an aggregate, not SuperAir's.
    private static func isReal(_ id: AudioObjectID) -> Bool {
        let type = transport(id)
        guard type != kAudioDeviceTransportTypeVirtual, type != kAudioDeviceTransportTypeAggregate,
              type != kAudioDeviceTransportTypeAutoAggregate else { return false }
        let uid = uid(id)
        return uid != glassesUID && uid != micUID
    }

    private static func transport(_ id: AudioObjectID) -> UInt32 {
        var type: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &type)
        return type
    }

    /// Called on the main queue whenever Core Audio's devices change: the driver installed, Core
    /// Audio restarted, headphones plugged in.
    static func watchDevices(_ changed: @escaping () -> Void) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main) { _, _ in changed() }
    }

    /// The device objects are new after Core Audio restarts: watch the mic again.
    func devicesChanged() {
        if let mic = Self.device(Self.micUID), mic == watchedMic { return }
        if let watch = micWatch, watchedMic != kAudioObjectUnknown {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(watchedMic, &address, DispatchQueue.main, watch)
        }
        watchedMic = AudioObjectID(kAudioObjectUnknown)
        micWatch = nil
        watchMic()
    }

    // ------------------------------------------------------------------ Core Audio

    static func device(_ uid: String) -> AudioObjectID? {
        devices().first { Self.uid($0) == uid }
    }

    private static func devices() -> [AudioObjectID] {
        var size: UInt32 = 0
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func devices(output: Bool) -> [AudioObjectID] {
        devices().filter { id in
            var size: UInt32 = 0
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
        }
    }

    static func uid(_ id: AudioObjectID) -> String? {
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return nil }
        return id
    }

    private static func setDefault(_ selector: AudioObjectPropertySelector, _ device: AudioObjectID) {
        var id = device
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &id)
    }
}
