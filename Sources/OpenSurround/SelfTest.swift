import Foundation
import SurroundDSP

/// Offline checks: renders noise from each virtual speaker and measures what reaches each ear.
enum SelfTest {
    static let rate = 48000.0
    static let names = ["FL", "FR", "C", "LFE", "BL", "BR", "SL", "SR"]

    static func noise(_ n: Int, seed: UInt32 = 1) -> [Float] {
        var s = seed
        return (0..<n).map { _ in s = s &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: s)) / 2147483648 * 0.25 }
    }
    static func rms(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(1, x.count))).squareRoot() }
    static func db(_ x: Float) -> Float { 20 * log10(max(x, 1e-9)) }

    static func render(_ input: [[Float]?], rate: Double = rate, setup: (OpaquePointer) -> Void = { _ in }) -> ([Float], [Float]) {
        var st: OSStatus = 0
        guard let e = rs_create(rate, &st) else { fatalError("renderer failed to start: \(st)") }
        defer { rs_destroy(e) }
        rs_set_param(e, RSParamRoom, 0)
        setup(e)
        let n = input.compactMap { $0?.count }.max() ?? 0
        var l = [Float](repeating: 0, count: n), r = l
        let ptrs: [UnsafeMutablePointer<Float>?] = input.map { ch in
            guard let ch else { return nil }
            let p = UnsafeMutablePointer<Float>.allocate(capacity: n); p.initialize(from: ch, count: n); return p
        }
        defer { ptrs.forEach { $0?.deallocate() } }
        let c = ptrs.map { UnsafePointer($0) }
        c.withUnsafeBufferPointer { rs_process(e, $0.baseAddress!, Int32(c.count), &l, &r, Int32(n)) }
        precondition(rs_error_count(e) == 0, "spatial mixer reported errors")
        return (l, r)
    }

    /// Level in dB in half-octave bands from 500 Hz to 16 kHz, with overall loudness removed.
    static func bands(_ x: ArraySlice<Float>) -> [Float] {
        let v: [Float] = stride(from: 0, through: 10, by: 1).map { i in
            let f = 500 * pow(2, Float(i) / 2), w = 2 * Float.pi * f / Float(rate)
            let alpha = sin(w) / (2 * 2.87), a0 = 1 + alpha // Q for half an octave
            var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0, e: Float = 0
            for s in x {
                let y = (alpha * (s - x2) + 2 * cos(w) * y1 - (1 - alpha) * y2) / a0
                x2 = x1; x1 = s; y2 = y1; y1 = y; e += y * y
            }
            return 10 * log10(max(e, 1e-12))
        }
        let mean = v.reduce(0, +) / Float(v.count)
        return v.map { $0 - mean }
    }

    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool, _ detail: String = "") {
            ok = ok && pass
            print("\(pass ? "PASS" : "FAIL")  \(name)  \(detail)")
        }
        let n = 48000, tail = 9600..<48000
        var out: [([Float], [Float])] = []
        for c in 0..<8 {
            var input = [[Float]?](repeating: nil, count: 8)
            input[c] = noise(n)
            out.append(render(input))
        }
        let diff = out.map { db(rms($0.0[tail])) - db(rms($0.1[tail])) }
        for c in [0, 4, 6] {
            check("\(names[c]) is louder on the left", diff[c] > 3, String(format: "%.1f dB", diff[c]))
            check("\(names[c + 1]) is louder on the right", diff[c + 1] < -3, String(format: "%.1f dB", diff[c + 1]))
        }
        check("C is centred", abs(diff[2]) < 1.5, String(format: "%.1f dB", diff[2]))
        check("LFE is centred", abs(diff[3]) < 0.1 && rms(out[3].0[tail]) > 0.001, String(format: "%.1f dB", diff[3]))
        // Mirror positions (30 and 150 degrees) have the same left/right cues, so only tone separates them.
        var bl = [[Float]?](repeating: nil, count: 8); bl[4] = noise(n)
        let mirrored = render(bl) { rs_set_param($0, RSParamBackAngle, 150) }
        let shape = zip(bands(out[0].0[tail]), bands(mirrored.0[tail])).map { $0 - $1 }
        check("Back sounds different from front", shape.map(abs).max()! > 3,
              "front minus back by band: " + shape.map { String(format: "%+.0f", $0) }.joined(separator: " ") + " dB")

        // Swap moves channels 5-6 to the sides.
        var ch5 = [[Float]?](repeating: nil, count: 8); ch5[4] = noise(n)
        let sw = render(ch5) { rs_set_param($0, RSParamSwapSideBack, 1) }
        let err = zip(sw.0[tail], out[6].0[tail]).map { abs($0 - $1) }.max()!
        check("Swap side/back works", err < 1e-3, String(format: "max error %.5f", err))

        // Loud input on every channel must never clip.
        let loud = (0..<8).map { c in noise(n, seed: UInt32(c + 1)).map { $0 * 4 } as [Float]? }
        let lo = render(loud) { rs_set_param($0, RSParamVolume, 1.5) }
        let peak = (lo.0 + lo.1).map(abs).max()!
        check("Limiter prevents clipping", peak <= 0.9701 && peak > 0.5, String(format: "peak %.3f", peak))

        // Stereo: bypass must be bit-close to the source; upmix must stay balanced.
        let a = noise(n, seed: 7), b = noise(n, seed: 9)
        let by = render([a, b]) { rs_set_param($0, RSParamBypass, 1); rs_set_param($0, RSParamVolume, 0.8) }
        let e2 = zip(by.0, a).map { abs($0 - $1 * 0.8) }.max()!
        check("Compare mode is plain stereo", e2 < 1e-4, String(format: "max error %.6f", e2))
        let up = render([a, b])
        let bal = db(rms(up.0[tail])) - db(rms(up.1[tail]))
        check("Stereo upmix is balanced", abs(bal) < 1, String(format: "%.1f dB", bal))
        let lvl = db(rms(up.0[tail])) - db(rms(by.0[tail]))
        check("Upmix loudness is close to stereo", abs(lvl) < 6, String(format: "%.1f dB", lvl))
        let quiet = render([[Float](repeating: 0, count: n), nil])
        check("Silence in, silence out", rms(quiet.0[...]) < 1e-5)

        for sr in [44100.0, 96000.0] {
            let o = render([a, b], rate: sr)
            check("Runs at \(Int(sr)) Hz", rms(o.0[tail]) > 0.001 && o.0.allSatisfy(\.isFinite))
        }

        // Speed: rendering time as a share of real time.
        let t0 = Date(); _ = render((0..<8).map { _ in noise(n * 5) as [Float]? })
        let load = Date().timeIntervalSince(t0) / 5 * 100
        check("CPU load", load < 25, String(format: "%.1f%% of one core (includes test setup)", load))
        return ok
    }
}
