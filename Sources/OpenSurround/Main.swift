import AppKit
import SurroundDSP
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ n: Notification) { Model.shared.shutdown() }
}

struct OpenSurroundApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    // Observe only the icon's state here: anything else would redraw the menu bar icon on every change.
    @ObservedObject var icon = Model.shared.icon
    var body: some Scene {
        MenuBarExtra("OpenSurround", systemImage: icon.running ? "hifispeaker.2.fill" : "hifispeaker.2") {
            ContentView(model: Model.shared)
        }.menuBarExtraStyle(.window)
    }
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--selftest") { exit(SelfTest.run() ? 0 : 1) }
        if args.contains("--devicetest") { exit(deviceTest() ? 0 : 1) }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count { snapshot(args[i + 1]); exit(0) }
        OpenSurroundApp.main()
    }

    /// Runs the real audio path on the current output for two seconds, muted.
    static func deviceTest() -> Bool {
        guard let out = HAL.defaultOutput() else { print("FAIL  no output device"); return false }
        print("Own audio process: \(HAL.ownProcess().map(String.init) ?? "not found")")
        do {
            let s = try Session(output: out, source: .none, params: [(RSParamMute, 1)])
            let p = s.dsp.ptr
            rs_play_test(p, 0, 2)
            let t0 = Date(), c0 = rs_callback_count(p)
            Thread.sleep(forTimeInterval: 1.5)
            let calls = Double(rs_callback_count(p) - c0) / Date().timeIntervalSince(t0)
            let l = rs_take_peak(p, 8), r = rs_take_peak(p, 9), errs = rs_error_count(p)
            s.stop()
            let ok = calls > 10 && l > r && r > 0 && errs == 0 && HAL.ownProcess() != nil
            print(String(format: "%@  %@: %.0f callbacks/s, front-left test peak L %.3f R %.3f, %d errors",
                         ok ? "PASS" : "FAIL", out.name, calls, l, r, Int(errs)))
            return ok
        } catch { print("FAIL  \(error.localizedDescription)"); return false }
    }

    static func snapshot(_ path: String) {
        _ = NSApplication.shared
        let v = NSHostingView(rootView: ContentView(model: Model.shared).background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: .init(origin: .zero, size: v.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = v
        v.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
