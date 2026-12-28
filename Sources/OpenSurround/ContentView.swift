import SwiftUI

struct ContentView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OpenSurround").font(.headline)
                    Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Toggle("Surround", isOn: Binding(get: { model.running || model.busy }, set: { _ in model.toggle() }))
                    .toggleStyle(.switch).labelsHidden()
            }
            if let p = model.problem {
                Label(p, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SpeakerMap(model: model).frame(height: 220)

            HStack {
                Button("Test all speakers") { model.testAll() }.disabled(!model.running)
                Spacer()
                Toggle("Compare with plain stereo", isOn: $model.bypass).disabled(!model.running)
            }.font(.callout)

            Divider()

            Picker("Source", selection: $model.mode) {
                Text("All Mac audio (stereo)").tag(Mode.stereo)
                Text("True 7.1 (virtual device)").tag(Mode.true71)
            }
            if model.mode == .stereo {
                Toggle("Spread stereo to all speakers", isOn: $model.upmix)
            } else if let lb = model.loopback {
                Text("Using \(lb.name). The Mac's output switches to it while surround is on.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Swap side and back speakers", isOn: $model.swap)
            } else {
                Text("No virtual device with 8 or more channels found. Install BlackHole 16ch to use this.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Headphones", selection: $model.outputUID) {
                Text("Same as Mac").tag("")
                ForEach(model.outputs) { Text($0.name).tag($0.uid) }
            }

            Divider()

            Grid(alignment: .leading, verticalSpacing: 6) {
                row("Volume", $model.volume, 0...1.5) { "\(Int($0 * 100))%" }
                row("Bass", $model.bass, 0...2) { "\(Int($0 * 100))%" }
                row("Centre", $model.center, 0...2) { "\(Int($0 * 100))%" }
                row("Room", $model.room, 0...1) { "\(Int($0 * 100))%" }
                row("Front angle", $model.front, 15...60) { "\(Int($0))°" }
                row("Side angle", $model.side, 70...115) { "\(Int($0))°" }
                row("Back angle", $model.back, 120...170) { "\(Int($0))°" }
            }
            Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            HStack {
                Button("Reset") { model.resetSound() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 360)
        .onAppear { model.refreshLogin() }
        .background(VisibilityProbe { model.menuVisible = $0 })
    }

    private func row(_ name: String, _ v: Binding<Double>, _ range: ClosedRange<Double>, _ text: (Double) -> String) -> some View {
        GridRow {
            Text(name)
            Slider(value: v, in: range).controlSize(.small).accessibilityLabel(name)
            Text(text(v.wrappedValue)).monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
        }.font(.callout)
    }
}

/// Top-down view of the virtual speakers. Click one to hear it.
struct SpeakerMap: View {
    @ObservedObject var model: Model

    private var speakers: [(ch: Int, label: String, name: String, angle: Double)] {
        [(0, "FL", "Front left", -model.front), (2, "C", "Centre", 0), (1, "FR", "Front right", model.front),
         (6, "SL", "Side left", -model.side), (7, "SR", "Side right", model.side),
         (4, "BL", "Back left", -model.back), (5, "BR", "Back right", model.back)]
    }

    var body: some View {
        GeometryReader { g in
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let r = min(g.size.width, g.size.height) / 2 - 20
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 1).frame(width: r * 2, height: r * 2).position(c)
                Image(systemName: "headphones").font(.system(size: 30)).foregroundStyle(.secondary).position(c)
                ForEach(speakers, id: \.ch) { s in
                    let a = s.angle * .pi / 180
                    speaker(s.ch, s.label, s.name).position(x: c.x + r * sin(a), y: c.y - r * cos(a))
                }
                speaker(3, "LFE", "Subwoofer").position(x: 24, y: g.size.height - 20)
            }
        }
    }

    private func speaker(_ ch: Int, _ label: String, _ name: String) -> some View {
        Button { model.test(ch) } label: {
            Text(label).font(.caption.bold())
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                .background(LevelGlow(meters: model.meters, channel: ch))
                .overlay(Circle().stroke(model.testing == ch ? Color.accentColor : Color.secondary.opacity(0.5),
                                         lineWidth: model.testing == ch ? 3 : 1))
        }
        .buttonStyle(.plain).disabled(!model.running)
        .help("\(name): click to test").accessibilityLabel("Test \(name)")
    }
}

/// The glow behind one speaker: the only part of the window that redraws with the meters.
struct LevelGlow: View {
    @ObservedObject var meters: Meters
    let channel: Int
    var body: some View {
        // -50 dB to 0 dB
        let on = Double(max(0, min(1, (20 * log10(max(meters.levels[channel], 1e-6)) + 50) / 50)))
        Circle().fill(Color.accentColor.opacity(on * 0.6)).scaleEffect(1 + on * 0.35)
    }
}

/// Reports when the window it sits in is really on screen.
struct VisibilityProbe: NSViewRepresentable {
    let changed: (Bool) -> Void

    final class Probe: NSView {
        var changed: (Bool) -> Void = { _ in }
        private var token: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            if let token { NotificationCenter.default.removeObserver(token) }
            token = window.map { w in
                NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) {
                    [weak self] _ in self?.report()
                }
            }
            report()
        }
        private func report() {
            let visible = window?.occlusionState.contains(.visible) ?? false
            DispatchQueue.main.async { self.changed(visible) }
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }

    func makeNSView(context: Context) -> Probe { let v = Probe(); v.changed = changed; return v }
    func updateNSView(_ v: Probe, context: Context) { v.changed = changed }
}
