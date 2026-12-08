import SwiftUI
import AVFoundation
import PhantomCore
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins
import ImageIO

/// Clean, control-less AVPlayer surface (for the Video Out monitor's proxy feed).
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.frame = v.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        v.layer = layer
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        (v.layer as? AVPlayerLayer)?.player = player
    }
}

/// Heads-up reference overlay for offline clip playback — frame/position + the
/// clip's recorded metadata (res, fps, shutter, exposure, recorded time).
struct ClipHeadsUp: View {
    @EnvironmentObject var model: CameraModel
    var body: some View {
        if let c = model.offlineClip {
            let d = c.lookup
            let total = Int(d["Frames"] ?? "") ?? 0
            let frame = model.isPlayingProxy ? model.proxyFrame : (model.offlinePlayer?.frameIndex ?? 0)
            let line2 = [d["Resolution"], d["FrameRate"], d["ShutterAngle"]].compactMap { $0 }.joined(separator: "  ·  ")
            let line3 = [d["Exposure"].map { "exp \($0)" }, d["RecordedTime"]].compactMap { $0 }.joined(separator: "  ·  ")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.isPlayingProxy ? "PROXY" : "RAW")
                        .font(.caption2.bold())
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(model.isPlayingProxy ? Color.cyan.opacity(0.85) : Color.orange.opacity(0.85))
                        .foregroundStyle(.black).clipShape(Capsule())
                    Text(c.name).font(.caption.bold()).lineLimit(1)
                }
                Text("frame \(frame)\(total > 0 ? " / \(total)" : "")")
                    .font(.caption.monospaced())
                if !line2.isEmpty { Text(line2).font(.caption2.monospaced()).foregroundStyle(.secondary) }
                if !line3.isEmpty { Text(line3).font(.caption2.monospaced()).foregroundStyle(.secondary) }
            }
            .padding(8)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(.white)
        }
    }
}

/// App version, read from the bundle Info.plist (set by build_app.sh from the
/// VERSION file + auto-incrementing build number). Shown so a beta tester can
/// tell you exactly which build they're on: "0.3.0 (build 42)".
enum AppInfo {
    static var shortVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
    }
    static var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
    }
    static var versionString: String { "v\(shortVersion) (build \(build))" }
}

/// Renders a string as a crisp QR-code NSImage (for the phone-remote URL).
func makeQRImage(_ string: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(string.utf8)
    filter.correctionLevel = "M"
    guard let ci = filter.outputImage else { return nil }
    let scaled = ci.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    let rep = NSCIImageRep(ciImage: scaled)
    let img = NSImage(size: rep.size)
    img.addRepresentation(rep)
    return img
}

/// SmallHD-style tool bar — every tool is a consistent "pill": click to toggle,
/// and tools with options have a chevron that drops a settings popover.
struct MonitorBar: View {
    let model: CameraModel          // not observed: the bar stays cheap
    @ObservedObject var monitor: SDIProcessor
    @Binding var showGrid: Bool
    @Binding var gridColumns: Int
    @Binding var gridRows: Int
    @Binding var gridCrosshair: Bool
    @Binding var guidesVisible: Bool
    @Binding var showOverlayPanel: Bool
    let overlayOn: Bool
    let punchOn: Bool
    let togglePunch: () -> Void
    let toggleOverlay: () -> Void
    let openFrameGuides: () -> Void
    let openOverlayWindow: () -> Void
    let onPeakingChange: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ToolPill("False Color", icon: "paintpalette", isOn: $monitor.tools.falseColor,
                     help: "False-colour exposure map", key: "F") {
                pillPanel(width: 280) {
                    panelHeader("False Color", $monitor.tools.falseColor)
                    Picker("Scale", selection: $monitor.tools.falseColorMode) {
                        ForEach(SDIProcessor.falseColorModes, id: \.id) { Text($0.name).tag($0.id) }
                    }.pickerStyle(.segmented)
                    Toggle("Show legend", isOn: $monitor.tools.showLegend)
                }
            }
            ToolPill("Focus", icon: "viewfinder", isOn: $monitor.tools.peaking,
                     help: "Focus peaking: highlights in-focus edges", key: "E") {
                pillPanel(width: 280) {
                    panelHeader("Focus Peaking", $monitor.tools.peaking)
                    sliderRow("Sensitivity", low: "Less", high: "More",
                              value: Binding(get: { (0.5 - monitor.tools.peakingThreshold) / 0.35 },
                                             set: { monitor.tools.peakingThreshold = 0.5 - $0 * 0.35 }))
                    swatches("Colour", options: ["red", "yellow", "green", "blue"],
                             selected: monitor.tools.peakingColor) { monitor.tools.peakingColor = $0 }
                }
            }
            ToolPill("Zebra", icon: "line.diagonal", isOn: $monitor.tools.zebra,
                     help: "Zebra stripes over bright highlights", key: "Z") {
                pillPanel(width: 260) {
                    panelHeader("Zebra", $monitor.tools.zebra)
                    percentRow("Level", value: $monitor.tools.zebraLevel, range: 0.5...1.0)
                }
            }
            ToolPill("Scopes", icon: "waveform.path.ecg",
                     isActive: monitor.showHistogram || monitor.showWaveform || monitor.showVectorscope,
                     help: "Scopes: click shows or hides them; right-click picks which", key: "W",
                     leftAction: {
                         if monitor.showHistogram || monitor.showWaveform || monitor.showVectorscope {
                             monitor.showHistogram = false; monitor.showWaveform = false; monitor.showVectorscope = false
                         } else { monitor.showWaveform = true }
                     }) { scopePanel }
            Divider().frame(height: 22)
            ToolPill("Grid", icon: "grid", isOn: $showGrid, help: "Composition grid", key: "G") { gridPanel }
            ToolPill("Mac Guides", icon: "aspectratio", isOn: $guidesVisible,
                     help: "Frame guides on this screen only", key: "A") {
                FrameGuidesView(onPopOut: { openFrameGuides() })
                    .environmentObject(model).frame(width: 470, height: 460)
            }
            Divider().frame(height: 22)
            ToolPill(overlayOn ? "Overlay on" : "Overlay", icon: "square.stack.3d.up", isActive: overlayOn,
                     help: "Onion-skin reference image", key: "B", leftAction: toggleOverlay) {
                OverlayPanel(onPopOut: { showOverlayPanel = false; openOverlayWindow() })
                    .environmentObject(model)
            }
            Button(action: togglePunch) { Label("Punch-in", systemImage: "plus.magnifyingglass") }
                .buttonStyle(PillButtonStyle(active: punchOn))
                .help("Magnify 2× for focus; pinch to zoom, drag to pan")
            Spacer(minLength: 0)
            // What the camera puts on its SDI out, together at the right.
            FramelinePill(model: model)
            Toggle(isOn: Binding(get: { model.cameraOSD }, set: { _ in model.toggleOSD() })) {
                Label("Camera OSD", systemImage: model.cameraOSD ? "captions.bubble.fill" : "captions.bubble")
            }
            .toggleStyle(.button)
            .buttonStyle(PillButtonStyle(active: model.cameraOSD))
            .disabled(!model.connected)
            .help("The camera's on-screen display on the SDI out")
        }
        .font(.body)
        .padding(.horizontal, 10)
        .frame(height: 44)
        .onChange(of: monitor.tools.peaking) { _, on in onPeakingChange(on) }
    }

    private var scopePanel: some View {
        pillPanel(width: 260) {
            Text("Scopes").font(.headline)
            Toggle("Histogram  [H]", isOn: $monitor.showHistogram)
            Toggle("Waveform  [W]", isOn: $monitor.showWaveform)
            Toggle("Vectorscope  [V]", isOn: $monitor.showVectorscope)
            Picker("Position", selection: $monitor.scopeCorner) {
                Image(systemName: "arrow.up.left").tag(0); Image(systemName: "arrow.up.right").tag(1)
                Image(systemName: "arrow.down.left").tag(2); Image(systemName: "arrow.down.right").tag(3)
            }.pickerStyle(.segmented)
            percentRow("Size", value: $monitor.scopeScale, range: 0.6...1.8)
        }
    }

    private var gridPanel: some View {
        pillPanel(width: 280) {
            panelHeader("Grid", $showGrid)
            Stepper("Columns: \(gridColumns)", value: $gridColumns, in: 1...12)
            Stepper("Rows: \(gridRows)", value: $gridRows, in: 1...12)
            Button("Thirds (3 × 3)") { gridColumns = 3; gridRows = 3 }
            Toggle("Centre crosshair", isOn: $gridCrosshair)
            Text("Colour and opacity: Settings › Display").foregroundStyle(.secondary)
        }
    }

    // MARK: Popover building blocks

    private func pillPanel<C: View>(width: CGFloat = 260, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .padding(16).frame(width: width)
    }

    private func panelHeader(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(title).font(.headline) }.toggleStyle(.switch)
    }

    private func sliderRow(_ label: String, low: String, high: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Slider(value: value, in: 0...1)
            HStack { Text(low); Spacer(); Text(high) }.foregroundStyle(.secondary)
        }
    }

    private func percentRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(value.wrappedValue * 100))%").monospacedDigit()
            }
            Slider(value: value, in: range)
        }
    }

    private func swatches(_ label: String, options: [String], selected: String, pick: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { name in
                    Button { pick(name) } label: {
                        Circle().fill(MonitorBar.namedColor(name)).frame(width: 22, height: 22)
                            .overlay(Circle().stroke(Color.accentColor, lineWidth: selected == name ? 2.5 : 0))
                    }
                    .buttonStyle(.plain).help(name.capitalized)
                }
            }
        }
    }

    static func namedColor(_ n: String) -> Color {
        switch n {
        case "red": return .red; case "yellow": return .yellow
        case "green": return .green; case "blue": return .blue
        default: return .white
        }
    }
}

