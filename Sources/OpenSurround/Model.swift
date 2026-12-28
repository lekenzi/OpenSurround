import AppKit
import AVFoundation
import CoreAudio
import ServiceManagement
import SurroundDSP

enum Mode: String { case stereo, true71 }

/// Fast-changing meter levels. Kept apart from Model so that only the speaker circles redraw with them.
final class Meters: ObservableObject {
    @Published fileprivate(set) var levels = [Float](repeating: 0, count: 8)
}

/// All the menu bar icon depends on. Redrawing that icon is expensive, so it must not observe Model.
final class IconState: ObservableObject {
    @Published fileprivate(set) var running = false
}

final class Model: ObservableObject {
    static let shared = Model()
    private let d = UserDefaults.standard
    private let work = DispatchQueue(label: "opensurround.audio")
    private var session: Session?          // touched on main
    private var dsp: DSP? { session?.dsp }
    private var timer: Timer?
    private var generation = 0
    private var lastSound = Date()
    let meters = Meters()
    let icon = IconState()
    /// Meters only run while the menu is on screen.
    var menuVisible = false { didSet { if menuVisible != oldValue, running { startTimer() } } }
    private var restartPending = false

    @Published private(set) var running = false { didSet { if icon.running != running { icon.running = running } } }
    @Published private(set) var busy = false
    @Published private(set) var status = "Off"
    @Published private(set) var problem: String?
    @Published private(set) var outputs: [AudioDevice] = []
    @Published private(set) var loopback: AudioDevice?
    @Published private(set) var testing: Int?

    @Published var mode: Mode { didSet { d.set(mode.rawValue, forKey: "mode"); if running { restart() } } }
    /// Empty means "use whatever macOS is using".
    @Published var outputUID: String { didSet { d.set(outputUID, forKey: "output"); if running { restart() } } }
    @Published var bypass = false { didSet { push(RSParamBypass, bypass ? 1 : 0) } }
    @Published var upmix: Bool { didSet { save("upmix", upmix); push(RSParamUpmix, upmix ? 1 : 0) } }
    @Published var swap: Bool { didSet { save("swap", swap); push(RSParamSwapSideBack, swap ? 1 : 0) } }
    @Published var volume: Double { didSet { save("volume", volume); push(RSParamVolume, Float(volume)) } }
    @Published var room: Double { didSet { save("room", room); push(RSParamRoom, Float(room)) } }
    @Published var bass: Double { didSet { save("bass", bass); push(RSParamBass, Float(bass)) } }
    @Published var center: Double { didSet { save("center", center); push(RSParamCenter, Float(center)) } }
    @Published var front: Double { didSet { save("front", front); push(RSParamFrontAngle, Float(front)) } }
    @Published var side: Double { didSet { save("side", side); push(RSParamSideAngle, Float(side)) } }
    @Published var back: Double { didSet { save("back", back); push(RSParamBackAngle, Float(back)) } }

    private init() {
        d.register(defaults: ["upmix": true, "swap": false, "volume": 0.8, "room": 0.2, "bass": 0.7,
                              "center": 1.0, "front": 30.0, "side": 100.0, "back": 145.0])
        mode = Mode(rawValue: d.string(forKey: "mode") ?? "") ?? .stereo
        outputUID = d.string(forKey: "output") ?? ""
        upmix = d.bool(forKey: "upmix"); swap = d.bool(forKey: "swap")
        volume = d.double(forKey: "volume"); room = d.double(forKey: "room"); bass = d.double(forKey: "bass")
        center = d.double(forKey: "center"); front = d.double(forKey: "front")
        side = d.double(forKey: "side"); back = d.double(forKey: "back")
        refreshDevices()
        restoreSystemOutput() // in case the last run ended without cleaning up
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = HAL.address(sel)
            AudioObjectAddPropertyListenerBlock(HAL.system, &a, .main) { [weak self] _, _ in self?.devicesChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in if self?.running == true { self?.restart() }
        }
    }

    private func save(_ k: String, _ v: Any) { d.set(v, forKey: k) }
    private func push(_ p: RSParam, _ v: Float) { if let dsp { rs_set_param(dsp.ptr, p, v) } }
    var params: [(RSParam, Float)] {
        [(RSParamBypass, bypass ? 1 : 0), (RSParamUpmix, upmix ? 1 : 0), (RSParamSwapSideBack, swap ? 1 : 0),
         (RSParamVolume, Float(volume)), (RSParamRoom, Float(room)), (RSParamBass, Float(bass)),
         (RSParamCenter, Float(center)), (RSParamFrontAngle, Float(front)), (RSParamSideAngle, Float(side)),
         (RSParamBackAngle, Float(back))]
    }
    func resetSound() {
        volume = 0.8; room = 0.2; bass = 0.7; center = 1; front = 30; side = 100; back = 145
    }

    // MARK: Open at login

    /// macOS owns this setting, so read it back rather than storing our own copy.
    @Published private(set) var opensAtLogin = SMAppService.mainApp.status == .enabled

