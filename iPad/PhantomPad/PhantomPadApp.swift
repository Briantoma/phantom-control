import SwiftUI
import UIKit

@main
struct PhantomPadApp: App {
    @StateObject private var model = PadModel()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(model).preferredColorScheme(.dark)
        }
    }
}

// MARK: - Look

/// Large, touch-first controls on a dark surface.
enum UI {
    static let bg = Color(red: 0.06, green: 0.06, blue: 0.08)
    static let card = Color(white: 1, opacity: 0.06)
    static let line = Color(white: 1, opacity: 0.10)
    static let accent = Color(red: 0.25, green: 0.65, blue: 1)
    static let rec = Color(red: 0.95, green: 0.18, blue: 0.2)
    static let start = Color(red: 0.2, green: 0.85, blue: 0.4)
    static let saved = Color(red: 0.2, green: 0.7, blue: 0.35)
    static let tap: CGFloat = 60   // minimum button height
}

struct BigButton: ButtonStyle {
    var tint: Color = UI.card
    var on = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.bigButtonLook(tint: on ? UI.accent : tint, pressed: configuration.isPressed, enabled: enabled)
    }
}

extension View {
    func card() -> some View {
        padding(14).background(UI.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
    func bigButtonLook(tint: Color = UI.card, pressed: Bool = false, enabled: Bool = true) -> some View {
        font(.title3.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: UI.tap)
            .background(tint.opacity(pressed ? 0.6 : 1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(.white)
            .scaleEffect(pressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.35)
    }
}

/// A big button with a tap and a long-press action (Button can't do both cleanly).
struct PressButton<Label: View>: View {
    var tint: Color = UI.card
    let tap: () -> Void
    let long: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        label()
            .bigButtonLook(tint: tint, enabled: enabled)
            .contentShape(Rectangle())
            .onTapGesture { if enabled { tap() } }
            .onLongPressGesture(minimumDuration: 0.5) { if enabled { long() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tap() }
    }
}

/// Seconds as m:ss.ss.
func clock(_ s: Double) -> String {
    let a = abs(s)
    return (s < 0 ? "−" : "") + String(format: "%d:%05.2f", Int(a) / 60, a.truncatingRemainder(dividingBy: 60))
}
/// "2.90 s" under a minute, m:ss.ss above.
func secs(_ s: Double) -> String { abs(s) < 60 ? String(format: "%.2f s", s) : clock(s) }

/// A tap that also buzzes when Settings ▸ Vibration is on.
@MainActor func buzz(_ m: PadModel, _ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
    if m.haptics { UIImpactFeedbackGenerator(style: style).impactOccurred() }
}

/// Hold to confirm, four steps lit one after the other; `lit` counts them.
/// silent (trigger erase, 1.5 s): the first fifth shows nothing, so a tap stays quiet.
/// Otherwise (black reference, 1 s): the first step lights at once, one more every quarter.
struct HoldToConfirm: ViewModifier {
    @Binding var lit: Int
    var tap: (() -> Void)?
    var total = 1.5
    var silent = true
    let tick: () -> Void
    let done: () -> Void
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onTapGesture { tap?() }
            .onLongPressGesture(minimumDuration: total, maximumDistance: 40, perform: {
                task?.cancel(); lit = 4
                done()
            }, onPressingChanged: { pressing in
                task?.cancel()
                guard pressing else { lit = 0; return }
                let s = silent ? total / 5 : total / 4
                let delays = silent ? [2 * s, s, s] : [0, s, s, s]
                task = Task {
                    for (k, d) in delays.enumerated() {
                        if d > 0 { try? await Task.sleep(nanoseconds: UInt64(d * 1e9)) }
                        if Task.isCancelled { return }
                        lit = k + 1; tick()
                    }
                }
            })
    }
}

// MARK: - Number entry: a keypad pop-up beside the field (no system keyboard over the screen)

/// Which number the keypad is asking for.
enum Entry: String, Identifiable {
    case fps, angle, fraction, post, postSeconds, jump, paW, paH, paX, paY, ratio
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fps: "Frame rate (fps)"
        case .angle: "Shutter angle (°)"
        case .fraction: "Shutter, 1/x second"
        case .post: "Frames after the trigger"
        case .postSeconds: "Seconds after the trigger"
        case .jump: "Jump size (seconds)"
        case .paW: "Area width (px)"
        case .paH: "Area height (px)"
        case .paX: "Left / right from centre (px)"
        case .paY: "Up / down from centre (px)"
        case .ratio: "Width ÷ height (2.39 or 9:16)"
        }
    }
}

/// "12.5", "12,5" or m:ss.ss as a number.
func number(_ t: String) -> Double? {
    let p = t.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
    if p.count == 2, let mn = Double(p[0].isEmpty ? "0" : String(p[0])), let s = Double(p[1]) { return mn * 60 + s }
    return Double(String(t.replacingOccurrences(of: ",", with: ".")))
}

struct Keypad: View {
    let title: String
    let hint: String
    var minus = false
    var max: (() -> Void)?
    let set: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.headline)
            Text(text.isEmpty ? hint : text)
                .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(text.isEmpty ? .secondary : .primary)
                .lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(UI.line, in: RoundedRectangle(cornerRadius: 12))
            let keys = ["7", "8", "9", "4", "5", "6", "1", "2", "3", ".", "0", "⌫",
                        ":", minus ? "±" : (max != nil ? "MAX" : ""), "Set"]
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 8), count: 3), spacing: 8) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                    if k.isEmpty { Color.clear.frame(height: 56) } else {
                        Button(k) { press(k) }
                            .buttonStyle(BigButton(tint: k == "Set" ? UI.accent : k == "MAX" ? UI.rec : UI.line))
                            .frame(height: 56)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 300)
        .preferredColorScheme(.dark)
    }

    private func press(_ k: String) {
        switch k {
        case "⌫": if !text.isEmpty { text.removeLast() }
        case "±": text = text.hasPrefix("-") ? String(text.dropFirst()) : "-" + text
        case "MAX": max?()
        case "Set": set(text)
        default: if text.count < 12 { text += k }
        }
    }
}

extension View {
    /// Shows the keypad next to this view while `current` is `e`.
    func keypad(_ e: Entry, _ current: Binding<Entry?>, hint: String, minus: Bool = false,
                max: (() -> Void)? = nil, set: @escaping (String) -> Void) -> some View {
        popover(isPresented: Binding(get: { current.wrappedValue == e }, set: { if !$0 { current.wrappedValue = nil } })) {
            Keypad(title: e.title, hint: hint, minus: minus,
                   max: max.map { f in { f(); current.wrappedValue = nil } }) { t in
                set(t); current.wrappedValue = nil
            }
            .presentationCompactAdaptation(.popover)
        }
    }
}

extension PadModel {
    var hasClip: Bool { magTake != nil || cines.first { $0.id == selectedCine }?.stored == true }
    var sourceLabel: String { magTake.map { "\($0 + 1)F" } ?? "RAM \(selectedCine)" }
    /// The timeline shows the recording buffer (true) or the clip being played back.
    var showsBuffer: Bool { live || !hasClip }