/// The one SDI frameline: the camera draws it on its SDI out (shared with the iPad).
struct FramelinePill: View {
    @ObservedObject var model: CameraModel
    @State private var custom = ""
    var body: some View {
        let ratio = model.framelineRatio.map { String(format: "%.2f", $0) }
        ToolPill(ratio.map { "SDI Frameline \($0)" } ?? "SDI Frameline", icon: "rectangle.dashed",
                 isActive: model.prodArea.on,
                 help: "The frameline the camera draws on its SDI out (one at a time, shared with the iPad)", key: nil,
                 leftAction: {
                     if model.prodArea.w > 0 { var a = model.prodArea; a.on.toggle(); model.setFrameline(a) }
                     else { model.fitFrameline(2.39) }
                 }) {
            VStack(alignment: .leading, spacing: 10) {
                Text("SDI Frameline").font(.headline)
                HStack {
                    ForEach([("2.39", 2.39), ("1.85", 1.85), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16), ("4:3", 4.0 / 3)], id: \.0) { n, r in
                        Button(n) { model.fitFrameline(r) }
                    }
                }
                HStack {
                    TextField("Custom ratio, e.g. 2.0 or 4:5", text: $custom)
                        .onSubmit { if let r = Self.parse(custom) { model.fitFrameline(r) } }
                    Button("Set") { if let r = Self.parse(custom) { model.fitFrameline(r) } }.disabled(Self.parse(custom) == nil)
                }
                Button("Off") { var a = model.prodArea; a.on = false; model.setFrameline(a) }.disabled(!model.prodArea.on)
                Text("Position: Settings › Display").foregroundStyle(.secondary)
            }
            .padding(16).frame(width: 320)
            .disabled(!model.connected)
        }
    }
    static func parse(_ t: String) -> Double? {
        let parts = t.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 2, parts[1] > 0 { return parts[0] / parts[1] }
        if parts.count == 1, parts[0] > 0.2, parts[0] < 5 { return parts[0] }
        return nil
    }
}

/// A monitor-bar pill. The whole padded area is clickable (no dead space):
///   • left-click toggles the tool on/off
///   • right-click drops the settings popover (for tools that have options)
/// Active tools fill with the accent colour for at-a-glance state.
struct ToolPill<Settings: View>: View {
    let title: String
    let icon: String
    let isActive: Bool
    let help: String?
    let key: String?
    let leftAction: () -> Void
    let settings: () -> Settings
    @State private var showSettings = false
    private var hasSettings: Bool { Settings.self != EmptyView.self }

    /// Hover tooltip: description, the keyboard shortcut, and a right-click hint.
    private var tooltip: String {
        var s = help ?? title
        if let key { s += "  [\(key)]" }
        if hasSettings { s += " · right-click for options" }
        return s
    }

    var body: some View {
        Button(action: leftAction) { Label(title, systemImage: icon).lineLimit(1) }
            .buttonStyle(PillButtonStyle(active: isActive))
            .overlay { if hasSettings { RightClickCatcher { showSettings = true } } }
            .modifier(MenuHintIf(on: hasSettings))
            .popover(isPresented: $showSettings, arrowEdge: .bottom) { settings() }
            .help(tooltip)
            .fixedSize()
    }
}

extension ToolPill {
    /// Toggle pill (left-click) with a right-click settings popover.
    init(_ title: String, icon: String, isOn: Binding<Bool>, help: String? = nil, key: String? = nil,
         @ViewBuilder settings: @escaping () -> Settings) {
        self.title = title; self.icon = icon; self.isActive = isOn.wrappedValue
        self.help = help; self.key = key
        self.leftAction = { isOn.wrappedValue.toggle() }; self.settings = settings
    }
    /// Custom left-click action with a right-click settings popover (e.g. LUT).
    init(_ title: String, icon: String, isActive: Bool, help: String? = nil, key: String? = nil,
         leftAction: @escaping () -> Void, @ViewBuilder settings: @escaping () -> Settings) {
        self.title = title; self.icon = icon; self.isActive = isActive
        self.help = help; self.key = key
        self.leftAction = leftAction; self.settings = settings
    }
}

extension ToolPill where Settings == EmptyView {
    /// Plain toggle pill — left-click flips the bound flag, no options menu.
    init(_ title: String, icon: String, isOn: Binding<Bool>, help: String? = nil, key: String? = nil) {
        self.title = title; self.icon = icon; self.isActive = isOn.wrappedValue
        self.help = help; self.key = key
        self.leftAction = { isOn.wrappedValue.toggle() }; self.settings = { EmptyView() }
    }
}

/// Invisible overlay that catches right-clicks (and passes left-clicks through to
/// the button below) so a pill can left-click-toggle yet right-click-configure.
struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> NSView { V(action) }
    func updateNSView(_ v: NSView, context: Context) { (v as? V)?.action = action }
    final class V: NSView {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func rightMouseDown(with event: NSEvent) { action() }
        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .rightMouseDown, .rightMouseUp, .rightMouseDragged: return self
            default: return nil   // left-clicks fall through to the button
            }
        }
    }
}

/// Marks a control that has a right-click menu: a small dot in its top-right corner,
/// and a long left-press (≥0.5 s, without dragging) opens the same menu.
extension View {
    func menuHint(dot: Bool = true) -> some View {
        overlay(alignment: .topTrailing) {
            if dot { Circle().fill(Color.white.opacity(0.75)).frame(width: 5, height: 5).padding(3).allowsHitTesting(false) }
        }
        .overlay { LongPressRightClick() }
    }
}

/// Never takes hits itself: a local event monitor watches left presses inside its
/// bounds. A long one cancels the click (its mouse-up is moved off-screen so the
/// button sees a release outside) and replays it as a right-click, which reaches
/// either a .contextMenu or a RightClickCatcher.
struct MenuHintIf: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View { if on { content.menuHint() } else { content } }
}

struct LongPressRightClick: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ v: NSView, context: Context) {}
    final class V: NSView {
        private var monitor: Any?
        private var downAt: (time: TimeInterval, loc: NSPoint)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
                self?.handle(e) ?? e
            }
        }
        private func inside(_ e: NSEvent) -> Bool {
            e.window === window && bounds.contains(convert(e.locationInWindow, from: nil))
        }
        private func handle(_ e: NSEvent) -> NSEvent {
            switch e.type {
            case .leftMouseDown:
                downAt = inside(e) && e.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty
                    ? (e.timestamp, e.locationInWindow) : nil
            case .leftMouseDragged:
                if let d = downAt, hypot(e.locationInWindow.x - d.loc.x, e.locationInWindow.y - d.loc.y) > 4 { downAt = nil }
            case .leftMouseUp:
                guard let d = downAt, e.timestamp - d.time >= 0.5, inside(e) else { downAt = nil; return e }
                downAt = nil
                let wn = e.windowNumber
                DispatchQueue.main.async {
                    if let r = NSEvent.mouseEvent(with: .rightMouseDown, location: d.loc, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: wn,
                                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        NSApp.sendEvent(r)
                    }
                }
                return NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                                          modifierFlags: e.modifierFlags, timestamp: e.timestamp, windowNumber: wn,
                                          context: nil, eventNumber: e.eventNumber, clickCount: e.clickCount,
                                          pressure: 0) ?? e
            default: break
            }
            return e
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// The shared pill look. Because the padding lives *inside* the button style, the
/// entire rounded area is the hit target (the fix for the old dead-space pills).
struct PillButtonStyle: ButtonStyle {
    var active: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(active ? Color.accentColor
                             : Color.white.opacity(configuration.isPressed ? 0.18 : 0.08)))
            .foregroundStyle(active ? Color.white : Color.primary)
            .contentShape(Rectangle())
    }
}

/// A thin draggable divider that resizes an adjacent panel (on its trailing /
/// bottom side) and writes the new size back through the binding.
private struct ResizeHandle: View {
    @Binding var size: Double
    let range: ClosedRange<Double>
    let vertical: Bool        // true: vertical bar resizing width; false: horizontal bar resizing height
    @State private var start: Double?
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        ZStack {
            theme.chrome(0.20)
            // .primary follows the colour scheme, so the grip stays visible at
            // every brightness — a fixed white line vanishes once the handle
            // inverts in Light.
            Rectangle().fill(Color.primary.opacity(0.25))
                .frame(width: vertical ? 1 : 30, height: vertical ? 30 : 1)
        }
        .frame(width: vertical ? 7 : nil, height: vertical ? nil : 7)
        .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil)
        .contentShape(Rectangle())
        // Resize cursor via a balanced tracking area (NOT NSCursor.push/pop,
        // which leaks an unbalanced global cursor stack and wedges system UI).
        .background(ResizeCursor(cursor: vertical ? .resizeLeftRight : .resizeUpDown))
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { v in
                    if start == nil { start = size }
                    let d = vertical ? v.translation.width : v.translation.height
                    size = min(max((start ?? size) - d, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in start = nil; NSCursor.arrow.set() }   // never leave the resize cursor set
        )
    }
}

/// Shows a cursor over its area using an AppKit tracking area — the system
/// balances it automatically, unlike NSCursor.push()/pop() which can leak an
/// unbalanced global cursor stack and freeze system overlays (Spotlight/Dock).
private struct ResizeCursor: NSViewRepresentable {
    let cursor: NSCursor
    func makeNSView(context: Context) -> NSView { Tracking(cursor: cursor) }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? Tracking)?.cursor = cursor }
    final class Tracking: NSView {
        var cursor: NSCursor
        private var area: NSTrackingArea?
        init(cursor: NSCursor) {
            self.cursor = cursor; super.init(frame: .zero)
            // If focus leaves while a resize cursor is showing (e.g. ⌘Space for
            // Spotlight, or the pointer slips off the bottom screen edge mid-drag),
            // restore the arrow so a custom cursor can't get wedged system-wide.
            NotificationCenter.default.addObserver(self, selector: #selector(restore),
                name: NSApplication.willResignActiveNotification, object: nil)
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit { NotificationCenter.default.removeObserver(self); NSCursor.arrow.set() }
        @objc private func restore() { NSCursor.arrow.set() }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let a = area { removeTrackingArea(a) }
            let a = NSTrackingArea(rect: .zero,
                                   options: [.activeInKeyWindow, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited],
                                   owner: self)
            addTrackingArea(a); area = a
        }
        override func cursorUpdate(with event: NSEvent) { cursor.set() }
        override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
    }
}