    func refreshLogin() { opensAtLogin = SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if on, SMAppService.mainApp.status == .requiresApproval {
                problem = "Allow OpenSurround under System Settings > General > Login Items."
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch { problem = "Could not change the login setting: \(error.localizedDescription)" }
        refreshLogin()
    }

    // MARK: Devices

    private func refreshDevices() {
        let all = HAL.devices()
        outputs = all.filter(\.isHeadphoneCandidate)
        loopback = all.first(where: \.isLoopback71)
    }

    private func devicesChanged() {
        refreshDevices()
        guard running, !busy, let s = session else { return }
        let gone = !outputs.contains { $0.uid == s.output.uid }
        let current = HAL.defaultOutput()
        if mode == .true71 {
            if gone { stop(); problem = "\(s.output.name) was disconnected." }
            else if let current, current.uid != loopback?.uid {
                // The user picked another output in macOS; respect that rather than fight over it.
                d.removeObject(forKey: "restoreOutput")
                stop(); problem = "Stopped because the Mac's sound output was changed."
            }
        } else if gone || (outputUID.isEmpty && current?.uid != s.output.uid) || HAL.sampleRate(s.output.id) == 0 {
            restart()
        }
    }

    private func restoreSystemOutput() {
        guard let uid = d.string(forKey: "restoreOutput") else { return }
        d.removeObject(forKey: "restoreOutput")
        if let dev = HAL.devices().first(where: { $0.uid == uid }) { _ = HAL.setDefaultOutput(dev.id) }
    }

    // MARK: Start and stop

    func toggle() { running || busy ? stop() : start() }

    func restart() {
        guard !restartPending else { return }
        restartPending = true
        stop()
        // Give a newly connected device a moment to settle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.restartPending = false; self.start() }
    }

    func start() {
        guard !running, !busy else { return }
        problem = nil
        if mode == .true71 {
            busy = true; status = "Waiting for permission…"
            // Reading a virtual input device counts as microphone access on macOS.
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async {
                    self.busy = false
                    if ok { self.open() }
                    else { self.fail("Allow OpenSurround under System Settings > Privacy & Security > Microphone.") }
                }
            }
        } else { open() }
    }

    private func fail(_ m: String) { status = "Off"; problem = m; running = false; busy = false }

    private func open() {
        refreshDevices()
        let current = HAL.defaultOutput()
        let picked = outputUID.isEmpty ? current : outputs.first { $0.uid == outputUID }
        guard let out = picked, out.isHeadphoneCandidate else {
            return fail("Choose your headphones under Headphones first.")
        }
        var source = Source.systemStereo
        if mode == .true71 {
            guard let lb = loopback else { return fail("True 7.1 needs a virtual 8+ channel device such as BlackHole 16ch.") }
            source = .loopback(lb)
        }
        busy = true; status = "Starting…"
        generation += 1
        let gen = generation, params = params
        work.async {
            let r = Result { try Session(output: out, source: source, params: params) }
            DispatchQueue.main.async {
                guard gen == self.generation else { if case .success(let s) = r { self.work.async { s.stop() } }; return }
                self.busy = false
                switch r {
                case .failure(let e): self.fail(e.localizedDescription)
                case .success(let s):
                    if case .loopback(let lb) = source, let current, current.uid != lb.uid {
                        self.d.set(current.uid, forKey: "restoreOutput")
                        if !HAL.setDefaultOutput(lb.id) { self.problem = "Set the Mac's sound output to \(lb.name) yourself." }
                    }
                    self.session = s; self.running = true; self.lastSound = Date()
                    self.status = "On: \(out.name)"
                    self.startTimer()
                }
            }
        }
    }

    func stop() {
        generation += 1
        timer?.invalidate(); timer = nil
        if let s = session { session = nil; work.async { s.stop() } }
        running = false; busy = false; testing = nil; status = "Off"
        meters.levels = [Float](repeating: 0, count: 8)
        restoreSystemOutput()
    }

    /// Used on quit: waits until audio is really released.
    func shutdown() { stop(); work.sync {} }

    // MARK: Speaker test and meters

    func test(_ channel: Int) {
        guard let dsp else { return }
        testing = channel
        rs_play_test(dsp.ptr, Int32(channel), 1.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { if self.testing == channel { self.testing = nil } }
    }

    func testAll() {
        for (i, c) in [0, 2, 1, 7, 5, 4, 6, 3].enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.2) { if self.running { self.test(c) } }
        }
    }

    /// 20 updates a second for the meters; once a second, just to notice missing sound, when nobody is looking.
    private func startTimer() {
        timer?.invalidate()
        let interval = menuVisible ? 1.0 / 20 : 1
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = interval / 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let dsp else { return }
        if menuVisible {
            let next = (0..<8).map { c -> Float in
                let v = max(rs_take_peak(dsp.ptr, Int32(c)), meters.levels[c] * 0.8)
                return v < 0.001 ? 0 : v
            }
            if next != meters.levels { meters.levels = next }
        }
        let hint = mode == .stereo
            ? "No sound is arriving. If something is playing, allow OpenSurround under System Settings > Privacy & Security > Screen & System Audio Recording, then turn it off and on."
            : "No sound is arriving. Check that your game or player is using \(loopback?.name ?? "the virtual device")."
        if rs_take_source_peak(dsp.ptr) > 0 {
            lastSound = Date()
            if problem == hint { problem = nil }
        } else if problem == nil, Date().timeIntervalSince(lastSound) > 6 {
            problem = hint
        }
    }
}