    /// Camera-setting entries from the keypad.
    func apply(_ e: Entry, _ t: String) {
        guard let v = number(t), v >= 0 else { return }
        switch e {
        case .fps: rate = max(10, Int(v)); settingsEdited()
        case .angle: shutterAngle = min(360, max(0.1, v)); settingsEdited()
        case .fraction: setShutterFraction(Int(v))
        case .post: setPostTrigger(Int(v))
        case .postSeconds: setPostTrigger(Int((v * Double(rate)).rounded()))
        case .jump: if v > 0 { jumpSeconds = min(600, v) }
        default: break
        }
    }
}

// MARK: - The one screen

struct ContentView: View {
    @EnvironmentObject var m: PadModel
    @State private var showSettings = false
    @State private var showPicker = false

    var body: some View {
        VStack(spacing: 12) {
            header
            if m.connected {
                CameraBand()
                TimelineCard()
                RecordRow()
                PlaybackCard()
            } else {
                Spacer()
                ConnectCard()
                Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(UI.bg.ignoresSafeArea())
        .sheet(isPresented: $showSettings) { SettingsSheet() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = m.keepAwake }
        .onChange(of: m.keepAwake) { UIApplication.shared.isIdleTimerDisabled = m.keepAwake }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Circle().fill(m.connected ? .green : .orange).frame(width: 12, height: 12)
            Button { showPicker = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(m.connected ? m.title : "Phantom Control").font(.title2.weight(.bold)).lineLimit(1)
                        Image(systemName: "chevron.down.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }
                    Text(m.status).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .popover(isPresented: $showPicker) { CameraPicker(close: { showPicker = false }) }
            .layoutPriority(1)
            Spacer()
            if m.connected { RAMChips() }
            if !m.macURL.isEmpty {
                Image(systemName: m.macOnline ? "laptopcomputer" : "laptopcomputer.slash")
                    .font(.title3).foregroundStyle(m.macOnline ? .green : .secondary)
            }
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.title2).frame(width: UI.tap, height: UI.tap)
                    .background(UI.card, in: Circle())
            }
            .foregroundStyle(.white)
        }
    }
}

/// Tapping the camera name: the cameras from the IP list that answer, and the demo.
struct CameraPicker: View {
    @EnvironmentObject var m: PadModel
    let close: () -> Void
    @State private var found: [(ip: String, title: String)]?

    var body: some View {
        List {
            Section {
                if let found {
                    if found.isEmpty { Text("No camera answers on the IP list").foregroundStyle(.secondary) }
                    ForEach(found, id: \.ip) { c in
                        pick(c.title, c.ip, on: m.connected && m.host == c.ip) { m.connect(to: c.ip) }
                    }
                } else {
                    HStack { ProgressView(); Text("Looking for cameras…").foregroundStyle(.secondary) }
                }
            } header: { Text("Cameras") } footer: { Text("From the IP list in Settings.") }
            Section {
                pick("Phantom Demo", "this device", on: m.connected && m.host == "127.0.0.1") { m.connect(demo: true) }
            }
        }
        .frame(minWidth: 360, minHeight: 360)
        .preferredColorScheme(.dark)
        .task { found = await m.findCameras() }
    }

    private func pick(_ title: String, _ detail: String, on: Bool, _ go: @escaping () -> Void) -> some View {
        Button { go(); buzz(m); close() } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(detail).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(UI.accent) }
            }
            .frame(minHeight: 48)
        }
        .foregroundStyle(.white)
    }
}

struct ConnectCard: View {
    @EnvironmentObject var m: PadModel
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "video.slash").font(.system(size: 56)).foregroundStyle(.secondary)
            Text("No camera").font(.largeTitle.weight(.bold))
            Text("Phantom Control tries the last camera, then the IP list in Settings.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 14) {
                Button("Connect") { m.connect() }.buttonStyle(BigButton(tint: UI.accent))
                Button("Demo camera") { m.connect(demo: true) }.buttonStyle(BigButton())
            }
            .frame(maxWidth: 520, maxHeight: UI.tap)
        }
        .card()
    }
}

/// The camera's RAM partitions, in the header.
struct RAMChips: View {
    @EnvironmentObject var m: PadModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(m.cines) { c in
                    let on = c.id == m.selectedCine && m.magTake == nil
                    Button { m.selectedCine = c.id; m.magTake = nil; buzz(m) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("RAM \(c.id)").font(.headline)
                            Text(c.state).font(.caption).foregroundStyle(c.state == "Recording" ? UI.rec : .secondary)
                        }
                        .frame(minWidth: 84, minHeight: UI.tap, alignment: .leading).padding(.horizontal, 12)
                        .background(on ? UI.accent.opacity(0.35) : UI.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .foregroundStyle(.white)
                }
            }
        }
        .frame(maxWidth: 300)
    }
}

// MARK: - Top: camera settings

struct CameraBand: View {
    @EnvironmentObject var m: PadModel
    @State private var entry: Entry?
    @State private var showWB = false

    var body: some View {
        HStack(spacing: 10) {
            Button { entry = .fps } label: { tile("Frame rate", "\(m.rate)", "fps") }
                .keypad(.fps, $entry, hint: "\(m.rate)", max: { m.setMaxRate() }) { m.apply(.fps, $0) }
            shutterTile
            resolutionTile
            if !m.eiChoices.isEmpty {
                Menu {
                    ForEach(m.eiChoices, id: \.self) { e in Button("EI \(e)") { m.setEI(e) } }
                } label: { tile("EI", "\(m.ei)", "ISO") }
            }
            Button { showWB = true } label: { tile("White balance", wbValue, wbSub) }
                .popover(isPresented: $showWB) { WBPanel() }
        }
        .foregroundStyle(.white)
        .card()
    }

    private var wbValue: String { m.adj["wbtemp"].map { "\(Int($0.rounded()))K" } ?? "WB" }
    private var wbSub: String { m.adj["wbcc"].map { String(format: "CC %+.2f", $0) } ?? "tap to set" }