/// Grid + frame-guide overlay, drawn on the PICTURE (the aspect-fit image rect),
/// not the letterbox. Shared by the main viewer and the external SDI window.
struct MonitorOverlay: View {
    @ObservedObject var model: CameraModel
    var macGuides = true    // false: only the SDI frameline (Video Out with overlays off)
    var body: some View {
        GeometryReader { geo in
            let rect = Self.fitted(aspect: model.monitor.imageAspect, in: geo.size)
            ZStack(alignment: .topLeading) {
                if macGuides && model.guidesVisible {
                    ForEach(model.frameGuideList) { guide in
                        if guide.enabled {
                            let g = Self.guideRect(guide: guide, in: rect)
                            if guide.dimOutside > 0.01 {
                                Path { p in p.addRect(rect); p.addRect(g) }
                                    .fill(Color.black.opacity(guide.dimOutside), style: FillStyle(eoFill: true))
                            }
                            Path { $0.addRect(g) }.stroke(guide.color.opacity(guide.lineOpacity), lineWidth: 2)
                        }
                    }
                }
                if let u = model.prodAreaUnit {
                    let g = CGRect(x: rect.minX + u.minX * rect.width, y: rect.minY + u.minY * rect.height,
                                   width: u.width * rect.width, height: u.height * rect.height)
                    Path { $0.addRect(g) }.stroke(Color.yellow, lineWidth: 2)
                    Text("SDI frameline").font(.body).foregroundStyle(.yellow)
                        .padding(.horizontal, 4).background(.black.opacity(0.5))
                        .offset(x: g.minX + 4, y: g.minY + 4)
                }
                if macGuides && model.showGrid {
                    Path { p in
                        let cols = max(model.gridColumns, 1), rows = max(model.gridRows, 1)
                        for i in stride(from: 1, to: cols, by: 1) {
                            let fx = rect.minX + rect.width * CGFloat(i) / CGFloat(cols)
                            p.move(to: CGPoint(x: fx, y: rect.minY)); p.addLine(to: CGPoint(x: fx, y: rect.maxY))
                        }
                        for i in stride(from: 1, to: rows, by: 1) {
                            let fy = rect.minY + rect.height * CGFloat(i) / CGFloat(rows)
                            p.move(to: CGPoint(x: rect.minX, y: fy)); p.addLine(to: CGPoint(x: rect.maxX, y: fy))
                        }
                        if model.gridCrosshair {
                            p.move(to: CGPoint(x: rect.midX - 16, y: rect.midY)); p.addLine(to: CGPoint(x: rect.midX + 16, y: rect.midY))
                            p.move(to: CGPoint(x: rect.midX, y: rect.midY - 16)); p.addLine(to: CGPoint(x: rect.midX, y: rect.midY + 16))
                        }
                    }
                    .stroke(model.gridColor.opacity(model.gridOpacity), lineWidth: 1)
                }
            }
        }
        .allowsHitTesting(false)
    }

    static func fitted(aspect: CGFloat, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        var w = size.width, h = size.height
        if aspect > size.width / size.height { h = w / aspect } else { w = h * aspect }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
    static func guideRect(guide: FrameGuide, in rect: CGRect) -> CGRect {
        guard rect.height > 0 else { return rect }
        let ratio = CGFloat(guide.ratio)
        var w = rect.width, h = rect.height
        if ratio > rect.width / rect.height { h = w / ratio } else { w = h * ratio }
        w *= CGFloat(guide.scale); h *= CGFloat(guide.scale)
        let cx = rect.midX + CGFloat(guide.offsetX) * rect.width
        let cy = rect.midY + CGFloat(guide.offsetY) * rect.height
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }
}

/// Clean, full-screen-able mirror of the processed SDI feed for an external
/// monitor (HDMI out) — image-flip / false-color / peaking are already baked
/// into the processed image; grid + frame guides are layered on top.
struct SDIOutputView: View {
    @EnvironmentObject var model: CameraModel
    @State private var window: NSWindow?
    @State private var floating = false
    @State private var pendingFull = false
    @State private var placed = false
    @ObservedObject private var theme = AppTheme.shared
    var body: some View {
        ZStack {
            theme.viewerBackdrop(0.0)
            if let p = model.proxyPlayer {
                // Smooth, color-baked SDI proxy of an offloaded clip.
                PlayerLayerView(player: p)
            } else if let off = model.offlineImage {
                // Raw .cine fallback (no proxy available).
                Image(decorative: off, scale: 1.0).resizable().aspectRatio(contentMode: .fit)
            } else if let img = model.monitor.processedImage {
                Image(decorative: img, scale: 1.0).resizable().aspectRatio(contentMode: .fit)
            } else if let img = model.viewerImage {
                Image(decorative: img, scale: 1.0).resizable().aspectRatio(contentMode: .fit)
            } else {
                Text("No video signal — start the SDI viewer in Phantom Control")
                    .foregroundStyle(.secondary)
            }
            if model.isPlayingOffline {
                VStack {
                    HStack(alignment: .top) {
                        ClipHeadsUp()
                        Spacer()
                    }
                    Spacer()
                }
                .padding(12)
            }
            if model.videoOutOverlays, model.overlayEnabled, let ov = model.overlayImage {
                Image(decorative: ov, scale: 1.0)
                    .resizable().aspectRatio(contentMode: .fit)
                    .opacity(model.effectiveOverlayOpacity)
            }
            // The SDI frameline always shows, like on the camera's SDI; Mac guides only with overlays on.
            MonitorOverlay(model: model, macGuides: model.videoOutOverlays)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.viewerBackdrop(0.0))
        // Separate Window (id "video-output") — needs its own scheme, and its
        // overlays/badges must render against the theme, not a stale dark one.
        .themed()
        .ignoresSafeArea()
        .background(WindowAccessor { w in
            window = w
            w?.collectionBehavior.insert(.fullScreenPrimary)   // allow true full screen
            w?.isMovableByWindowBackground = true              // drag anywhere (no title bar)
            placeOnExternalDisplay(w)                          // pop to 2nd display + fullscreen
            applyPendingFull()                                 // a just-opened window can now fill
        })
        // The Video Out menu's "Full Screen on 2nd display" bumps this tick.
        .onChange(of: model.videoOutFullScreenTick) { _, _ in
            pendingFull = true
            applyPendingFull()
        }
        // Double-click → fills the whole display (menu bar hidden) for a clean
        // client/second-monitor feed. Double-click or Esc to exit.
        .onTapGesture(count: 2) { window?.toggleFullScreen(nil) }
        .menuHint(dot: false)
        .contextMenu {
            let full = window?.styleMask.contains(.fullScreen) == true
            Button(full ? "Exit Full Screen" : "Full Screen (fill display)") {
                window?.toggleFullScreen(nil)
            }
            Button(floating ? "✓ Always on Top" : "Always on Top") {
                floating.toggle()
                window?.level = floating ? .floating : .normal
            }
            Button(model.videoOutOverlays ? "Hide Overlays (clean feed)" : "Show Overlays") {
                model.videoOutOverlays.toggle()
            }
        }
    }

    /// Fills the display if a full-screen request is pending and the window is
    /// ready. Retried from both the window callback and the tick observer so a
    /// just-opened window still goes full screen.
    private func applyPendingFull() {
        guard pendingFull, let w = window else { return }
        if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        pendingFull = false
    }

    /// On open, move the Video Out window onto the external display (if one is
    /// connected) and fill it — the client monitor is almost always the 2nd
    /// screen. Runs once. With no external display it leaves the window alone.
    private func placeOnExternalDisplay(_ w: NSWindow?) {
        guard let w, !placed else { return }
        placed = true
        guard let ext = NSScreen.screens.first(where: { $0 != NSScreen.main }) else { return }
        w.setFrame(ext.frame, display: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        }
    }
}

/// Grabs the hosting NSWindow so SwiftUI can drive AppKit window behaviour
/// (e.g. toggling true full screen).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { onWindow(v.window) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(nsView.window) }
    }
}

/// The "set it and forget it" frame-guide editor — a closeable window with a
/// configurable row per guide (ratio, scale, position, color, line, dim).
struct FrameGuidesView: View {
    @EnvironmentObject var model: CameraModel
    @ObservedObject private var theme = AppTheme.shared
    var onPopOut: (() -> Void)? = nil   // when shown in a popover, lets you detach to a window
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Frame Guides").font(.headline)
                Spacer()
                if let onPopOut {
                    Button { onPopOut() } label: { Image(systemName: "macwindow.and.cursorarrow") }
                        .buttonStyle(.borderless)
                        .help("Open in a separate window")
                }
                Button { model.frameGuideList.append(FrameGuide()) } label: {
                    Label("Add Guide", systemImage: "plus")
                }
            }
            .padding()
            Divider()
            if model.frameGuideList.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "aspectratio").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("No frame guides yet").foregroundStyle(.secondary)
                    Button("Add a guide") { model.frameGuideList.append(FrameGuide()) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach($model.frameGuideList) { $guide in
                            GuideRowView(guide: $guide,
                                         srcW: model.resWidth, srcH: model.resHeight,
                                         onDelete: {
                                let gid = guide.id
                                model.frameGuideList.removeAll { $0.id == gid }
                            })
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(minWidth: 470, minHeight: 360, maxHeight: .infinity, alignment: .top)
        .background(theme.chrome(0.12))
        .themed()
    }
}

struct GuideRowView: View {
    @Binding var guide: FrameGuide
    let srcW: Int
    let srcH: Int
    let onDelete: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Button { guide.enabled.toggle() } label: {
                    Image(systemName: guide.enabled ? "eye" : "eye.slash")
                        .foregroundStyle(guide.enabled ? Color.primary : .secondary)
                }
                .buttonStyle(.borderless)
                .help(guide.enabled ? "Hide this guide" : "Show this guide")
                Picker("", selection: $guide.ratioName) {
                    ForEach(CameraModel.frameGuidePresets, id: \.name) { Text($0.name).tag($0.name) }
                }
                .labelsHidden().fixedSize()
                if guide.ratioName == "Custom" {
                    TextField("ratio", value: $guide.customRatio,
                              format: .number.precision(.fractionLength(2))).frame(width: 56)
                    Text(": 1").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $guide.colorName) {
                    ForEach(CameraModel.gridColors, id: \.0) { name, _ in Text(name.capitalized).tag(name) }
                }
                .labelsHidden().fixedSize()
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
            }
            // Scale row shows the resulting crop RESOLUTION (px) at the source frame.
            HStack {
                Text("Scale").frame(width: 56, alignment: .leading).foregroundStyle(.secondary).font(.caption)
                Slider(value: $guide.scale, in: 0.2...1.0)
                let c = guide.cropResolution(srcW: srcW, srcH: srcH)
                Text("\(c.w)×\(c.h)").font(.caption.monospaced()).frame(width: 92, alignment: .trailing)
            }
            sliderRow("Line", $guide.lineOpacity, 0...1.0)
            sliderRow("Dim out", $guide.dimOutside, 0...1.0)
            HStack {
                Text("Offset").frame(width: 56, alignment: .leading).foregroundStyle(.secondary).font(.caption)
                Text("X").font(.caption2)
                Slider(value: $guide.offsetX, in: -0.5...0.5)
                Text("Y").font(.caption2)
                Slider(value: $guide.offsetY, in: -0.5...0.5)
                Button("Center") { guide.offsetX = 0; guide.offsetY = 0 }.font(.caption)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
    private func sliderRow(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).frame(width: 56, alignment: .leading).foregroundStyle(.secondary).font(.caption)
            Slider(value: value, in: range)
            Text("\(Int(value.wrappedValue * 100))%").font(.caption.monospaced()).frame(width: 92, alignment: .trailing)
        }
    }
}

