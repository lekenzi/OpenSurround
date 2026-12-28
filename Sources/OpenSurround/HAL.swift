import CoreAudio
import Foundation

struct AudioError: LocalizedError {
    let message: String
    init(_ m: String, _ st: OSStatus? = nil) { message = st.map { "\(m) (error \($0))" } ?? m }
    var errorDescription: String? { message }
}

struct AudioDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let inputs: Int
    let outputs: Int
    let transport: UInt32
    /// A virtual cable: whatever apps play into it can be read back.
    var isLoopback71: Bool { transport == kAudioDeviceTransportTypeVirtual && inputs >= 8 && outputs >= 8 }
    var isHeadphoneCandidate: Bool {
        outputs > 0 && transport != kAudioDeviceTransportTypeVirtual && transport != kAudioDeviceTransportTypeAggregate
    }
}

/// Thin wrappers over the Core Audio property API.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ sel: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ initial: T) -> T? {
        var a = address(sel), size = UInt32(MemoryLayout<T>.size), v = initial
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) } == noErr ? v : nil
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = address(sel), size = UInt32(MemoryLayout<CFString?>.size)
        var v: Unmanaged<CFString>?
        guard withUnsafeMutablePointer(to: &v, { AudioObjectGetPropertyData(obj, &a, 0, nil, &size, $0) }) == noErr else { return nil }
        return v?.takeRetainedValue() as String?
    }

    static func ids(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(sel, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var v = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr else { return [] }
        return v
    }

    static func channels(_ dev: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func device(_ id: AudioObjectID) -> AudioDevice? {
        guard id != 0, let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        return AudioDevice(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
                           inputs: channels(id, kAudioObjectPropertyScopeInput),
                           outputs: channels(id, kAudioObjectPropertyScopeOutput),
                           transport: get(id, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0)
    }

    static func devices() -> [AudioDevice] { ids(system, kAudioHardwarePropertyDevices).compactMap(device) }

    static func defaultOutput() -> AudioDevice? {
        get(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)).flatMap(device)
    }

    static func setDefaultOutput(_ id: AudioObjectID) -> Bool {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice), v = id
        return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &v) == noErr
    }

    static func sampleRate(_ id: AudioObjectID) -> Double { get(id, kAudioDevicePropertyNominalSampleRate, Double(0)) ?? 0 }

    static func ownProcess() -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject), pid = getpid(), obj = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let st = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &obj)
        return st == noErr && obj != 0 ? obj : nil
    }
}