    /// Every tile: the same title line, value size and sub line.
    private func tile(_ label: String, _ value: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).frame(height: 20)
            Text(value).font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5).frame(height: 34)
            Text(sub).font(.subheadline.weight(.semibold)).foregroundStyle(UI.accent).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7).frame(height: 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 90)
        .padding(.horizontal, 12)
        .background(UI.line, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var shutterTile: some View {
        Menu {
            ForEach(PadModel.shutterAngles, id: \.self) { a in
                Button(Self.angle(a)) { m.shutterAngle = a; m.settingsEdited() }
            }
            Divider()
            Button("Type an angle…") { entry = .angle }
            Button("Type 1/x second…") { entry = .fraction }
        } label: { tile("Shutter", Self.angle(m.shutterAngle), "1/\(m.shutterDenominator) s") }
        .keypad(.angle, $entry, hint: Self.angle(m.shutterAngle)) { m.apply(.angle, $0) }
        .background(Color.clear.keypad(.fraction, $entry, hint: "\(m.shutterDenominator)") { m.apply(.fraction, $0) })
    }

    private var resolutionTile: some View {
        Menu {
            // VEO 4K / Flex 4K: 4K mode is the 4096-wide sizes, 2K mode the 2048-wide ones.
            let all = m.resolutions
            ForEach([("4K mode", 4096), ("2K mode", 2048), ("Other", 0)], id: \.1) { title, w in
                let list = all.filter { w == 0 ? ($0.w != 4096 && $0.w != 2048) : $0.w == w }
                if !list.isEmpty {
                    Section(title) {
                        ForEach(list, id: \.h) { r in
                            Button("\(r.w) × \(r.h)  \(aspect(r.w, r.h))") { m.resW = r.w; m.resH = r.h; m.settingsEdited() }
                        }
                    }
                }
            }
        } label: {
            tile("Resolution", "\(m.resW)×\(m.resH)",
                 m.resW == 4096 ? "4K mode" : m.resW == 2048 ? "2K mode" : aspect(m.resW, m.resH))
        }
    }

    private func aspect(_ w: Int, _ h: Int) -> String { String(format: "%.2f:1", Double(w) / Double(max(1, h))) }

    static func angle(_ a: Double) -> String { a == a.rounded() ? "\(Int(a))°" : String(format: "%g°", a) }
}

/// One video.adj value: label, value, slider. Double-tap the value for its default.
struct VideoRow: View {
    @EnvironmentObject var m: PadModel
    let c: PadModel.VideoControl
    var big = false
    @State private var typing = false
    var body: some View {
        let v = m.adj[c.key] ?? c.neutral
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(c.label).font(big ? .title3.weight(.semibold) : .body).lineLimit(1).minimumScaleFactor(0.6)
                Spacer()
                let shown = c.key == "wbtemp" ? "\(Int(v.rounded())) K" : c.scaled ? String(format: "%.2f", v) : String(Int(v.rounded()))
                if big {
                    // Looks like a field, so it's clear it can be typed.
                    Label(shown, systemImage: "pencil")
                        .font(.system(size: 34, weight: .bold)).monospacedDigit()
                        .foregroundStyle(UI.accent)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 12).stroke(UI.accent, lineWidth: 2))
                        .fixedSize()
                } else {
                    Text(shown).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { typing = false; m.setVideo(c.key, c.neutral); buzz(m) }
            .onTapGesture { typing.toggle() }
            let bind = Binding(get: { m.adj[c.key] ?? c.neutral }, set: { m.setVideo(c.key, $0) })
            if c.key == "wbtemp" { Slider(value: bind, in: c.min...c.max, step: 10) }
            else { Slider(value: bind, in: c.min...c.max) }
            // Typed in place (a pop-up can't open from inside the WB pop-up).
            if typing {
                Keypad(title: c.label, hint: c.scaled ? String(format: "%.2f", v) : String(Int(v.rounded())), minus: c.min < 0) { t in
                    if let n = number(t) { m.setVideo(c.key, c.key == "wbtemp" ? (n / 10).rounded() * 10 : n) }
                    typing = false
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// White balance pop-up: Kelvin, CC, auto white balance on a spot you drag over the picture.
struct WBPanel: View {
    @EnvironmentObject var m: PadModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("White balance").font(.title2.weight(.bold))
            spotPicker
            Button { m.autoWhiteBalance(); buzz(m, .medium) } label: {
                Label("Auto white balance on the spot", systemImage: "eyedropper.halffull")
            }
            .buttonStyle(BigButton(tint: UI.accent)).frame(height: UI.tap)
            let rows = PadModel.videoControls.filter { PadModel.whiteBalanceKeys.contains($0.key) && m.adj[$0.key] != nil }
            if rows.isEmpty { Text("The camera reports no white balance settings").foregroundStyle(.secondary) }
            if m.adj["wbcc"] == nil {
                Text("No CC: this camera doesn't report video.adj.wbcc").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.key) { c in VideoRow(c: c, big: true) }
            Text("Drag the square onto a grey card (not clipped). Tap a blue value to type it; double-tap a value, or the picture, for its default.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(.dark)
        .onAppear { m.readVideoSettings() }
    }

    /// The picture's shape; the square is where the camera measures.
    private var spotPicker: some View {
        GeometryReader { g in
            let W = g.size.width, H = g.size.height
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color(white: 0.12)).overlay(Rectangle().stroke(UI.line))
                RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.55)).overlay(RoundedRectangle(cornerRadius: 4).stroke(.white, lineWidth: 2))
                    .frame(width: 40, height: 40)
                    .offset(x: m.wbSpot.x * W - 20, y: m.wbSpot.y * H - 20)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                m.wbSpot = CGPoint(x: min(0.97, max(0.03, v.location.x / W)), y: min(0.95, max(0.05, v.location.y / H)))
            })
            .onTapGesture(count: 2) { m.wbSpot = CGPoint(x: 0.5, y: 0.5); buzz(m) }
        }
        .aspectRatio(max(0.3, Double(m.resW) / Double(max(1, m.resH))), contentMode: .fit)
        .frame(maxWidth: .infinity)
        .accessibilityLabel("White balance spot")
    }
}