/// Scrolling thumbnail grid of saved screen grabs — newest first, the most
/// recent rows visible and the rest of the project folder a scroll away.
struct ScreenshotGallery: View {
    let urls: [URL]
    let selectedName: String
    let onPick: (URL) -> Void
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) {
                ForEach(urls, id: \.self) { url in
                    ScreenshotThumb(
                        url: url,
                        selected: url.deletingPathExtension().lastPathComponent == selectedName,
                        onTap: { onPick(url) }
                    )
                }
            }
            .padding(2)
        }
        .frame(maxHeight: 184)   // ~10 recent grabs reachable; older ones scroll
        .background(theme.viewerBackdrop(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// One gallery thumbnail. Loads a small downscaled image off the main thread
/// (the grabs are full 4K PNGs) and caches it for the view's lifetime.
struct ScreenshotThumb: View {
    let url: URL
    let selected: Bool
    let onTap: () -> Void
    @State private var thumb: NSImage?
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        Button(action: onTap) {
            ZStack {
                if let thumb {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                } else {
                    theme.viewerBackdrop(0.18)
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 54)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5)
                .stroke(selected ? Color.accentColor : Color.white.opacity(0.12),
                        lineWidth: selected ? 2.5 : 1))
        }
        .buttonStyle(.plain)
        .help(url.deletingPathExtension().lastPathComponent)
        .task(id: url) { thumb = await Self.thumbnail(url) }
    }

    static func thumbnail(_ url: URL) async -> NSImage? {
        await Task.detached(priority: .utility) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 240,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
    }
}

/// Onion-skin overlay controls (SmallHD-style): grab a reference frame, lay it
/// over the live image at adjustable opacity, and optionally blink between the
/// two to spot misalignment.
struct OverlayPanel: View {
    @EnvironmentObject var model: CameraModel
    var onPopOut: (() -> Void)? = nil   // detach to a window (also enables drag-and-drop)
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Image Overlay").font(.headline)
                Spacer()
                if let onPopOut {
                    Button { onPopOut() } label: { Image(systemName: "macwindow.and.cursorarrow") }
                        .buttonStyle(.borderless)
                        .help("Open in a separate window (drag-and-drop images here)")
                }
            }

            Button { model.grabScreenshot() } label: {
                Label("Grab Screenshot", systemImage: "camera").frame(maxWidth: .infinity)
            }
            // Thumbnail gallery (like the iPad app): newest grabs first, the
            // most recent ~10 visible, scroll for the rest of the project folder.
            let shots = model.screenshotURLs()
            if shots.isEmpty {
                Text("No screen grabs yet — tap Grab Screenshot")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScreenshotGallery(urls: shots, selectedName: model.overlayName) { url in
                    model.loadOverlay(url)
                }
            }

            if model.overlayImage != nil {
                Divider()
                Toggle(isOn: $model.overlayEnabled) {
                    Text(model.overlayName.isEmpty ? "Show overlay" : model.overlayName)
                        .lineLimit(1).truncationMode(.middle)
                }

                // Opacity (default 50%, SmallHD-style)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Opacity").foregroundStyle(.secondary).font(.caption)
                        Spacer()
                        Text("\(Int(model.overlayOpacity * 100))%").font(.caption.monospaced())
                    }
                    Slider(value: $model.overlayOpacity, in: 0...1)
                }
                .disabled(!model.overlayEnabled)

                // Blink: 0 = off … 10 = on/off ~2×/sec (matches SmallHD's scale)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Blink").foregroundStyle(.secondary).font(.caption)
                        Spacer()
                        Text(model.overlayBlinkSpeed == 0 ? "Off" : "Speed \(model.overlayBlinkSpeed)")
                            .font(.caption.monospaced())
                    }
                    Slider(value: Binding(get: { Double(model.overlayBlinkSpeed) },
                                          set: { model.overlayBlinkSpeed = Int($0.rounded()) }),
                           in: 0...10, step: 1)
                }
                .disabled(!model.overlayEnabled)

                Divider()
                HStack {
                    Button("Reveal Folder") { NSWorkspace.shared.open(model.screenshotsFolder()) }
                    Spacer()
                    Button("Clear", role: .destructive) { model.clearOverlay() }
                }
                .font(.callout)
            } else {
                Text("Grab a frame, load a saved grab, or drag an image in to start.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 320)
        .overlay(RoundedRectangle(cornerRadius: 8)
            .stroke(Color.accentColor, lineWidth: dropTargeted ? 2 : 0)
            .padding(2))
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            CameraModel.loadOverlayDrop(providers, into: model)
        }
    }
}

