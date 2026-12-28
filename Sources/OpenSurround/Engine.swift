import CoreAudio
import Foundation
import SurroundDSP

/// Owns the C renderer, so the UI can keep using it safely while a session shuts down.
final class DSP {
    let ptr: OpaquePointer
    init(rate: Double) throws {
        var st: OSStatus = 0
        guard let p = rs_create(rate, &st) else { throw AudioError("Could not start the spatial mixer", st) }
        ptr = p
    }
    deinit { rs_destroy(ptr) }
}

enum Source {
    case none                  // speaker test only
    case systemStereo          // everything other apps play, captured as stereo
    case loopback(AudioDevice) // a virtual 8+ channel device
}

/// One running audio path: source -> renderer -> headphones.
/// The source and the headphones share a private aggregate device, so they stay in sync.
final class Session {
    let dsp: DSP
    let output: AudioDevice
    private var tap = AudioObjectID(0)
    private var aggregate = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?

    init(output: AudioDevice, source: Source, params: [(RSParam, Float)]) throws {
        self.output = output
        var desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "OpenSurround",
            kAudioAggregateDeviceUIDKey: "local.opensurround.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
        ]
        var subs: [[String: Any]] = [[kAudioSubDeviceUIDKey: output.uid]]
        var sourceChannels = 0
        var newTap = AudioObjectID(0)
        switch source {
        case .none: break
        case .systemStereo:
            // Without this exclusion we would capture our own output and feed back.
            guard let me = HAL.ownProcess() else { throw AudioError("macOS did not identify this app's audio process") }
            let t = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
            t.name = "OpenSurround"
            t.isPrivate = true
            t.muteBehavior = .mutedWhenTapped
            let st = AudioHardwareCreateProcessTap(t, &newTap)
            guard st == noErr, newTap != 0 else { throw AudioError("Could not capture system audio", st) }
            desc[kAudioAggregateDeviceTapListKey] = [[kAudioSubTapUIDKey: t.uuid.uuidString,
                                                      kAudioSubTapDriftCompensationKey: true]]
            desc[kAudioAggregateDeviceTapAutoStartKey] = true
            sourceChannels = 2
        case .loopback(let d):
            subs.append([kAudioSubDeviceUIDKey: d.uid, kAudioSubDeviceDriftCompensationKey: true])
            sourceChannels = d.inputs
        }
        desc[kAudioAggregateDeviceSubDeviceListKey] = subs

        var agg = AudioObjectID(0)
        var ioProc: AudioDeviceIOProcID?
        do {
            var st = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &agg)
            guard st == noErr, agg != 0 else { throw AudioError("Could not open \(output.name)", st) }
            // The device assembles itself in the background; wait for its channels to appear.
            let wantIn = output.inputs + sourceChannels
            var tries = 0
            while HAL.channels(agg, kAudioObjectPropertyScopeInput) < wantIn
                    || HAL.channels(agg, kAudioObjectPropertyScopeOutput) < output.outputs {
                tries += 1
                if tries > 100 { throw AudioError("The audio device did not become ready") }
                usleep(20_000)
            }
            let rate = HAL.sampleRate(agg)
            dsp = try DSP(rate: rate > 0 ? rate : 48000)
            for (p, v) in params { rs_set_param(dsp.ptr, p, v) }
            // Input channels are ordered headphones' own microphone first, then the source.
            rs_set_io(dsp.ptr, Int32(output.inputs), Int32(sourceChannels), 0)

            st = AudioDeviceCreateIOProcID(agg, rs_io_proc, UnsafeMutableRawPointer(dsp.ptr), &ioProc)
            guard st == noErr, let ioProc else { throw AudioError("Could not attach to the audio device", st) }
            Session.skipMicrophone(aggregate: agg, proc: ioProc, micStreams: HAL.ids(output.id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count)
            st = AudioDeviceStart(agg, ioProc)
            guard st == noErr else { throw AudioError("Could not start audio", st) }
        } catch {
            if let ioProc { AudioDeviceDestroyIOProcID(agg, ioProc) }
            if agg != 0 { AudioHardwareDestroyAggregateDevice(agg) }
            if newTap != 0 { AudioHardwareDestroyProcessTap(newTap) }
            throw error
        }
        tap = newTap; aggregate = agg; proc = ioProc
    }

    /// A USB headset's microphone joins the aggregate too. Tell Core Audio we never read it.
    private static func skipMicrophone(aggregate: AudioObjectID, proc: AudioDeviceIOProcID, micStreams: Int) {
        guard micStreams > 0 else { return }
        let total = HAL.ids(aggregate, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count
        guard total >= micStreams else { return }
        let head = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = max(head + total * 4, MemoryLayout<AudioHardwareIOProcStreamUsage>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        raw.storeBytes(of: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        raw.storeBytes(of: UInt32(total), toByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size, as: UInt32.self)
        for i in 0..<total { raw.storeBytes(of: i < micStreams ? 0 : 1, toByteOffset: head + i * 4, as: UInt32.self) }
        var a = HAL.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        AudioObjectSetPropertyData(aggregate, &a, 0, nil, UInt32(size), raw)
    }

    func stop() {
        guard aggregate != 0 else { return }
        if let proc { AudioDeviceStop(aggregate, proc); AudioDeviceDestroyIOProcID(aggregate, proc) }
        AudioHardwareDestroyAggregateDevice(aggregate)
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        proc = nil; aggregate = 0; tap = 0
        // Let a callback that is already running finish before the renderer is freed.
        let keep = dsp
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { _ = keep }
    }
    deinit { stop() }
}