/// Trigger position in its own window: drag the partition like a clip to place the trigger.
struct TriggerSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var entry: Entry?
    @State private var dragStart: Int?

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Text("Trigger position").font(.title.weight(.bold))
                Spacer()
                Button("Done") { dismiss() }.font(.title3.weight(.semibold))
            }
            HStack {
                side("Before trigger", m.preTrigger, .leading)
                Spacer()
                side("After trigger", m.postTrigger, .trailing)
            }
            GeometryReader { g in
                let cap = max(1, m.capacity)
                let x = g.size.width * CGFloat(m.preTrigger) / CGFloat(cap)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 12).fill(UI.line)
                    RoundedRectangle(cornerRadius: 12).fill(UI.accent.opacity(0.35)).frame(width: max(0, x))
                    Capsule().fill(UI.rec).frame(width: 6).offset(x: min(max(0, x - 3), g.size.width - 6))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { v in
                        let start = dragStart ?? m.postTrigger
                        if dragStart == nil { dragStart = start }
                        // dragging right moves the trigger later: more before, less after
                        m.setPostTrigger(start - Int(Double(v.translation.width) / Double(g.size.width) * Double(cap)))
                    }
                    .onEnded { _ in dragStart = nil; buzz(m) })
            }
            .frame(height: 80)
            Text("RAM holds \(m.capacity) frames · \(secs(Double(m.capacity) / Double(max(1, m.rate)))) at \(m.rate) fps")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Start") { m.setPostTrigger(m.capacity); buzz(m) }
                Button("Middle") { m.setPostTrigger(m.capacity / 2); buzz(m) }
                Button("End") { m.setPostTrigger(0); buzz(m) }
            }
            .buttonStyle(BigButton()).frame(height: UI.tap)
            HStack(spacing: 10) {
                Button("Type frames…") { entry = .post }
                    .keypad(.post, $entry, hint: "\(m.postTrigger)") { m.apply(.post, $0) }
                Button("Type seconds…") { entry = .postSeconds }
                    .keypad(.postSeconds, $entry, hint: String(format: "%.2f", Double(m.postTrigger) / Double(max(1, m.rate)))) {
                        m.apply(.postSeconds, $0)
                    }
            }
            .buttonStyle(BigButton()).frame(height: UI.tap)
            Spacer()
        }
        .padding(24)
        .presentationDetents([.height(600)])
        .preferredColorScheme(.dark)
    }

    private func side(_ label: String, _ frames: Int, _ a: HorizontalAlignment) -> some View {
        VStack(alignment: a, spacing: 2) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(secs(Double(frames) / Double(max(1, m.rate)))).font(.title.weight(.bold)).monospacedDigit()
            Text("\(frames) fr").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

// MARK: - Timeline: the recording buffer when live, the clip in playback

struct TimelineCard: View {
    @EnvironmentObject var m: PadModel
    @State private var showTrigger = false
    @State private var drag: Drag?
    enum Drag { case start, trigger, scrub }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            VStack(spacing: 8) {
                Group { if m.showsBuffer { liveHeader(ctx.date) } else { playHeader } }
                    .frame(height: 36)
                bar(ctx.date)
                footer.frame(height: 22)
            }
        }
        .card()
        .sheet(isPresented: $showTrigger) { TriggerSheet() }
    }

    /// The frame span shown: the partition around the trigger when live, the clip in playback.
    private var span: (lo: Int, hi: Int) {
        m.showsBuffer ? (-m.preTrigger, max(m.postTrigger, -m.preTrigger + 1)) : (m.clip.lo, max(m.clip.hi, m.clip.lo + 1))
    }

    private func filled(_ now: Date) -> (pre: Int, post: Int) {
        let r = Double(max(1, m.rate))
        guard let a = m.armedAt else { return (0, 0) }
        if let t = m.triggeredAt {
            return (min(m.preTrigger, Int(t.timeIntervalSince(a) * r)), min(m.postTrigger, Int(now.timeIntervalSince(t) * r)))
        }
        return (min(m.preTrigger, Int(now.timeIntervalSince(a) * r)), 0)
    }

    private func liveHeader(_ now: Date) -> some View {
        let f = filled(now), r = Double(max(1, m.rate))
        let state = m.armedAt == nil ? "not recording"
            : m.triggeredAt == nil ? "buffer \(f.pre) / \(m.preTrigger) fr"
            : f.post >= m.postTrigger ? "stored" : "after trigger \(f.post) / \(m.postTrigger) fr"
        return HStack(alignment: .center) {
            Text("LIVE").font(.title2.weight(.heavy)).foregroundStyle(UI.rec)
            Text(state).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            // Looks like a button: it opens the trigger window.
            Button { showTrigger = true } label: {
                HStack(spacing: 6) {
                    Text("Trigger: before \(secs(Double(m.preTrigger) / r))  ·  after \(secs(Double(m.postTrigger) / r))").monospacedDigit()
                    Image(systemName: "slider.horizontal.3")
                }
                .padding(.horizontal, 14).frame(height: 36)
                .background(UI.line, in: Capsule())
            }
            .foregroundStyle(UI.rec)
        }
        .font(.headline)
    }

    private var playHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(m.sourceLabel).font(.headline).foregroundStyle(.secondary)
            Text("\(m.playFrame)").font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
            Text("fr").foregroundStyle(.secondary)
            Spacer()
            Text(secs(Double(m.playFrame - m.clip.lo) / m.playbackFPS)).font(.title2.weight(.semibold)).monospacedDigit()
            Text("@ \(String(format: "%g", m.playbackFPS)) fps").foregroundStyle(.secondary)
        }
    }

    private func bar(_ now: Date) -> some View {
        GeometryReader { g in
            let s = span, w = g.size.width
            let x = { (f: Int) -> CGFloat in w * CGFloat(Double(f - s.lo) / Double(s.hi - s.lo)) }
            let frame = { (px: CGFloat) -> Int in s.lo + Int((Double(min(max(0, px), w) / w) * Double(s.hi - s.lo)).rounded()) }
            let startX = w * CGFloat(min(1, max(0, m.playStartPct)))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10).fill(UI.line)
                if m.showsBuffer {
                    let f = filled(now)
                    RoundedRectangle(cornerRadius: 8).fill(UI.accent.opacity(0.45))
                        .frame(width: max(0, x(-m.preTrigger + f.pre) - x(-m.preTrigger))).offset(x: x(-m.preTrigger))
                    RoundedRectangle(cornerRadius: 8).fill(UI.accent.opacity(0.45))
                        .frame(width: max(0, x(f.post) - x(0))).offset(x: x(0))
                } else {
                    ForEach(m.currentRanges) { r in
                        let tint = m.isSaved(r) ? UI.saved : UI.accent
                        RoundedRectangle(cornerRadius: 6).fill(tint.opacity(r == m.selectedRange ? 0.85 : 0.45))
                            .frame(width: max(4, x(r.hi) - x(r.lo))).offset(x: x(r.lo))
                    }
                    Rectangle().fill(.yellow.opacity(0.6)).frame(width: max(2, x(m.outPoint) - x(m.inPoint)), height: 6)
                        .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 4)
                        .offset(x: x(m.inPoint))
                    Capsule().fill(.white).frame(width: 4).offset(x: min(max(0, x(m.playFrame) - 2), w - 4))
                }
                // the trigger: frame 0 (drag it while live to move the trigger)
                if (s.lo...s.hi).contains(0) {
                    Rectangle().fill(UI.rec).frame(width: m.showsBuffer ? 5 : 3).offset(x: x(0) - (m.showsBuffer ? 2.5 : 1.5))
                    // its flag: a red dot on top of the line
                    Circle().fill(UI.rec).frame(width: 12, height: 12)
                        .frame(width: 26, height: 22)
                        .background(.black, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(UI.rec, lineWidth: 1.5))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .offset(x: x(0) - 13, y: -14)
                }
                // the green marker: where playback starts after Live (only shown while live)
                if m.showsBuffer {
                    Rectangle().fill(UI.start).frame(width: 3).offset(x: startX - 1.5)
                    Text("\(Int((m.playStartPct * 100).rounded()))%").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.black)
                        .frame(width: 44, height: 24).background(UI.start, in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .offset(x: startX - 22, y: -14)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    // What the finger grabbed is decided once, at touch-down: a marker that moves
                    // away from where the drag started stays held (it used to drop after 30 pt).
                    if drag == nil {
                        if m.showsBuffer && abs(v.startLocation.x - startX) < 34 { drag = .start }
                        else if m.showsBuffer && abs(v.startLocation.x - x(0)) < 34 { drag = .trigger }
                        else { drag = .scrub }
                    }
                    let px = min(max(0, v.location.x), w)
                    switch drag {
                    case .start: m.playStartPct = Double(px / w)
                    case .trigger: m.setPostTrigger(Int((Double(m.capacity) * Double(1 - px / w)).rounded()))
                    default: if !m.showsBuffer { m.seek(frame(px)) }
                    }
                }
                .onEnded { v in
                    // A tap on another range: go to its start (inside the current one a tap just scrubs).
                    if drag == .scrub, !m.showsBuffer, abs(v.translation.width) < 6 {
                        let f = frame(v.location.x)
                        if let r = m.currentRanges.first(where: { $0.lo <= f && f <= $0.hi }), r != m.selectedRange { m.selectRange(r); buzz(m) }
                    }
                    if drag == .trigger || drag == .start { buzz(m) }
                    drag = nil
                })
        }
        .frame(height: 52)
        .padding(.top, 14)   // room for the green flag
    }

    private var footer: some View {
        HStack {
            if m.showsBuffer {
                let r = Double(max(1, m.rate))
                Text("RAM \(secs(Double(m.capacity) / r)) · \(m.capacity) fr").monospacedDigit()
                Spacer()
                Text("Playback starts at \(Int((m.playStartPct * 100).rounded()))%")
                    .foregroundStyle(UI.start).monospacedDigit()
            } else {
                Text("IN \(m.inPoint)").monospacedDigit()
                Spacer()
                Text("\(m.outPoint - m.inPoint + 1) fr · \(secs(Double(m.outPoint - m.inPoint + 1) / m.playbackFPS))")
                    .monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Text("OUT \(m.outPoint)").monospacedDigit()
            }
        }
        .font(.headline)
    }
}