/// Contact-sheet browser of the project's downloaded clips, with metadata,
/// checksum status and a one-click DIT report (CSV + PDF).
struct ClipBrowserView: View {
    @EnvironmentObject var model: CameraModel
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var theme = AppTheme.shared
    @State private var clips: [ClipEntry] = []
    @State private var working = false
    @State private var generating = false
    @State private var lastReport: URL?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Project Clips").font(.headline)
                if !clips.isEmpty {
                    Text("\(clips.count) · \(String(format: "%.1f GB", clips.reduce(0) { $0 + $1.sizeGB }))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if working { ProgressView().controlSize(.small) }
                Spacer()
                if generating { ProgressView().controlSize(.small) }
                if let pdf = lastReport {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([pdf]) } label: {
                        Label("Reveal", systemImage: "folder")
                    }.help("Show the report in Finder")
                }
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan the project folder")
                Button {
                    generating = true; lastReport = nil
                    model.exportReport(clips) { pdf in
                        generating = false; lastReport = pdf
                        NSWorkspace.shared.activateFileViewerSelecting([pdf])
                    }
                } label: {
                    Label(generating ? "Generating…" : "Export Report", systemImage: "doc.text")
                }
                .disabled(clips.isEmpty || generating)
                .help("Write a CSV + thumbnailed PDF DIT report into the project folder")
            }
            .padding()
            Divider()
            if clips.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("No downloaded clips in this project yet").foregroundStyle(.secondary)
                    Text(model.currentProjectFolder().path).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 340), spacing: 12)], spacing: 12) {
                        ForEach(clips) { clipCard($0) }
                    }
                    .padding(12)
                }
            }
        }
        .frame(minWidth: 580, minHeight: 440)
        .background(theme.chrome(0.12)).themed()
        .onAppear { reload() }
    }

    private func clipCard(_ c: ClipEntry) -> some View {
        let d = c.lookup
        return VStack(alignment: .leading, spacing: 5) {
            ZStack {
                Rectangle().fill(theme.viewerBackdrop(0.0))
                if let t = c.thumb, let img = NSImage(contentsOf: t) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .frame(height: 132).clipShape(RoundedRectangle(cornerRadius: 6))
            // Big play button DEAD CENTER → play on the Video Out monitor and pop
            // open the Clip Playback scrub window.
            .overlay {
                let playing = c.url == model.offlineClipURL
                Button {
                    if playing {
                        model.stopOfflinePlayback()          // toggle back to live
                    } else {
                        model.playClipOnVideoOut(c)
                        openWindow(id: "video-output")        // make sure the monitor is up
                        openWindow(id: "clip-playback")       // scrub window for this clip
                    }
                } label: {
                    Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.white, .black.opacity(0.45))
                        .shadow(radius: 3)
                }
                .buttonStyle(.plain)
                .help("Play this clip on the Video Out monitor + open the scrub window. Closing Project Clips, going Live, or playing from RAM returns Video Out to live.")
            }
            // Secondary: reveal in Finder (bottom-right).
            .overlay(alignment: .bottomTrailing) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([c.url])
                } label: {
                    Image(systemName: "folder")
                        .font(.caption)
                        .padding(6)
                        .background(.black.opacity(0.55), in: Circle())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(6)
                .help("Reveal in Finder")
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.cyan, lineWidth: c.url == model.offlineClipURL ? 3 : 0)
            }
            HStack {
                Text(c.name).font(.caption.bold()).lineLimit(1)
                Spacer()
                Image(systemName: c.md5 != nil ? "checkmark.seal.fill" : "seal")
                    .foregroundStyle(c.md5 != nil ? Color.green : Color.secondary).font(.caption)
            }
            Text([d["Resolution"], d["FrameRate"], d["ShutterAngle"]].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            let prod = [d["Lens"], d["Scene"].map { "Sc \($0)" }, d["Take"].map { "Tk \($0)" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !prod.isEmpty { Text(prod).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            Text(String(format: "%.2f GB", c.sizeGB)).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(8)
        .background(theme.chrome(0.16)).clipShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture(count: 2) { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        .help("Double-click to reveal in Finder")
    }

    private func reload() {
        clips = model.projectClips()
        if clips.contains(where: { $0.thumb == nil }), !working {
            working = true
            model.generateMissingThumbnails(clips) {
                working = false
                clips = model.projectClips()
            }
        }
    }
}

// MARK: - Project Clips side panel (lives in the Play-tab rail)

/// Compact, permanent clip browser in the right rail (Play tab). Collapsible;
/// single- or double-column thumbnail strip. The center ▶ plays a clip on the
/// Video Out monitor and opens the Clip Playback scrub window.
struct ProjectClipsPanel: View {
    @EnvironmentObject var model: CameraModel
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var theme = AppTheme.shared
    var standalone = false      // true = own tab (no disclosure wrapper)
    @State private var clips: [ClipEntry] = []
    @State private var working = false
    @State private var generating = false
    @AppStorage("clipPanelColumns") private var columns = 1
    @AppStorage("clipPanelExpanded") private var expanded = true
    @AppStorage("clipSort") private var sort = 0   // 0 newest · 1 oldest · 2 name · 3 size

    private var sortedClips: [ClipEntry] {
        switch sort {
        case 1: return clips.sorted { $0.date < $1.date }
        case 2: return clips.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case 3: return clips.sorted { $0.sizeBytes > $1.sizeBytes }
        default: return clips.sorted { $0.date > $1.date }   // newest first
        }
    }

    var body: some View {
        Group {
            if standalone {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Project Clips").font(.headline)
                        if !clips.isEmpty {
                            Text("\(clips.count) · \(String(format: "%.1f GB", clips.reduce(0) { $0 + $1.sizeGB }))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if working { ProgressView().controlSize(.small) }
                    }
                    content
                }
            } else {
                DisclosureGroup(isExpanded: $expanded) {
                    content.padding(.top, 4)
                } label: {
                    HStack(spacing: 6) {
                        Text("Project Clips").font(.caption).foregroundStyle(.secondary)
                        if !clips.isEmpty {
                            Text("\(clips.count) · \(String(format: "%.1f GB", clips.reduce(0) { $0 + $1.sizeGB }))")
                                .font(.caption2).foregroundStyle(.tertiary)
                        }
                        if working { ProgressView().controlSize(.small) }
                    }
                }
            }
        }
        .onAppear { reload() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Rescan the project folder")
                Button { columns = (columns == 1 ? 2 : 1) } label: {
                    Image(systemName: columns == 1 ? "square.grid.2x2" : "rectangle.grid.1x2")
                }
                .help(columns == 1 ? "Two columns" : "Single column")
                Menu {
                    Picker("Sort", selection: $sort) {
                        Text("Newest first").tag(0)
                        Text("Oldest first").tag(1)
                        Text("Name").tag(2)
                        Text("Size").tag(3)
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Sort clips")
                Spacer()
                if generating { ProgressView().controlSize(.small) }
                Button {
                    generating = true
                    model.exportReport(clips) { pdf in
                        generating = false
                        NSWorkspace.shared.activateFileViewerSelecting([pdf])
                    }
                } label: { Label("Report", systemImage: "doc.text") }
                .disabled(clips.isEmpty || generating)
                .help("Export the DIT report (PDF + CSV) for this project")
            }
            .font(.caption)
            .buttonStyle(.borderless)

            Toggle(isOn: $model.preferRawPlayback) {
                Text("Play RAW (clean, no overlays)").font(.caption2)
            }
            .toggleStyle(.switch)
            .help("Play the raw .cine instead of the SDI proxy — a clean image with no baked-in monitoring overlays (ungraded, and slower to decode)")

            let needProxy = clips.filter { $0.proxyURL == nil }.count
            if needProxy > 0 || model.proxyGenClip != nil {
                Button {
                    model.generateAllProxies(clips)
                } label: {
                    if model.proxyGenClip != nil {
                        Label("Making proxies… \(Int((model.proxyGenProgress ?? 0) * 100))%",
                              systemImage: "wand.and.stars")
                    } else {
                        Label("Make all proxies (\(needProxy))", systemImage: "wand.and.stars")
                    }
                }
                .font(.caption)
                .disabled(model.proxyGenClip != nil)
                .help("Transcode every clip that doesn't have a .mov proxy yet (one at a time)")
            }

            if clips.isEmpty {
                Text("No downloaded clips in this project yet.")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                          spacing: 8) {
                    ForEach(sortedClips) { clipTile($0) }
                }
            }
        }
    }

    private func clipTile(_ c: ClipEntry) -> some View {
        let playing = c.url == model.offlineClipURL
        return VStack(alignment: .leading, spacing: 3) {
            ZStack {
                Rectangle().fill(theme.viewerBackdrop(0.0))
                if let t = c.thumb, let img = NSImage(contentsOf: t) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
                Button {
                    if playing {
                        model.stopOfflinePlayback()
                    } else {
                        model.playClipOnVideoOut(c)
                        openWindow(id: "video-output")
                        openWindow(id: "clip-playback")
                    }
                } label: {
                    Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                        .font(.system(size: columns == 1 ? 40 : 30))
                        .foregroundStyle(.white, .black.opacity(0.45))
                        .shadow(radius: 2)
                }
                .buttonStyle(.plain)
            }
            .frame(height: columns == 1 ? 120 : 78)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(alignment: .bottomTrailing) {
                Button { NSWorkspace.shared.activateFileViewerSelecting([c.url]) } label: {
                    Image(systemName: "folder")
                        .font(.caption2).padding(5)
                        .background(.black.opacity(0.55), in: Circle())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain).padding(4)
                .help("Reveal in Finder")
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5).stroke(Color.cyan, lineWidth: playing ? 2 : 0)
            }
            HStack(spacing: 4) {
                Text(c.name).font(.caption2.bold()).lineLimit(1)
                Spacer()
                Image(systemName: c.md5 != nil ? "checkmark.seal.fill" : "seal")
                    .foregroundStyle(c.md5 != nil ? Color.green : Color.secondary).font(.caption2)
            }
            HStack(spacing: 4) {
                Text(String(format: "%.1f GB", c.sizeGB)).font(.system(size: 9)).foregroundStyle(.tertiary)
                Spacer()
                if c.proxyURL != nil {
                    Label("proxy", systemImage: "film.stack").font(.system(size: 9)).foregroundStyle(.cyan)
                } else if model.proxyGenClip == c.url {
                    HStack(spacing: 3) {
                        ProgressView(value: model.proxyGenProgress ?? 0).frame(width: 40)
                        Text("\(Int((model.proxyGenProgress ?? 0) * 100))%").font(.system(size: 9).monospaced())
                    }
                } else {
                    Button { model.generateProxy(for: c) } label: {
                        Label("Make proxy", systemImage: "wand.and.stars").font(.system(size: 9))
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.proxyGenClip != nil)
                    .help("Transcode this .cine to a smooth .mov proxy")
                }
            }
        }
    }

    private func reload() {
        clips = model.projectClips()
        if clips.contains(where: { $0.thumb == nil }), !working {
            working = true
            model.generateMissingThumbnails(clips) {
                working = false
                clips = model.projectClips()
            }
        }
    }
}

// MARK: - Clip Playback control window (scrub the Video-Out offline clip)

/// A small control surface for the downloaded clip currently playing on the
/// Video Out monitor — scrub / play / step it independently of the RAM deck.
struct ClipPlaybackView: View {
    @EnvironmentObject var model: CameraModel
    @ObservedObject private var theme = AppTheme.shared
    var body: some View {
        Group {
            if model.proxyPlayer != nil {
                // SDI proxy (.mov): AVPlayerLayer (NOT AVKit's VideoPlayer, which
                // crashes on generic-metadata init in SwiftPM apps) + a custom
                // scrubber/transport, with the heads-up overlay.
                ProxyPlaybackControls()
            } else if let player = model.offlinePlayer, let url = model.offlineClipURL {
                // Raw .cine fallback (no proxy on disk).
                ClipPlaybackControls(player: player).id(url)
                    .overlay(alignment: .topLeading) { ClipHeadsUp().padding(10) }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "film").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("No clip playing").foregroundStyle(.secondary)
                    Text("Hit the ▶ on a clip in Project Clips to play it on Video Out.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .background(theme.chrome(0.13)).themed()
        // Remember where the user parks this window across launches.
        .background(WindowAccessor { $0?.setFrameAutosaveName("ClipPlaybackWindow") })
        // Closing this window is what returns the Video Out monitor to live.
        .onDisappear { model.stopOfflinePlayback() }
    }
}

/// Observes one offline CinePlayerModel and gives it a big preview + scrubber +
/// transport. The Video Out monitor follows whatever this does.
struct ClipPlaybackControls: View {
    @EnvironmentObject var model: CameraModel
    @ObservedObject var player: CinePlayerModel
    @ObservedObject private var theme = AppTheme.shared

    var body: some View {
        let count = max(player.info?.frameCount ?? 1, 1)
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "tv").foregroundStyle(.cyan)
                Text(player.url.lastPathComponent).font(.callout.bold()).lineLimit(1)
                if let info = player.info {
                    Text("\(info.width)×\(info.height) · \(Int(info.frameRate)) fps")
                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.stopOfflinePlayback() } label: {
                    Label("Stop / Live", systemImage: "stop.fill")
                }
                .font(.caption)
                .help("Stop offline playback — Video Out returns to the live feed")
            }
            // Big preview so fine detail is visible while scrubbing.
            ZStack {
                theme.viewerBackdrop(0.0)
                if let img = player.image {
                    Image(decorative: img, scale: 1.0).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            // scrubber
            GeometryReader { geo in
                let w = geo.size.width
                let frac = CGFloat(player.frameIndex) / CGFloat(max(count - 1, 1))
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.chrome(0.3)).frame(height: 6).offset(y: 9)
                    Capsule().fill(.cyan).frame(width: max(frac * w, 0), height: 6).offset(y: 9)
                    Rectangle().fill(.white).frame(width: 2, height: 22).offset(x: frac * w - 1)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    player.stop()
                    let f = Double(min(max(v.location.x / w, 0), 1)) * Double(count - 1)
                    player.showFrame(Int(f))
                })
            }
            .frame(height: 24)
            HStack(spacing: 18) {
                Button { player.step(-1) } label: { Image(systemName: "backward.frame.fill").font(.title2) }
                    .buttonStyle(.plain)
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 28))
                }
                .buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                Button { player.step(1) } label: { Image(systemName: "forward.frame.fill").font(.title2) }
                    .buttonStyle(.plain)
                Button { player.loopPlayback.toggle() } label: {
                    Image(systemName: "repeat").font(.title2)
                        .foregroundStyle(player.loopPlayback ? .green : .secondary)
                }
                .buttonStyle(.plain)
                Spacer()
                Text("\(player.frameIndex + 1) / \(count)").font(.callout.monospaced())
            }
        }
        .padding(14)
    }
}

/// Proxy (.mov) transport for the Clip Playback window — uses AVPlayerLayer
/// (via PlayerLayerView), NOT AVKit's VideoPlayer, which crashes on init in a
/// SwiftPM-built app. The Video Out monitor shares the same AVPlayer.
struct ProxyPlaybackControls: View {
    @EnvironmentObject var model: CameraModel
    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .top) {
                ClipHeadsUp()
                Spacer()
                Button { model.stopOfflinePlayback() } label: {
                    Label("Stop / Live", systemImage: "stop.fill")
                }
                .font(.caption)
                .help("Stop offline playback — Video Out returns to the live feed")
            }
            if let p = model.proxyPlayer {
                PlayerLayerView(player: p)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Slider(value: Binding(get: { model.proxyFrac },
                                  set: { model.proxySeek(toFraction: $0) }), in: 0...1)
            HStack(spacing: 18) {
                Spacer()
                Button { model.proxyTogglePlay() } label: {
                    Image(systemName: model.proxyPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 28))
                }
                .buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                Spacer()
                Text("frame \(model.proxyFrame)").font(.callout.monospaced())
            }
        }
        .padding(14)
    }
}