// MARK: - Middle: Live / Playback and Black Ref · trigger with play controls · clips and IN / OUT

struct RecordRow: View {
    @EnvironmentObject var m: PadModel
    @State private var lit = 0
    @State private var brefLit = 0
    @State private var confirmErase = false
    @State private var confirmBref = false
    @State private var showClips = false
    private let height: CGFloat = 200

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(spacing: 10) {
                Group {
                    if m.live {
                        Button { m.reverse = false; m.speed = 1; m.enterPlayback(); buzz(m) } label: {
                            Label("Playback", systemImage: "play.rectangle.fill")
                        }
                        .buttonStyle(BigButton(tint: UI.accent))
                        .disabled(!m.hasClip)
                    } else {
                        Button { m.goLive(); buzz(m) } label: { Label("Live", systemImage: "dot.radiowaves.left.and.right") }
                            .buttonStyle(BigButton(tint: UI.saved))
                    }
                }
                .frame(height: 64)
                blackRef
                brefInfo.frame(height: 40)
            }
            .frame(maxWidth: .infinity).frame(height: height)
            trigger
            VStack(spacing: 10) {
                Button { m.refreshMag(); showClips = true } label: { Label("Clips", systemImage: "list.bullet.rectangle") }
                    .buttonStyle(BigButton())
                    .frame(height: 64)
                    .popover(isPresented: $showClips) { ClipList(close: { showClips = false }) }
                HStack(spacing: 10) {
                    PressButton(tap: { m.markIn(); buzz(m) }, long: { m.clearIn(); buzz(m, .heavy) }) {
                        VStack(spacing: 2) { Text("IN"); Text("hold: clear").font(.caption2).opacity(0.6) }
                    }
                    PressButton(tap: { m.markOut(); buzz(m) }, long: { m.clearOut(); buzz(m, .heavy) }) {
                        VStack(spacing: 2) { Text("OUT"); Text("hold: clear").font(.caption2).opacity(0.6) }
                    }
                }
                .disabled(m.live || !m.hasClip)
            }
            .frame(maxWidth: .infinity).frame(height: height)
        }
        .frame(height: height)
        .alert("Black reference", isPresented: $confirmBref) {
            Button("Cancel", role: .cancel) {}
            Button("Run") { m.blackReference(); buzz(m, .heavy) }
        } message: {
            Text("Cap the lens if the camera has no mechanical shutter.")
        }
        .alert("Erase RAM, can't be undone", isPresented: $confirmErase) {
            Button("Cancel", role: .cancel) {}
            Button("Erase", role: .destructive) { m.eraseRAMAndArm(); buzz(m, .heavy) }
        } message: {
            Text("Every clip in the camera's memory is deleted. The camera then records again.")
        }
    }

    /// Hold 1 s: four quarters light (the first at once), then it asks before running.
    private var blackRef: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(UI.card)
            HStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { q in
                    Capsule().fill(.white.opacity(q < brefLit ? 1 : 0)).frame(height: 4)
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 6)
            VStack(spacing: 0) {
                Label("Black Ref", systemImage: "circle.lefthalf.filled").font(.title3.weight(.semibold))
                Text("hold").font(.caption2.weight(.semibold)).opacity(0.6)
            }
            .frame(maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .frame(minHeight: UI.tap)
        .contentShape(Rectangle())
        .modifier(HoldToConfirm(lit: $brefLit, total: 1, silent: false, tick: { buzz(m) },
                                done: { confirmBref = true; buzz(m, .heavy) }))
        .accessibilityLabel("Black reference")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { confirmBref = true }
    }

    /// The black reference's conditions against now; red once fps / resolution changed or the sensor moved > 5 °C.
    private var brefInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let b = m.bref {
                Text("Ref sensor \(b.sensor)° cam \(b.camera)° · now \(m.sensorTemp)° / \(m.cameraTemp)°")
                Text("Ref \(b.rate) fps \(b.w)×\(b.h) · now \(m.rate) fps \(m.resW)×\(m.resH)")
            } else {
                Text("No black reference from this iPad yet")
                Text("Now sensor \(m.sensorTemp)° · camera \(m.cameraTemp)°")
            }
        }
        .font(.caption.weight(.semibold)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.6)
        .foregroundStyle(m.brefStale ? UI.rec : .secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Tap: trigger. Hold 1.5 s: after a silent first fifth the ring lights a quarter at a
    /// time, then asks to erase RAM.
    private var trigger: some View {
        ZStack {
            Circle().fill(UI.rec).shadow(color: UI.rec.opacity(0.5), radius: 18)
            ForEach(0..<4, id: \.self) { q in
                Circle().trim(from: Double(q) / 4 + 0.01, to: Double(q + 1) / 4 - 0.01)
                    .stroke(.white.opacity(q < lit ? 1 : 0), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(7)
            }
            VStack(spacing: 4) {
                Text("TRIGGER").font(.title.weight(.heavy))
                Text(m.live ? "hold: erase RAM" : "tap: live · hold: erase").font(.caption.weight(.semibold)).opacity(0.75)
            }
            .foregroundStyle(.white)
        }
        .frame(width: 190, height: 190)
        .contentShape(Circle())
        .modifier(HoldToConfirm(lit: $lit, tap: { if m.live { m.trigger(); buzz(m, .heavy) } else { m.goLive(); buzz(m) } }, tick: { buzz(m) },
                                done: { confirmErase = true; buzz(m, .heavy) }))
        .accessibilityLabel("Trigger")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Erase RAM") { confirmErase = true }
    }

}

/// What can be played: the RAM partitions holding a clip, and the CineMag takes.
struct ClipList: View {
    @EnvironmentObject var m: PadModel
    let close: () -> Void
    @State private var renaming: PadModel.MagTake?
    @State private var newName = ""
    var body: some View {
        NavigationStack {
            List {
                Section("Camera RAM") {
                    let stored = m.cines.filter(\.stored)
                    if stored.isEmpty { Text("No clip in RAM").foregroundStyle(.secondary) }
                    ForEach(stored) { c in
                        row("RAM \(c.id)", "\(c.last - c.first + 1) fr", on: m.magTake == nil && m.selectedCine == c.id) {
                            m.selectedCine = c.id; m.magTake = nil; m.enterPlayback()
                        }
                    }
                }
                Section {
                    if m.magTakes.isEmpty { Text("No takes on the CineMag").foregroundStyle(.secondary) }
                    ForEach(m.magTakes.reversed()) { t in   // the last take first
                        let name = m.takeName(t)
                        row(name.isEmpty ? "Take \(t.label)" : "\(t.label) · \(name)",
                            "\(t.frames) fr" + (t.rate > 0 ? " · \(t.rate) fps" : ""), on: m.magTake == t.id) {
                            m.selectMagTake(t); m.enterPlayback()
                        }
                        .swipeActions { Button("Rename") { newName = name; renaming = t }.tint(UI.accent) }
                        .contextMenu { Button("Rename…", systemImage: "pencil") { newName = name; renaming = t } }
                    }
                } header: { Text("CineMag") } footer: {
                    Text("Names stay on this iPad and go to the Mac; the camera keeps none.")
                }
            }
            .navigationTitle("Clips")
            .toolbar { Button("Refresh") { m.refreshMag() } }
            .alert("Rename take \(renaming?.label ?? "")", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { if let t = renaming { m.renameTake(t, newName) } }
            } message: { Text("Swipe a take, or touch and hold it, to rename.") }
        }
        .frame(minWidth: 380, minHeight: 460)
        .preferredColorScheme(.dark)
    }

    private func row(_ title: String, _ detail: String, on: Bool, _ pick: @escaping () -> Void) -> some View {
        Button { pick(); buzz(m); close() } label: {
            HStack {
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                Text(detail).monospacedDigit().foregroundStyle(.secondary)
                if on { Image(systemName: "checkmark").foregroundStyle(UI.accent) }
            }
            .frame(minHeight: 48)
        }
        .foregroundStyle(.white)
    }
}

// MARK: - Bottom: playback

struct PlaybackCard: View {
    @EnvironmentObject var m: PadModel
    @State private var saveTarget: SaveTarget?
    @State private var askClear = false
    @State private var askDelete: PadModel.ClipRange?
    @State private var entry: Entry?

    enum SaveTarget: String, Identifiable { case mag = "CineMag", mac = "Mac"; var id: String { rawValue } }

    var body: some View {
        VStack(spacing: 10) {
            transport
            ShuttleBar().disabled(!m.hasClip)
            modes
            rangesRow
            saves
        }
        .frame(maxHeight: .infinity)   // spare screen height makes these buttons taller
        .card()
        .confirmationDialog("Save to \(saveTarget?.rawValue ?? "")", isPresented: Binding(
            get: { saveTarget != nil }, set: { if !$0 { saveTarget = nil } }), titleVisibility: .visible, presenting: saveTarget) { t in
            ForEach(Array(m.currentRanges.enumerated()), id: \.element) { i, r in
                Button("Range \(i + 1)  (\(r.lo) – \(r.hi), \(r.frames) fr)") { save(t, [r]) }
            }
            Button("All \(m.currentRanges.count) ranges") { save(t, nil) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Clear", isPresented: $askClear, titleVisibility: .visible) {
            if m.currentRanges.count == 1 {
                Button("Delete the range", role: .destructive) { m.clearAllRanges(); buzz(m, .heavy) }
            } else {
                if m.selectedRange != nil { Button("Current range", role: .destructive) { m.clearCurrentRange(); buzz(m, .heavy) } }
                Button("All \(m.currentRanges.count) ranges", role: .destructive) { m.clearAllRanges(); buzz(m, .heavy) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(askDelete.map { "Delete range \($0.lo) → \($0.hi)?" } ?? "", isPresented: Binding(
            get: { askDelete != nil }, set: { if !$0 { askDelete = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let r = askDelete { m.removeRange(r); buzz(m, .heavy) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func save(_ t: SaveTarget, _ only: [PadModel.ClipRange]?) {
        buzz(m, .medium)
        if t == .mag { m.saveRangesToMag(only: only) } else { m.saveRangesToMac(only: only) }
    }

    private var jump: String { String(format: "%gs", m.jumpSeconds) }

    /// Every playback button on one row: −jump +jump · ◀ ‖ ▶ · frame back, frame forward.
    /// Hold a jump to set its size; pressing a play button again doubles its speed.
    private var transport: some View {
        let back = m.isPlaying && m.reverse, fwd = m.isPlaying && !m.reverse
        return HStack(spacing: 8) {
            PressButton(tap: { m.jump(-1); buzz(m) }, long: { entry = .jump; buzz(m, .medium) }) { Text("−" + jump) }
                .keypad(.jump, $entry, hint: String(format: "%g", m.jumpSeconds)) { m.apply(.jump, $0) }
            PressButton(tap: { m.jump(1); buzz(m) }, long: { entry = .jump; buzz(m, .medium) }) { Text("+" + jump) }
            Button { m.playBackward(); buzz(m) } label: { playLabel(back, reverse: true) }
                .buttonStyle(BigButton(on: back))
            Button { m.pause(); buzz(m) } label: { Image(systemName: "pause.fill").font(.title2) }
                .buttonStyle(BigButton(on: m.hasClip && !m.live && !m.isPlaying))
            Button { m.playForward(); buzz(m) } label: { playLabel(fwd, reverse: false) }
                .buttonStyle(BigButton(on: fwd))
            Button { m.step(-1); buzz(m) } label: { Image(systemName: "backward.frame.fill") }
            Button { m.step(1); buzz(m) } label: { Image(systemName: "forward.frame.fill") }
        }
        .buttonStyle(BigButton())
        .frame(minHeight: UI.tap, maxHeight: 84)
        .disabled(!m.hasClip)
    }

    private func playLabel(_ on: Bool, reverse: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill").font(.title2).scaleEffect(x: reverse ? -1 : 1)
            if on && m.speed > 1 { Text("\(m.speed)×").font(.headline).monospacedDigit() }
        }
    }

    /// One button cycles the play mode; Loop stays on its own.
    private var modes: some View {
        HStack(spacing: 8) {
            Button { m.playMode = m.playMode.next; m.restartIfPlaying(); buzz(m) } label: {
                Label("Play: \(m.playMode.rawValue)", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(BigButton(tint: UI.accent.opacity(0.45)))
            Button { m.loop.toggle(); m.restartIfPlaying(); buzz(m) } label: { Label("Loop", systemImage: "repeat") }
                .buttonStyle(BigButton(on: m.loop))
                .frame(width: 160)
        }
        .frame(minHeight: UI.tap, maxHeight: 84)
    }

    /// Always the same height, so ranges never push other buttons off screen.
    /// Tap a range to go to it, hold it to delete it. Saved ranges are green.
    private var rangesRow: some View {
        HStack(spacing: 8) {
            Button("Clear") {
                if m.currentRanges.isEmpty { m.clearCurrentRange(); buzz(m, .medium) } else { askClear = true }
            }
            .buttonStyle(BigButton()).frame(width: 110)
            .disabled(!m.hasClip || m.live)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if m.currentRanges.isEmpty {
                        Text(m.magTake != nil ? "CineMag take: IN / OUT only" : "No ranges yet: IN starts one")
                            .foregroundStyle(.secondary).padding(.horizontal, 8)
                    }
                    ForEach(Array(m.currentRanges.enumerated()), id: \.element) { i, r in
                        let tint = m.isSaved(r) ? UI.saved : UI.accent
                        VStack(spacing: 1) {
                            HStack(spacing: 4) {
                                Text("R\(i + 1)").font(.headline)
                                if m.isSaved(r) { Image(systemName: "checkmark").font(.caption.weight(.bold)) }
                            }
                            Text("\(r.lo) → \(r.hi)").font(.caption).monospacedDigit()
                        }
                        .padding(.horizontal, 14).frame(height: UI.tap)
                        .background(r == m.selectedRange ? tint.opacity(0.75) : tint.opacity(m.isSaved(r) ? 0.4 : 0.15),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                        .contentShape(Rectangle())
                        .onTapGesture { m.selectRange(r); buzz(m) }
                        .onLongPressGesture(minimumDuration: 0.6) { askDelete = r; buzz(m, .medium) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(named: "Delete") { askDelete = r }
                    }
                }
            }
        }
        .frame(height: UI.tap)
    }

    private var saves: some View {
        HStack(spacing: 10) {
            Button { pick(.mag) } label: { Label("Save to CineMag", systemImage: "internaldrive") }
            Button { pick(.mac) } label: { Label("Save to Mac", systemImage: "laptopcomputer") }
                .disabled(!m.macOnline)
        }
        .buttonStyle(BigButton())
        .frame(minHeight: UI.tap, maxHeight: 84)
        .disabled(m.saving || !m.hasClip || m.magTake != nil)
        .overlay(alignment: .bottom) {
            if let s = m.saveStatus { Text(s).font(.caption).foregroundStyle(.secondary).offset(y: 16) }
        }
    }

    /// With several ranges, ask which to save; otherwise save straight away.
    private func pick(_ t: SaveTarget) {
        if m.currentRanges.count > 1 { saveTarget = t } else { save(t, nil) }
    }
}

/// Spring shuttle: push left or right for faster playback that way; let go and it stops.
struct ShuttleBar: View {
    @EnvironmentObject var m: PadModel
    @State private var offset: CGFloat = 0
    @State private var position = 0
    @State private var grabbed = false

    var body: some View {
        GeometryReader { g in
            let half = g.size.width / 2 - 40
            let steps = max(1, m.shuttleSteps.count)
            ZStack {
                Capsule().fill(UI.line)
                HStack {
                    Image(systemName: "backward.fill"); Text("SHUTTLE").font(.footnote.weight(.bold))
                    Spacer()
                    Text("SHUTTLE").font(.footnote.weight(.bold)); Image(systemName: "forward.fill")
                }
                .padding(.horizontal, 20).foregroundStyle(.secondary)
                Capsule().fill(position == 0 ? Color.white.opacity(0.85) : UI.accent)
                    .frame(width: 80, height: UI.tap - 8)
                    .overlay(Text(label).font(.headline.weight(.bold)).foregroundStyle(position == 0 ? .black : .white))
                    .offset(x: offset)
                    .gesture(DragGesture()
                        .onChanged { v in
                            if !grabbed { grabbed = true; m.shuttleGrab() }
                            offset = min(half, max(-half, v.translation.width))
                            let p = Int((offset / half * CGFloat(steps)).rounded(.towardZero))
                            let k = offset == 0 ? 0 : (p == 0 ? (offset > 0 ? 1 : -1) : p)
                            if k != position { position = k; m.shuttle(position: k); buzz(m) }
                        }
                        .onEnded { _ in
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { offset = 0 }
                            position = 0; grabbed = false
                            m.shuttleRelease()   // back to the speed and direction it had before the shuttle
                        })
            }
        }
        .frame(height: UI.tap)
    }

    private var label: String {
        guard position != 0, !m.shuttleSteps.isEmpty else { return "‖" }
        let s = m.shuttleSteps[min(abs(position), m.shuttleSteps.count) - 1]
        return (position < 0 ? "◀ " : "") + "\(s)×" + (position > 0 ? " ▶" : "")
    }
}

// MARK: - Settings

struct SettingsSheet: View {
    @EnvironmentObject var m: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var newIP = ""
    @State private var stepsText = ""
    @State private var entry: Entry?
    @State private var partitions = 1
    @State private var confirmPartitions = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(m.cameraIPs, id: \.self) { ip in
                        HStack {
                            Text(ip).monospacedDigit()
                            Spacer()
                            if ip == m.host && m.connected { Text("connected").foregroundStyle(.green) }
                        }
                    }
                    .onDelete { m.cameraIPs.remove(atOffsets: $0) }
                    HStack {
                        TextField("Add camera IP", text: $newIP)
                            .keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("Add") {
                            let ip = newIP.trimmingCharacters(in: .whitespaces)
                            if !ip.isEmpty, !m.cameraIPs.contains(ip) { m.cameraIPs.append(ip) }
                            newIP = ""
                        }
                    }
                    .buttonStyle(.borderless)
                    HStack {
                        Button(m.connected ? "Reconnect" : "Connect") { m.connect(); dismiss() }
                        Spacer()
                        Button("Demo camera") { m.connect(demo: true); dismiss() }
                        if m.connected { Spacer(); Button("Disconnect", role: .destructive) { m.disconnect() } }
                    }
                    .buttonStyle(.borderless)   // several buttons in one form row: each taps on its own
                    Text(m.status).font(.footnote).foregroundStyle(.secondary)
                } header: { Text("Cameras") } footer: {
                    Text("The last camera is tried first, then this list in order. Tap the camera name on the main screen to switch.")
                }

                Section {
                    TextField("http://<mac>.local:8989/<token>", text: $m.macURL)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Label(m.macURL.isEmpty ? "Not linked" : m.macOnline ? "Sharing ranges with the Mac" : "Mac not reachable",
                          systemImage: m.macOnline ? "link" : "link.badge.plus")
                        .foregroundStyle(m.macOnline ? .green : .secondary)
                } header: { Text("Mac") } footer: {
                    Text("Paste the remote address Phantom Control shows on the Mac. Ranges, take names and the production area are shared with it.")
                }

                Section {
                    Toggle("Switch to playback after trigger", isOn: $m.autoPlayback)
                    Picker("Playback rate = SDI video", selection: Binding(get: { m.videoSystem ?? -1 }, set: { m.setVideoSystem($0) })) {
                        if m.videoSystem == nil { Text(String(format: "%g fps", m.playbackFPS)).tag(-1) }
                        ForEach(m.videoSystemOptions, id: \.code) { Text($0.label).tag($0.code) }
                    }
                    .disabled(!m.connected)
                    LabeledContent("Jump size", value: String(format: "%g s (%d fr)", m.jumpSeconds,
                                                              Int((m.jumpSeconds * m.playbackFPS).rounded())))
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { m.jumpSeconds = 1; buzz(m) }
                        .onTapGesture { entry = .jump }
                        .keypad(.jump, $entry, hint: String(format: "%g", m.jumpSeconds)) { m.apply(.jump, $0) }
                    HStack {
                        Text("Shuttle speeds")
                            .onTapGesture(count: 2) { m.shuttleSteps = [1, 2, 4, 8, 16, 32]; stepsText = "1 2 4 8 16 32"; buzz(m) }
                        TextField("1 2 4 8 16 32", text: $stepsText)
                            .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                            .onSubmit(applySteps)
                    }
                } header: { Text("Playback") } footer: {
                    Text("The playback rate is the camera's SDI video system: picking one sets the camera's output, and its rate times jumps and durations. Tap the jump size to type it. Double-tap a value for its default.")
                }

                if m.connected {
                    Section {
                        Stepper(value: $partitions, in: 1...32) { LabeledContent("Partitions", value: "\(partitions)") }
                        Button("Split RAM into \(partitions) partition\(partitions == 1 ? "" : "s")…", role: .destructive) {
                            confirmPartitions = true
                        }
                        .disabled(partitions == m.cines.count)
                    } header: { Text("RAM partitions") } footer: {
                        Text("Now \(m.cines.count). Each partition holds one take, so several takes can wait in RAM. Changing the count erases RAM, then RAM 1 records.")
                    }

                    ProdAreaSection()

                    Section {
                        let shown = PadModel.videoControls.filter { m.adj[$0.key] != nil && !PadModel.whiteBalanceKeys.contains($0.key) }
                        if shown.isEmpty { Text("The camera reports no video settings").foregroundStyle(.secondary) }
                        ForEach(shown, id: \.key) { c in VideoRow(c: c) }
                    } header: { Text("Video (SDI picture)") } footer: {
                        Text("These change the camera's SDI output only, not the raw recording. White balance is on the main screen. Double-tap a value for its default.")
                    }
                }

                Section("This iPad") {
                    Toggle("Vibration", isOn: $m.haptics)
                    Toggle("Keep the screen on", isOn: $m.keepAwake)
                }

                Section("Log") {
                    ForEach(Array(m.log.suffix(30).reversed().enumerated()), id: \.offset) { _, l in
                        Text(l).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { applySteps(); dismiss() } }
            .confirmationDialog("Split RAM into \(partitions)? Every clip in RAM is erased.", isPresented: $confirmPartitions,
                                titleVisibility: .visible) {
                Button("Erase and split", role: .destructive) { m.setPartitions(partitions) }
            }
            .onAppear {
                partitions = max(1, m.cines.count)
                stepsText = m.shuttleSteps.map(String.init).joined(separator: " ")
                if m.connected { m.readVideoSettings(); m.readProdArea() }
            }
        }
        .preferredColorScheme(.dark)
    }

    /// Shuttle speeds: whole numbers from 1× to 32×, slowest first.
    private func applySteps() {
        let v = stepsText.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.map { min(32, max(1, $0)) }
        let steps = Array(Set(v)).sorted()
        if !steps.isEmpty { m.shuttleSteps = steps }
        stepsText = m.shuttleSteps.map(String.init).joined(separator: " ")
    }
}

/// The one production area: on the camera's SDI and as the Mac's production-area guide. Pixels.
struct ProdAreaSection: View {
    @EnvironmentObject var m: PadModel
    @State private var entry: Entry?

    var body: some View {
        let a = m.prodArea
        Section {
            preview
            Toggle("Show the area", isOn: Binding(get: { a.on }, set: { on in var b = a; b.on = on; m.setProdArea(b) }))
            HStack {
                Button("16:9") { m.fitProdArea(16.0 / 9); buzz(m) }
                Spacer()
                Button("9:16") { m.fitProdArea(9.0 / 16); buzz(m) }
                Spacer()
                Button("Custom ratio…") { entry = .ratio }
                    .keypad(.ratio, $entry, hint: ratio(a)) { t in if let r = PadModel.parseRatio(t) { m.fitProdArea(r) } }
                Spacer()
                Button("Full frame") { var b = a; b.w = m.resW; b.h = m.resH; b.x = 0; b.y = 0; m.setProdArea(b) }
            }
            .buttonStyle(.borderless)
            value("Width", a.w, .paW) { var b = a; b.w = $0; m.setProdArea(b) }
            value("Height", a.h, .paH) { var b = a; b.h = $0; m.setProdArea(b) }
            value("Left / right", a.x, .paX) { var b = a; b.x = $0; m.setProdArea(b) }
            value("Up / down", a.y, .paY) { var b = a; b.y = $0; m.setProdArea(b) }
        } header: { Text("Production area · \(a.w) × \(a.h) px · \(ratio(a))") } footer: {
            Text((m.prodAreaOK ? "Drawn on the camera's SDI out and on the Mac picture." : "This camera reports no production area: drawn on the Mac picture only.") + " 16:9 and 9:16 take the largest centred box in the current resolution; it refits when the resolution changes. Tap a value to type pixels, double-tap for its default.")
        }
    }

    private func ratio(_ a: PadModel.ProdArea) -> String { String(format: "%.2f:1", Double(a.w) / Double(max(1, a.h))) }

    private func value(_ label: String, _ v: Int, _ e: Entry, set: @escaping (Int) -> Void) -> some View {
        LabeledContent(label, value: "\(v) px")
            .monospacedDigit()
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                set(e == .paW ? m.resW : e == .paH ? m.resH : 0); buzz(m)
            }
            .onTapGesture { entry = e }
            .keypad(e, $entry, hint: "\(v)", minus: e == .paX || e == .paY) { t in
                if let n = number(t) { set(Int(n.rounded())) }
            }
    }

    /// The recorded picture with the area where the camera and the Mac draw it.
    private var preview: some View {
        let a = m.prodArea, fw = Double(max(1, m.resW)), fh = Double(max(1, m.resH))
        return GeometryReader { g in
            let W = g.size.width, H = g.size.height
            ZStack {
                Rectangle().fill(Color(white: 0.12))
                Rectangle().stroke(a.on ? .white : .gray, style: StrokeStyle(lineWidth: 2, dash: a.on ? [] : [6]))
                    .frame(width: W * Double(a.w) / fw, height: H * Double(a.h) / fh)
                    .offset(x: W * Double(a.x) / fw, y: H * Double(a.y) / fh)
            }
            .clipped()
        }
        .aspectRatio(max(0.3, fw / fh), contentMode: .fit)
        .frame(maxHeight: 200)
        .frame(maxWidth: .infinity)
    }
}