struct ContentView: View {
    @EnvironmentObject var model: CameraModel
    @EnvironmentObject var cineStation: CineStationModel
    @ObservedObject private var theme = AppTheme.shared
    @Environment(\.openWindow) private var openWindow
    // Safety notice — re-shown on every new beta version (version-keyed).
    @AppStorage("safetyAckVersion") private var safetyAckVersion = ""
    @State private var showSafetyNotice = false
    @State private var cineDropActive = false
    var body: some View {
        VStack(spacing: 8) {
            HeaderBar()
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 8) {
                    viewer
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    TimelineDeck()
                }
                // Right column: camera settings, clips and ranges, then trigger and transport at the bottom.
                VStack(spacing: 8) {
                    CameraBandView(openRamp: { showRampSheet = true })
                    ScrollView {
                        VStack(spacing: 8) {
                            ClipsPanel()
                            SavePanel()
                        }
                    }
                    .frame(maxHeight: .infinity)
                    RecordPanel()
                    TransportPanel()
                }
                .frame(width: 420)
            }
            .frame(maxHeight: .infinity)
            statusBar
        }
        .padding(10)
        .frame(minWidth: 1240, minHeight: 820)
        .background(UI.bg)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showRampSheet) { rampSheet }
        // Drop a .cine anywhere to play it, or an image to load it as an overlay.
        .dropDestination(for: URL.self) { urls, _ in
            let cines = urls.filter { $0.pathExtension.lowercased() == "cine" }
            for url in cines { openWindow(value: url) }
            let images = urls.filter { CameraModel.overlayImageExts.contains($0.pathExtension.lowercased()) }
            if let img = images.first { model.importOverlay(from: img) }
            return !cines.isEmpty || !images.isEmpty
        } isTargeted: { cineDropActive = $0 }
        .overlay {
            if cineDropActive {
                ZStack {
                    Color.black.opacity(0.55)
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 44))
                        Text("Drop a .cine to play — or an image to overlay")
                            .font(.title3.bold())
                    }
                    .foregroundStyle(.white)
                }
                .allowsHitTesting(false)
            }
        }
        .background(monitorShortcuts)   // invisible layer that owns the hotkeys
        // Don't let the first text field grab focus on launch, or it eats every
        // keystroke and the monitoring hotkeys never fire.
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { clearTextFocus() }
            // Safety notice, once per version.
            if safetyAckVersion != AppInfo.shortVersion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showSafetyNotice = true }
            }
        }
        .alert("Phantom Control — Beta Software", isPresented: $showSafetyNotice) {
            Button("I Understand") {
                safetyAckVersion = AppInfo.shortVersion
            }
        } message: {
            Text("""
            This is beta software. Please test every feature thoroughly before relying on it for a job — improper use could result in loss of footage.

            YOUR CAMERA IS SAFE. Phantom Control talks to your camera using the same standard Ethernet control commands as Vision Research's own PCC software — it reads status and sends normal settings, capture, and playback commands. It does NOT modify, update, or flash camera firmware, and nothing it does can physically harm the camera.

            The only real risk is DATA LOSS: actions that erase a CineMag, clear RAM, or overwrite files remove footage for good. These always ask you to confirm first — read the prompt before clicking.
            """)
        }
        .overlay(alignment: .top) { downloadToast }
        .animation(.spring(duration: 0.35), value: model.downloadToast)
        .alert("Verification failed", isPresented: Binding(
            get: { model.verifyFailedAlert != nil },
            set: { if !$0 { model.verifyFailedAlert = nil } })) {
            Button("OK", role: .cancel) { model.verifyFailedAlert = nil }
        } message: {
            if let v = model.verifyFailedAlert {
                Text("\(v.clip) did not pass verification:\n\(v.message)\n\nThe copy was NOT marked saved and the partition was not cleared — re-download it.")
            }
        }
        // Black-balance-first reminder before any white balance.
        .alert("Black balance first?", isPresented: $model.showBlackRefWarning) {
            Button("Run Black Reference, then WB") { model.blackRefThenWhiteBalance() }
            Button("Already did it on the camera") {
                // The body has its own black-ref button (next to the lens cap) —
                // trust the operator and stop nagging for this session.
                model.blackRefDone = true
                model.proceedWithPendingWhiteBalance()
            }
            Button("White balance anyway") { model.proceedWithPendingWhiteBalance() }
            Button("Cancel", role: .cancel) {
                model.pendingWhiteBalance = nil
                model.showBlackRefWarning = false
            }
        } message: {
            Text("You haven't taken a Black Reference through the app this session. White balancing without a black balance can throw the colour off, because a per-channel black offset skews the balance.\n\nCorrect order: cap the lens (or close the shutter), run Black Reference, THEN white balance off a grey card. If you already used the camera's own black-ref button, pick \"Already did it\".")
        }
        // Frame-rate change → the black shade is now stale (it's calibrated per
        // rate). Center-screen so it can't be missed, with a run-it-now button.
        .alert("Re-do Black Reference", isPresented: $model.showBlackShadeReminder) {
            Button("Run Black Reference") { model.blackReference() }
            Button("Already did it on the camera") { model.blackRefDone = true }
            // Snoozes: both only ever re-surface on a SPEED CHANGE — a timed
            // snooze expiring never pops anything mid-recording by itself.
            Button("Remind me after 5 more speed changes") { model.snoozeBlackShadeReminder(changes: 5) }
            Button("Remind me in 20 minutes") { model.snoozeBlackShadeReminder(minutes: 20) }
            Button("Remind me in 30 minutes") { model.snoozeBlackShadeReminder(minutes: 30) }
            Button("Later", role: .cancel) { }
        } message: {
            Text("Frame rate changed to \(model.blackShadeReminderRate) fps. The sensor's black shade is calibrated per frame rate, so it's now stale — recordings will show fixed-pattern noise until you redo it."
                 + (model.rateChangesSinceBref > 1
                    ? "\n\nYou've changed speeds \(model.rateChangesSinceBref) times since the last black reference."
                    : "")
                 + "\n\nCap the lens, then tap Run Black Reference. (This camera has no auto shutter, so the lens must be capped for a valid reference.) If you already ran it from the camera's own button, pick \"Already did it\". The snooze options stay quiet until then — a reminder only ever appears when you change speeds, never during a recording.")
        }
        // Master reset (Help ▸ Reset Camera). Destructive — warn before wiping.
        .alert("Reset Camera?", isPresented: $model.showResetCamera) {
            Button("Reset Camera", role: .destructive) { model.resetCamera() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This clears everything in RAM and returns the camera to a clean state:\n\n• Erases all unsaved shots in RAM\n• Full resolution at the maximum frame rate\n• 180° shutter · single partition\n• Clears any speed ramp\n• White balance to daylight (5600K) · base EI\n\nAnything not saved to a CineMag or your laptop will be lost. You'll be prompted to re-do the black reference (cap the lens) afterward.")
        }
        // The 10G "wrong network" trap: a multi-gig link is up, nothing answered,
        // and the Mac has no 172.16.x.x address. One click adds it and rescans.
        .alert("Plugged into the camera's 10G port?", isPresented: Binding(
            get: { model.tenGigHint != nil },
            set: { if !$0 { model.tenGigHint = nil } })) {
            if let hint = model.tenGigHint {
                Button("Set Up 10G Network") { model.configureXIPNetwork(hint) }
            }
            Button("Not Now", role: .cancel) { model.declineTenGigHint() }
        } message: {
            if let hint = model.tenGigHint {
                Text("Your \(hint.iface) port is linked at \(hint.speed), but no camera answered — and this Mac has no 172.16.x.x address.\n\nPhantom 10G ports (VEO with the 10G option, UHS, TMX, CineStation…) live on their own 172.16.x.x network. The 100.100.x.x address printed on the camera is its 1G port — it won't answer on the 10G cable.\n\n\"Set Up 10G Network\" adds the 172.16 address to \(hint.iface) (your current settings are kept) and rescans. One Mac-password prompt.")
            }
        }
    }

    @ViewBuilder
    private var downloadToast: some View {
        if let toast = model.downloadToast {
            HStack(spacing: 11) {
                Image(systemName: toast.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(toast.ok ? .green : .red)
                VStack(alignment: .leading, spacing: 1) {
                    Text(toast.title).font(.callout.bold())
                    Text(toast.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke((toast.ok ? Color.green : Color.red).opacity(0.55), lineWidth: 1))
            .shadow(radius: 14, y: 5)
            .padding(.top, 14)
            .onTapGesture { model.dismissDownloadToast() }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: Keyboard shortcuts (monitoring)

    /// Hidden buttons that own the single-key monitoring hotkeys. Kept in the
    /// view tree (zero-size) so the shortcuts are always live while the main
    /// window is key. Plain keys yield to focused text fields automatically.
    private var monitorShortcuts: some View {
        ZStack {
            hotkey("f")  { model.monitor.tools.falseColor.toggle() }
            hotkey("f", [.shift]) { cycleFalseColorMode() }
            hotkey("e")  { model.monitor.tools.peaking.toggle() }
            hotkey("z")  { model.monitor.tools.zebra.toggle() }
            hotkey("h")  { model.monitor.showHistogram.toggle() }
            hotkey("w")  { model.monitor.showWaveform.toggle() }
            hotkey("v")  { model.monitor.showVectorscope.toggle() }
            hotkey("g")  { model.showGrid.toggle() }
            hotkey("a")  { model.guidesVisible.toggle() }
            hotkey("n")  { model.monitor.tools.invert.toggle() }
            hotkey("x")  { model.monitor.tools.flipH.toggle() }
            hotkey("y")  { model.monitor.tools.flipV.toggle() }
            hotkey("b")  { toggleOverlayHotkey() }
            hotkey("[")  { bumpScopeSize(-0.1) }
            hotkey("]")  { bumpScopeSize(0.1) }
            hotkey("\\") { model.monitor.scopeLightBG.toggle() }
            hotkey("m")  { togglePunch() }
            hotkey("c")  { model.toggleOfflinePlayback() }   // Video Out: clip ↔ live
            // ⌘1…⌘9 select Cine 1…9 in RAM.
            ForEach(1...9, id: \.self) { n in
                hotkey(KeyEquivalent(Character("\(n)")), [.command]) { selectCineByNumber(n) }
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func hotkey(_ key: KeyEquivalent, _ mods: EventModifiers = [],
                        _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Color.clear.frame(width: 0, height: 0) }
            .buttonStyle(.plain)
            .keyboardShortcut(key, modifiers: mods)
    }

    private func cycleFalseColorMode() {
        let modes = SDIProcessor.falseColorModes.map(\.id)
        if !model.monitor.tools.falseColor { model.monitor.tools.falseColor = true; return }
        if let i = modes.firstIndex(of: model.monitor.tools.falseColorMode) {
            model.monitor.tools.falseColorMode = modes[(i + 1) % modes.count]
        }
    }
    private func toggleOverlayHotkey() {
        if model.overlayImage == nil { openWindow(id: "overlay-panel") } else { model.overlayEnabled.toggle() }
    }
    private func bumpScopeSize(_ d: Double) {
        model.monitor.scopeScale = min(1.8, max(0.6, model.monitor.scopeScale + d))
    }
    private func selectCineByNumber(_ n: Int) {
        if model.cines.contains(where: { $0.id == n }) { model.selectCine(n) }
    }
    // Punch-in focus zoom.
    private func togglePunch() { punchZoom > 1 ? resetPunch() : setPunch(2) }
    private func setPunch(_ z: CGFloat) { punchZoom = z; punchZoomBase = z; punchOffset = .zero; punchOffsetBase = .zero }
    private func resetPunch() { setPunch(1) }
    private func clampPunch(_ s: CGSize) -> CGSize {
        let b = 360 * (punchZoom - 1)
        return CGSize(width: min(b, max(-b, s.width)), height: min(b, max(-b, s.height)))
    }
    /// Drop first-responder so no text field keeps eating keystrokes/hotkeys.
    private func clearTextFocus() { NSApp.keyWindow?.makeFirstResponder(nil) }

    // MARK: Viewer

    @State private var showRampSheet = false
    @State private var showOverlayPanel = false
    // Punch-in focus zoom state.
    @State private var punchZoom: CGFloat = 1
    @State private var punchZoomBase: CGFloat = 1
    @State private var wbHoverPoint: CGPoint?   // live eyedropper crosshair during WB pick
    @State private var punchOffset: CGSize = .zero
    @State private var punchOffsetBase: CGSize = .zero

    private var viewer: some View {
        VStack(spacing: 0) {
            MonitorBar(model: model,
                       monitor: model.monitor,
                       showGrid: $model.showGrid,
                       gridColumns: $model.gridColumns,
                       gridRows: $model.gridRows,
                       gridCrosshair: $model.gridCrosshair,
                       guidesVisible: $model.guidesVisible,
                       showOverlayPanel: $showOverlayPanel,
                       overlayOn: model.overlayEnabled,
                       punchOn: punchZoom > 1,
                       togglePunch: { togglePunch() },
                       toggleOverlay: { toggleOverlayHotkey() },
                       openFrameGuides: { openWindow(id: "frame-guides") },
                       openOverlayWindow: { openWindow(id: "overlay-panel") },
                       onPeakingChange: { on in
                           // One peaking switch drives both the SDI pipeline and the Ethernet viewer.
                           model.focusPeaking = on
                           model.rerenderLastFrame()
                       })
                .background(UI.bg)
            Divider()
            ZStack {
                theme.viewerBackdrop(0.0)
                if model.viewerSource == .sdi && model.sdi.isRunning {
                    // PICTURE tools ON → show the Core Image processed frames.
                    // Otherwise (nothing on, OR only a scope) → show the hardware
                    // AVCaptureVideoPreviewLayer, which composites smoothly at full
                    // frame rate (the processed path can't hold 30fps and made the
                    // feed jittery). A scope alone no longer drags the picture onto
                    // the slow path — it reads the raw buffer and the live view
                    // stays smooth. The viewer frame is pinned + clipped below, so
                    // this swap no longer bounces.
                    if model.monitor.needsProcessedPicture, let processed = model.monitor.processedImage {
                        Image(decorative: processed, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(punchZoom).offset(punchOffset)
                    } else {
                        SDIPreviewView(session: model.sdi.session)
                            .scaleEffect(punchZoom).offset(punchOffset)
                    }
                } else if let img = model.viewerImage {
                    Image(decorative: img, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .scaleEffect(punchZoom).offset(punchOffset)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text(model.connected ? "Waiting for image…" : "Not connected")
                            .foregroundStyle(.secondary)
                    }
                }
                // Onion-skin overlay (a saved reference frame at reduced opacity).
                if model.overlayEnabled, let ov = model.overlayImage {
                    Image(decorative: ov, scale: 1.0)
                        .resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(model.effectiveOverlayOpacity)
                        .allowsHitTesting(false)
                }
                // Viewer overlay: source + fps + SDI fallback warning
                VStack {
                    HStack {
                        if model.mode == .play && model.playbackIsMag && !(model.viewerSource == .sdi && model.sdi.isLive) {
                            Label("Mag take \(model.playbackSourceLabel) plays on the SDI monitor", systemImage: "tv")
                                .font(.caption)
                                .padding(6)
                                .background(.purple.opacity(0.85))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        if model.viewerSource == .sdi && !model.sdi.isLive {
                            Label("SDI not live: \(model.sdi.statusMessage) — showing Ethernet feed", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .padding(6)
                                .background(.orange.opacity(0.85))
                                .foregroundStyle(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        // A leftover speed-ramp profile caps the shutter angle at low
                        // frame rates — make it visible with a one-tap Clear.
                        if model.rampActiveOnCamera {
                            HStack(spacing: 6) {
                                Label("Speed ramp active — shutter capped", systemImage: "bolt.fill")
                                    .font(.caption)
                                Button("Clear") { model.clearRampProfile() }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.plain)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.black.opacity(0.22))
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                            .padding(6)
                            .background(.yellow.opacity(0.92))
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        Spacer()
                        if model.connected && (model.viewerSource == .ethernet || !model.sdi.isRunning) {
                            Text(String(format: "ETH %.0f fps", model.ethernetFPS))
                                .font(.caption.monospaced())
                                .padding(4)
                                .background(.black.opacity(0.6))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    Spacer()
                }
                .padding(8)
                if model.monitor.tools.falseColor && model.monitor.tools.showLegend {
                    // SmallHD-style: full-width band chart along the top,
                    // dark on the left → clipped on the right.
                    VStack(spacing: 0) {
                        HStack(spacing: 1) {
                            ForEach(Array(SDIProcessor.falseColorLegend(model.monitor.tools.falseColorMode).reversed()), id: \.0) { item in
                                VStack(spacing: 1) {
                                    Rectangle().fill(item.2).frame(height: 14)
                                    Text(item.0)
                                        .font(.system(size: 10, weight: .semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                    Text(item.1)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(.black.opacity(0.78))
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }
                if model.monitor.showHistogram || model.monitor.showWaveform || model.monitor.showVectorscope {
                    let s = model.monitor.scopeScale
                    let light = model.monitor.scopeLightBG
                    HStack(alignment: .bottom, spacing: 8) {
                        if model.monitor.showHistogram, !model.monitor.histogram.isEmpty {
                            scopeBox("Histogram") { histogramView }
                                .frame(width: 300 * s, height: 150 * s)
                        }
                        if model.monitor.showWaveform, let wf = model.monitor.waveformImage {
                            scopeBox("Waveform") { waveformView(wf, light: light) }
                                .frame(width: 380 * s, height: 150 * s)
                        }
                        if model.monitor.showVectorscope, let vs = model.monitor.vectorscopeImage {
                            scopeBox("Vectorscope") {
                                ZStack {
                                    Image(decorative: vs, scale: 1).resizable()
                                    Circle().stroke(.white.opacity(0.22), lineWidth: 1)
                                    Path { p in
                                        p.move(to: CGPoint(x: 75, y: 0)); p.addLine(to: CGPoint(x: 75, y: 150))
                                        p.move(to: CGPoint(x: 0, y: 75)); p.addLine(to: CGPoint(x: 150, y: 75))
                                    }.stroke(.white.opacity(0.12), lineWidth: 0.5)
                                }
                                .aspectRatio(1, contentMode: .fit)
                            }
                            .frame(width: 150 * s, height: 150 * s)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: scopeAlignment)
                }
                if model.flicker.enabled {
                    VStack {
                        HStack {
                            Spacer()
                            flickerMeter
                                .padding(8)
                        }
                        Spacer()
                    }
                }
                MonitorOverlay(model: model)
                // Click-to-white-balance: click a neutral area, the camera's
                // wbal measures the raw sensor there. Punch zoom must be off
                // so the view→sensor mapping is honest.
                if model.wbPickMode {
                    wbPickOverlay
                }
            }
            // Pin the viewer to fill its space and clip, so a changing source
            // resolution (capture-card renegotiation) or per-frame size wobble
            // can never push the layout around and make the image bounce.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            // Clicking the picture drops keyboard focus out of any text field, so
            // the monitoring hotkeys work without the IP/name fields eating keys.
            .contentShape(Rectangle())
            .onTapGesture { clearTextFocus() }
            // Punch-in focus zoom: pinch to magnify, drag to pan.
            .simultaneousGesture(MagnificationGesture()
                .onChanged { s in punchZoom = min(8, max(1, punchZoomBase * s)) }
                .onEnded { _ in punchZoomBase = punchZoom; if punchZoom <= 1.02 { resetPunch() } })
            .simultaneousGesture(DragGesture()
                .onChanged { v in
                    guard punchZoom > 1 else { return }
                    punchOffset = clampPunch(CGSize(width: punchOffsetBase.width + v.translation.width,
                                                    height: punchOffsetBase.height + v.translation.height))
                }
                .onEnded { _ in punchOffsetBase = punchOffset })
            .overlay(alignment: .topTrailing) {
                if punchZoom > 1 {
                    Text(String(format: "%.1f×", punchZoom))
                        .font(.caption.monospaced().bold())
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(8)
                }
            }
            // Right-click the picture: white balance, black reference, punch-in.
            .menuHint(dot: false)
            .contextMenu {
                Button("White balance on a spot…") { model.requestWhiteBalance { model.wbPickMode = true } }
                Button("Camera white balance (grey card in the centre)") { model.requestWhiteBalance { model.cameraWhiteBalance() } }
                Button("Black reference") { model.blackReference() }
                if model.supportsDark {
                    Button(model.shutterClosed ? "Open the internal shutter" : "Close the internal shutter") { model.toggleShutterClosed() }
                }
                Divider()
                Button(punchZoom > 1 ? "Punch-in off" : "Punch-in 2×") { togglePunch() }
                Button("Overlay settings…") { openWindow(id: "overlay-panel") }
            }
            .disabled(false)
        }
    }

    /// Full-viewer overlay while WB-pick is armed: crosshair cursorish banner,
    /// click → relative image coords → camera `wbal`. The clicked point is
    /// mapped through the letterboxing: the video frame (16:9 SDI, or the
    /// sensor's own aspect on Ethernet) is aspect-fit inside the view.
    private var wbPickOverlay: some View {
        GeometryReader { geo in
            let videoAspect: CGFloat = (model.viewerSource == .sdi && model.sdi.isRunning)
                ? 16.0 / 9.0
                : CGFloat(max(model.resWidth, 1)) / CGFloat(max(model.resHeight, 1))
            let fitW = min(geo.size.width, geo.size.height * videoAspect)
            let fitH = fitW / videoAspect
            let content = CGRect(x: (geo.size.width - fitW) / 2,
                                 y: (geo.size.height - fitH) / 2,
                                 width: fitW, height: fitH)
            ZStack {
                Color.black.opacity(0.15)
                // Live eyedropper + crosshair that FOLLOWS the mouse, so you can
                // see exactly what you'll sample. The square shows the patch size.
                // (Drawn in SwiftUI — no NSCursor push/pop, which froze the UI.)
                if let hp = wbHoverPoint, content.contains(hp) {
                    Path { p in
                        p.move(to: CGPoint(x: content.minX, y: hp.y)); p.addLine(to: CGPoint(x: content.maxX, y: hp.y))
                        p.move(to: CGPoint(x: hp.x, y: content.minY)); p.addLine(to: CGPoint(x: hp.x, y: content.maxY))
                    }
                    .stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    Rectangle()
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 26, height: 26)
                        .position(hp)
                    Image(systemName: "eyedropper.full")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.yellow)
                        .shadow(radius: 2)
                        .position(x: hp.x + 20, y: hp.y - 20)
                }
                VStack {
                    HStack(spacing: 10) {
                        Label("Click a white or neutral-gray area to white balance",
                              systemImage: "eyedropper.full")
                            .font(.callout.bold())
                        Button("Cancel") { model.wbPickMode = false }
                            .font(.callout)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: Capsule())
                    .padding(.top, 40)
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt): wbHoverPoint = pt
                case .ended:          wbHoverPoint = nil
                }
            }
            .onTapGesture { location in
                let rx = (location.x - content.minX) / content.width
                let ry = (location.y - content.minY) / content.height
                guard rx >= 0, rx <= 1, ry >= 0, ry <= 1 else { return }
                model.whiteBalance(atRelativeX: Double(rx), y: Double(ry))
            }
            // Punch zoom would break the view→sensor mapping — reset it.
            .onAppear { resetPunch() }
            .onDisappear { wbHoverPoint = nil }
        }
    }

    private var rampSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("In-Camera Speed Ramp").font(.headline)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(model.rampKnownBroken ? .red : .orange)
                Text(model.rampKnownBroken
                     ? "Confirmed NOT working on this Phantom Flex 2K — it records the whole take at the fastest rate. Built for VEO / Flex4K firmware."
                     : "Experimental. In-camera ramps are unverified on this camera — shoot a test before relying on them. (Confirmed not to work on the Flex 2K.)")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .background((model.rampKnownBroken ? Color.red : Color.orange).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8))

            rampGraph
                .frame(height: 150)
                .padding(8)
                .background(theme.chrome(0.1), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 6) {
                Text("Presets").font(.caption).foregroundStyle(.secondary)
                ForEach(CameraModel.RampPreset.allCases) { p in
                    Button(p.rawValue) { model.loadRampPreset(p) }
                        .font(.caption).buttonStyle(.bordered).controlSize(.small)
                }
            }

            VStack(spacing: 6) {
                ForEach($model.rampSegments) { $seg in
                    let idx = model.rampSegments.firstIndex(where: { $0.id == seg.id }) ?? 0
                    let start = model.rampSegmentStarts.indices.contains(idx) ? model.rampSegmentStarts[idx] : 0
                    HStack(spacing: 6) {
                        Text(idx == 0 ? "Start" : "@ \(start)")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .leading)
                        TextField("fps", value: $seg.rate, format: .number.grouping(.never)).frame(width: 54)
                        Text("fps for").font(.caption2).foregroundStyle(.secondary)
                        TextField("fr", value: $seg.durationFrames, format: .number.grouping(.never)).frame(width: 54)
                        Text("fr =").font(.caption2).foregroundStyle(.secondary)
                        TextField("s", value: Binding<Double>(
                            get: { seg.durationFrames <= 0 ? 0 : Double(seg.durationFrames) / Double(max(1, seg.rate)) },
                            set: { v in $seg.durationFrames.wrappedValue = max(0, Int((v * Double(max(1, seg.rate))).rounded())) }
                        ), format: .number.precision(.fractionLength(0...2))).frame(width: 48)
                        Text("s").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Button { model.rampSegments.removeAll { $0.id == seg.id } } label: {
                            Image(systemName: "minus.circle.fill")
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Button {
                    model.rampSegments.append(.init(rate: min(model.frameRate, model.rampMaxFPS), durationFrames: 250))
                } label: { Label("Add segment", systemImage: "plus.circle") }
                    .font(.caption).disabled(model.rampSegments.count >= 4)
                Spacer()
                if !model.rampSegments.isEmpty {
                    Text("Total \(model.rampTotalFrames) fr · \(String(format: "%.2f", model.rampTotalSeconds)) s  ·  max \(model.rampMaxFPS) fps")
                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                } else {
                    Text("max \(model.rampMaxFPS) fps · up to 4 segments")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            Text("Each row is a rate held for a duration — type frames or seconds and the other fills in. The first row starts at the trigger (frame 0); each next row picks up where the previous ended. Exposure is auto-set to hold your shutter angle.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Clear Ramp") { model.rampSegments = []; model.clearRampProfile(); showRampSheet = false }
                Spacer()
                Button("Cancel") { showRampSheet = false }
                Button("Apply Ramp") { model.applyRampProfile(); showRampSheet = false }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.rampSegments.filter { $0.rate > 0 && $0.durationFrames > 0 }.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    /// fps-over-frames plot of the current ramp segments (stepped line + dots).
    private var rampGraph: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let pad: CGFloat = 6
            let segs = model.rampSegments.filter { $0.rate > 0 && $0.durationFrames > 0 }
            let starts: [Int] = { var a = 0; return segs.map { s in defer { a += s.durationFrames }; return a } }()
            let totalF = CGFloat(max(model.rampTotalFrames, 100))
            let maxR = CGFloat(max(model.rampMaxFPS, segs.map(\.rate).max() ?? 1))
            let px = { (f: Int) -> CGFloat in pad + CGFloat(f) / totalF * (w - 2*pad) }
            let py = { (r: Int) -> CGFloat in h - pad - CGFloat(r) / maxR * (h - 2*pad) }
            ZStack {
                if !segs.isEmpty {
                    Path { p in
                        p.move(to: CGPoint(x: px(0), y: py(segs[0].rate)))
                        for i in 1..<segs.count {
                            p.addLine(to: CGPoint(x: px(starts[i]), y: py(segs[i-1].rate)))
                            p.addLine(to: CGPoint(x: px(starts[i]), y: py(segs[i].rate)))
                        }
                        p.addLine(to: CGPoint(x: px(model.rampTotalFrames), y: py(segs[segs.count - 1].rate)))
                    }.stroke(Color.purple, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                    ForEach(Array(segs.enumerated()), id: \.element.id) { i, s in
                        Circle().fill(Color.purple).frame(width: 8, height: 8)
                            .position(x: px(starts[i]), y: py(s.rate))
                    }
                } else {
                    Text("Pick a preset or add a segment")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var flickerMeter: some View {
        let r = model.flicker.reading
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(r.flickering ? .red : .green).frame(width: 8, height: 8)
                Text(r.flickering ? "FLICKER" : "Clean")
                    .font(.caption.bold())
                    .foregroundStyle(r.flickering ? .red : .green)
                Text(String(format: "±%.1f%%", r.amplitudePct))
                    .font(.caption.monospaced())
                if r.frequencyHz > 1 {
                    Text(String(format: "%.0f Hz", r.frequencyHz))
                        .font(.caption.monospaced())
                        .foregroundStyle(.orange)
                }
            }
            // Rolling-band readout — separate from the whole-frame swing above.
            if r.bandingPct > 0.2 {
                HStack(spacing: 6) {
                    Image(systemName: "barcode")
                        .font(.caption2)
                        .foregroundStyle(r.banding ? .red : .secondary)
                    Text("Banding")
                        .font(.caption.bold())
                        .foregroundStyle(r.banding ? .red : .secondary)
                    Text(String(format: "%.1f%%", r.bandingPct))
                        .font(.caption.monospaced())
                }
            }
            // Brightness-over-time sparkline.
            Canvas { ctx, size in
                guard r.trace.count > 1 else { return }
                var path = Path()
                let dx = size.width / CGFloat(r.trace.count - 1)
                for (i, v) in r.trace.enumerated() {
                    let pt = CGPoint(x: CGFloat(i) * dx, y: size.height * (1 - CGFloat(v)))
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                ctx.stroke(path, with: .color(r.flickering ? .red : .green), lineWidth: 1.2)
            }
            .frame(width: 170, height: 34)
            if r.flickering && !model.flickerAdvice.isEmpty {
                Text(model.flickerAdvice)
                    .font(.system(size: 9))
                    .foregroundStyle(.white)
                    .frame(width: 170, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().frame(width: 170)
            // Deliberate 3-second capture → analyze → freeze a localized map.
            if let p = model.flickerSampleProgress {
                HStack(spacing: 6) {
                    ProgressView(value: p).frame(width: 110)
                    Text("\(Int(p * 100))%").font(.caption2.monospaced())
                }
                .frame(width: 170, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    Button { model.sampleFlickerLive() } label: {
                        Label("Sample 3 s", systemImage: "record.circle")
                    }
                    .font(.caption)
                    .help("Capture ~3 s of the live SDI feed and mark exactly where it flickers or bands")
                    if model.monitor.frozenFlickerGrid != nil {
                        Button { model.clearFlickerSample() } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.plain)
                        .help("Clear the frozen map, back to live")
                    }
                }
                .frame(width: 170, alignment: .leading)
            }
            if !model.flickerSampleSummary.isEmpty {
                Text(model.flickerSampleSummary)
                    .font(.system(size: 9))
                    .foregroundStyle(.white)
                    .frame(width: 170, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(.black.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// Where the scope cluster sits on the picture (right-click a scope to change).
    private var scopeAlignment: Alignment {
        switch model.monitor.scopeCorner {
        case 0: return .topLeading
        case 1: return .topTrailing
        case 3: return .bottomTrailing
        default: return .bottomLeading
        }
    }

    @ViewBuilder
    private func waveformView(_ wf: CGImage, light: Bool) -> some View {
        // The trace is drawn bright-on-black; invert it for black-on-white.
        if light { Image(decorative: wf, scale: 1).resizable().colorInvert() }
        else     { Image(decorative: wf, scale: 1).resizable() }
    }

    private func scopeBox<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let light = model.monitor.scopeLightBG
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 9, weight: .semibold))
                .foregroundStyle(light ? .black : Color.secondary)
            content()
                .background(light ? Color.white : Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .padding(6)
        .background((light ? Color.white : Color.black).opacity(light ? 0.95 : 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.gray.opacity(0.55), lineWidth: 1))
    }

    private var histogramView: some View {
        let light = model.monitor.scopeLightBG
        return Canvas { ctx, size in
            let bins = model.monitor.histogram
            guard !bins.isEmpty else { return }
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .color(light ? .white : .black.opacity(0.6)))
            let bw = size.width / CGFloat(bins.count)
            let bar: Color = light ? .black : .white
            for (i, v) in bins.enumerated() {
                let h = CGFloat(v) * (size.height - 4)
                let rect = CGRect(x: CGFloat(i) * bw, y: size.height - h, width: bw - 0.5, height: h)
                ctx.fill(Path(rect), with: .color(bar.opacity(0.9)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .allowsHitTesting(false)
    }

    private var statusBar: some View {
        HStack {
            Text(model.statusLine).font(.caption)
            if let armed = model.armedLabel {
                Label("\(armed) Press Confirm on the remote within 5 s", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(.red, in: Capsule())
                Button("Cancel") { model.disarmErase() }
            }
            if model.connected && model.cameraTemp > 0 {
                Label("\(model.cameraTemp)°C", systemImage: "thermometer.medium")
                    .font(.caption)
                    .foregroundStyle(model.cameraTemp >= 65 ? .red : .secondary)
                    .help("Camera body \(model.cameraTemp)°C — sensor \(model.sensorTemp)°C")
            }
            Spacer()
            Text(model.log.last ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(theme.chrome(0.10))
    }
}
