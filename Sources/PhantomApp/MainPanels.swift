import SwiftUI

// The main window's panels (stage 3 layout): header, camera band, the right column
// (record / clips / save) and the timeline with its transport.

// MARK: - Header: camera, connection, RAM chips, remote link, OSD, settings

struct HeaderBar: View {
    @EnvironmentObject var model: CameraModel
    @State private var showRemote = false

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(model.connected ? .green : .orange).frame(width: 10, height: 10)
            Menu {
                Section("Cameras") {
                    ForEach(model.knownCameraIPs, id: \.self) { ip in
                        Button(ip + (model.connected && model.host == ip ? "  ✓" : "")) { model.host = ip; model.connect() }
                    }
                    ForEach(model.discoveredCameras.filter { !model.knownCameraIPs.contains($0.host) }, id: \.host) { cam in
                        Button("\(cam.host)  (found)") { model.switchCamera(to: cam) }
                    }
                }
                Button("Search the network") { model.discoverAndConnect() }
                Button("Demo camera") { model.connectDemoCamera() }
                if model.connected { Divider(); Button("Disconnect") { model.disconnect() } }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.connected ? model.cameraTitle : "No camera").font(.title3.weight(.bold)).lineLimit(1)
                    Text(model.statusLine).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            if !model.connected && model.needsNetworkSetup(for: model.host) {
                let conflict = model.hasAddressConflict(for: model.host)
                Button(conflict ? "Fix address conflict" : "Set up network for \(model.host)") { model.configureNetwork(for: model.host) }
                    .tint(conflict ? .orange : nil)
            }
            Spacer()
            Button { showRemote = true } label: { Label("Remote", systemImage: "iphone.gen3.radiowaves.left.and.right") }
                .popover(isPresented: $showRemote) { RemoteLinkPopover() }
                .help("Phone and iPad link")
            SettingsLink { Image(systemName: "gearshape.fill").font(.title3) }
                .help("Settings (⌘,)")
        }
        .controlSize(.regular)
        .frame(height: 44)
    }
}

struct RemoteLinkPopover: View {
    @EnvironmentObject var model: CameraModel
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if let qr = makeQRImage(model.remoteURLString) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 140, height: 140)
                    .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Phone and iPad").font(.headline)
                Text("Scan with a phone on the same Wi-Fi, or paste this address in the iPad app's Settings › Mac.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(model.remoteURLString).font(.body.monospaced()).textSelection(.enabled)
                Button("Copy address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.remoteURLString, forType: .string)
                }
            }
            .frame(width: 300, alignment: .leading)
        }
        .padding(16)
    }
}

/// The camera's RAM partitions. Click selects; right-click to apply settings or erase.
struct RAMChips: View {
    @EnvironmentObject var model: CameraModel
    @State private var eraseID: Int?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.cines.filter { $0.id > 0 }) { slot in
                    let on = slot.id == model.selectedCine
                    Button { model.selectCine(slot.id) } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 4) {
                                Text(slot.label).font(.body.weight(.bold))
                                if slot.state == .stored {
                                    Image(systemName: model.cineUnsaved(slot.id) ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                        .foregroundStyle(model.cineUnsaved(slot.id) ? .orange : UI.saved)
                                }
                            }
                            Text(Self.stateName(slot.state)).foregroundStyle(slot.state == .waitTrigger || slot.state == .postTrigger ? UI.rec : .secondary)
                        }
                        .frame(minWidth: 70, minHeight: 38, alignment: .leading)
                        .padding(.horizontal, 8)
                        .background(on ? UI.accent.opacity(0.35) : UI.card, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .bottom) { Rectangle().fill(slot.color).frame(height: 3).padding(.horizontal, 6) }
                    }
                    .buttonStyle(.plain)
                    .help(slot.id <= 9 ? "Select RAM \(slot.id)  [⌘\(slot.id)]" : "Select RAM \(slot.id)")
                    .menuHint()
                    .contextMenu {
                        Button("Apply current settings to RAM \(slot.id)") { model.applySettings(toCine: slot.id) }
                            .disabled(slot.state != .ready)
                        Button("Erase RAM \(slot.id)…", role: .destructive) { eraseID = slot.id }
                            .disabled(slot.state == .empty || slot.state == .ready)
                    }
                }
            }
        }
        .confirmationDialog("Erase RAM \(eraseID ?? 0)?", isPresented: Binding(get: { eraseID != nil }, set: { if !$0 { eraseID = nil } }),
                            titleVisibility: .visible) {
            Button("Erase", role: .destructive) { if let n = eraseID { model.deleteCine(n) } }
        } message: {
            Text(model.cineUnsaved(eraseID ?? 0) ? "Not saved yet. Erasing loses it." : "It is saved. Erasing removes it from camera RAM.")
        }
    }

    static func stateName(_ s: CineSlot.State) -> String {
        switch s {
        case .live: return "Live"; case .empty: return "Empty"; case .ready: return "Ready"
        case .waitTrigger: return "Recording"; case .postTrigger: return "Triggered"; case .stored: return "Stored"
        }
    }
}

// MARK: - Camera band: fps, shutter, resolution, EI, trigger position

struct CameraBandView: View {
    @EnvironmentObject var model: CameraModel
    @State private var showTrigger = false
    let openRamp: () -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            fpsTile
            shutterTile
            resolutionTile
            eiTile
            wbTile
            Button { showTrigger = true } label: {
                BandTile(label: "Trigger position", value: triggerValue,
                         sub: String(format: "%.2f s · %.2f s after", seconds(model.preTriggerFrames), seconds(model.postTriggerFrames)))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showTrigger, arrowEdge: .leading) { TriggerPopover() }
        }
        .disabled(!model.connected)
    }

    private var triggerValue: String {
        let cap = max(model.capacityFrames, 1)
        return "\(Int((Double(model.preTriggerFrames) / Double(cap) * 100).rounded()))% before"
    }
    private func seconds(_ frames: Int) -> Double { Double(frames) / Double(max(model.frameRate, 1)) }
    private var shutterDenominator: Int {
        model.shutterAngle > 0 ? Int((Double(model.frameRate) * 360 / model.shutterAngle).rounded()) : 0
    }

    /// The numbers in what was typed: "1/2000 s" → [1, 2000], "2048 x 1080" → [2048, 1080].
    static func numbers(_ t: String) -> [Double] {
        t.replacingOccurrences(of: ",", with: ".").split { !"0123456789.".contains($0) }.compactMap { Double($0) }
    }

    private var fpsTile: some View {
        let maxFps = model.estimatedMaxFPS(width: model.resWidth, height: model.resHeight)
        return TileMenu(field: TileField(prompt: "Frames per second", initial: { "\(model.frameRate)" }) { t in
            if let v = Self.numbers(t).first, v >= 1 { model.applyFrameRate(Int(v.rounded())) }
        }, items: {
            let standard = [24, 25, 30, 48, 50, 60, 96, 100, 120, 150, 200, 240, 300, 360, 500, 750, 1000, 1500, 2000, 3000, 5000]
            return standard.filter { $0 <= maxFps }.map { r in PopItem.item("\(r) fps") { model.applyFrameRate(r) } }
                + [.item("Maximum here (\(maxFps) fps)") { model.applyFrameRate(maxFps) }, .divider,
                   .item("Speed ramp…") { openRamp() }]
        }) { BandTile(label: "Frame rate", value: "\(model.frameRate)", sub: "fps · up to \(maxFps)") }
    }

    private var shutterTile: some View {
        TileMenu(field: TileField(prompt: "Angle (180) or 1/x second (1/2000)", initial: { Self.angle(model.shutterAngle).replacingOccurrences(of: "°", with: "") }) { t in
            let n = Self.numbers(t)
            if t.contains("/"), let d = n.last, d > 0 { model.shutterAngle = min(359, Double(model.frameRate) * 360 / d * (n.count > 1 ? n[0] : 1)) }
            else if let a = n.first, a > 0 { model.shutterAngle = min(359, a) } else { return }
            model.applySettings()
        }, items: {
            [11.25, 22.5, 45.0, 90.0, 120.0, 144.0, 172.8, 180.0, 270.0, 359.0].map { a in
                PopItem.item(Self.angle(a)) { model.shutterAngle = a; model.applySettings() }
            }
        }) { BandTile(label: "Shutter", value: Self.angle(model.shutterAngle), sub: "1/\(shutterDenominator) s") }
    }

    private var resolutionTile: some View {
        TileMenu(field: TileField(prompt: "Width × height (snaps to the sensor grid)", initial: { "\(model.resWidth) x \(model.resHeight)" }) { t in
            let n = Self.numbers(t)
            guard n.count >= 2, n[0] > 0, n[1] > 0 else { return }
            model.resWidth = Int(n[0]); model.resHeight = Int(n[1]); model.applySettings()
        }, items: {
            let all = model.resolutionPresets
            var out: [PopItem] = []
            for (title, w) in [("4K mode", 4096), ("2K mode", 2048), ("Other", 0)] {
                let list = all.filter { w == 0 ? ($0.w != 4096 && $0.w != 2048) : $0.w == w }
                if list.isEmpty { continue }
                out.append(.header(title))
                out += list.map { r in .item(r.label) { model.resWidth = r.w; model.resHeight = r.h; model.applySettings() } }
            }
            return out
        }) {
            BandTile(label: "Resolution", value: "\(model.resWidth)×\(model.resHeight)",
                     sub: model.resWidth == 4096 ? "4K mode" : model.resWidth == 2048 ? "2K mode"
                        : String(format: "%.2f:1", Double(model.resWidth) / Double(max(model.resHeight, 1))))
        }
    }

    @ViewBuilder private var eiTile: some View {
        if model.supportsWBTemp {
            TileMenu(items: {
                [PopItem.header("Clean EI (gain 1.0)")]
                + CameraModel.cleanEILadder.map { ei in .item(model.haveToneCurve(ei) ? "EI \(ei)" : "EI \(ei)  (uncalibrated)") { model.setCleanEI(ei) } }
                + [.header("Gain above EI 1250 (adds noise)"), .item("No gain") { model.setGain(1.0) }]
                + model.gainEIChoices.map { ei in .item(String(format: "EI \(ei)  (%.2f×)", model.gainForEI(ei)), enabled: model.gainUnlocked) { model.setGain(model.gainForEI(ei)) } }
            }) {
                BandTile(label: "EI", value: model.logMode != 0 ? "Log \(model.logMode)" : "\(model.effectiveEI > 0 ? model.effectiveEI : model.cleanEI > 0 ? model.cleanEI : model.baseEI)",
                         sub: model.eiGain > 1.001 ? String(format: "%d + %.2f× gain", model.cleanEI, model.eiGain) : "base \(model.baseEI > 0 ? model.baseEI : 250)")
            }
            .disabled(model.logMode != 0)
        } else if model.baseEI > 0 {
            TileMenu(items: {
                model.eiChoices.map { ei in PopItem.item(ei == model.baseEI ? "EI \(ei)  (native)" : "EI \(ei)") { model.setEI(ei) } }
            }) { BandTile(label: "EI", value: "\(model.currentEI)", sub: "base \(model.baseEI)") }
        }
    }

    /// White balance: type Kelvin, pick a preset, or auto on a spot you click in the picture.
    private var wbTile: some View {
        TileMenu(field: model.supportsWBTemp ? TileField(prompt: "Colour temperature (K)", initial: { model.wbTempK > 0 ? "\(model.wbTempK)" : "5600" }) { t in
            if let k = Self.numbers(t).first, k >= 2000, k <= 11000 { model.setWBTemp(Int((k / 10).rounded()) * 10) }
        } : nil, items: {
            var out: [PopItem] = [.item("Auto: click a grey patch in the picture…") { model.requestWhiteBalance { model.wbPickMode = true } },
                                  .item("Auto: grey card in the centre") { model.requestWhiteBalance { model.cameraWhiteBalance() } }]
            if model.supportsWBTemp {
                out.append(.header("Presets"))
                out += [(2800, "Tungsten warm"), (3200, "Tungsten"), (4300, "Fluorescent"), (5000, "Daylight warm"), (5600, "Daylight"), (6500, "Cloudy"), (7500, "Shade")]
                    .map { k, n in .item("\(k) K  \(n)") { model.setWBTemp(k) } }
            }
            return out
        }) {
            BandTile(label: "White balance", value: model.wbTempK > 0 ? "\(model.wbTempK)K" : "WB",
                     sub: model.wbPickMode ? "click the picture" : model.supportsWBTemp ? "Kelvin · auto" : "auto")
        }
    }

    static func angle(_ a: Double) -> String { a == a.rounded() ? "\(Int(a))°" : String(format: "%g°", a) }
}

/// Trigger position: drag the bar, or Start / Middle / End, or type seconds.
struct TriggerPopover: View {
    @EnvironmentObject var model: CameraModel
    @State private var preText = ""
    @State private var postText = ""

    var body: some View {
        let cap = max(model.capacityFrames, 1), r = Double(max(model.frameRate, 1))
        VStack(alignment: .leading, spacing: 12) {
            Text("Trigger position").font(.headline)
            GeometryReader { geo in
                let pre = CGFloat(model.preTriggerFrames) / CGFloat(cap)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).fill(UI.line)
                    RoundedRectangle(cornerRadius: 6).fill(UI.accent.opacity(0.45)).frame(width: geo.size.width * pre)
                    Capsule().fill(UI.rec).frame(width: 5).offset(x: max(0, min(geo.size.width - 5, geo.size.width * pre - 2.5)))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard geo.size.width > 0 else { return }
                        let f = min(max(v.location.x / geo.size.width, 0), 1)
                        model.postTriggerFrames = cap - Int(f * CGFloat(cap))
                    }
                    .onEnded { _ in model.applySettings() })
            }
            .frame(height: 32)
            HStack {
                Text(String(format: "Before %.2f s · %d fr", Double(model.preTriggerFrames) / r, model.preTriggerFrames))
                Spacer()
                Text(String(format: "After %.2f s · %d fr", Double(model.postTriggerFrames) / r, model.postTriggerFrames))
            }
            .monospacedDigit()
            HStack {
                Button("Start") { set(post: cap) }
                Button("Middle") { set(post: cap / 2) }
                Button("End") { set(post: 0) }
            }
            HStack {
                Text("Seconds before")
                TextField("", text: $preText).frame(width: 70).onSubmit {
                    if let s = Double(preText) { set(post: cap - Int(s * r)) }
                }
                Text("after")
                TextField("", text: $postText).frame(width: 70).onSubmit {
                    if let s = Double(postText) { set(post: Int(s * r)) }
                }
            }
            Text(String(format: "RAM holds %d frames, %.2f s at %d fps.", cap, Double(cap) / r, model.frameRate))
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 420)
        .onAppear { refreshText() }
        .onChange(of: model.postTriggerFrames) { _, _ in refreshText() }
    }

    private func set(post: Int) {
        model.postTriggerFrames = min(max(post, 0), model.capacityFrames)
        model.applySettings()
    }
    private func refreshText() {
        let r = Double(max(model.frameRate, 1))
        preText = String(format: "%.2f", Double(model.preTriggerFrames) / r)
        postText = String(format: "%.2f", Double(model.postTriggerFrames) / r)
    }
}

// MARK: - Right column: record

struct RecordPanel: View {
    @EnvironmentObject var model: CameraModel
    @State private var confirmCapture = false
    @State private var confirmClear = false
    @State private var confirmClearAll = false
    @State private var confirmAbort = false
    @State private var confirmBref = false

    var body: some View {
        VStack(spacing: 8) {
            if let rec = model.activeRecordingCine {
                HStack {
                    Text("● Recording RAM \(rec)").font(.body.weight(.bold)).foregroundStyle(UI.rec)
                    Spacer()
                    Button("Stop & Save") { model.stopAndStore() }.tint(UI.saved).buttonStyle(.borderedProminent)
                    Button("Abort") { confirmAbort = true }
                }
                .frame(height: 30)
            }
            RAMChips().frame(maxWidth: .infinity, alignment: .leading)
            // One big button: Record when nothing is recording, Trigger while it records,
            // Live from playback (as on the iPad).
            let recording = model.activeRecordingCine != nil, target = model.recordTarget
            Button {
                if model.mode != .live { model.goLive() }
                else if recording { model.trigger() }
                else if model.cineUnsaved(target) { confirmCapture = true }
                else { model.capture(target) }
            } label: {
                Label(model.mode != .live ? "Live" : recording ? "Trigger" : "Record RAM \(target)",
                      systemImage: model.mode != .live ? "dot.radiowaves.left.and.right" : recording ? "bolt.fill" : "record.circle")
                    .font(.title2.weight(.bold)).frame(maxWidth: .infinity, minHeight: 48)
            }
            .tint(model.mode != .live ? .cyan : recording ? .orange : UI.rec).buttonStyle(.borderedProminent)
            .keyboardShortcut(.space, modifiers: [])
            .help(model.mode != .live ? "Back to Live  [Space]" : recording ? "Trigger  [Space]" : "Start recording into RAM \(target)  [Space]")
            HStack(spacing: 8) {
                // Live is the big button above while in playback
                Button { model.selectCine(model.selectedCine) } label: { Label("Playback", systemImage: "play.rectangle").frame(maxWidth: .infinity) }
                    .disabled(model.mode == .play || model.cines.first { $0.id == model.selectedCine }?.state != .stored)
                Button { confirmBref = true } label: { Label("Black Ref", systemImage: "circle.lefthalf.filled").frame(maxWidth: .infinity) }
                    .tint(model.blackRefDone ? nil : .orange)
            }
            HStack(spacing: 8) {
                Button(role: .destructive) { confirmClear = true } label: { Label("Clear RAM \(model.selectedCine)", systemImage: "trash").frame(maxWidth: .infinity) }
                    .disabled(model.selectedCine == 0)
                Button(role: .destructive) { confirmClearAll = true } label: { Label("Clear all RAM", systemImage: "trash.slash").frame(maxWidth: .infinity) }
                    .disabled(model.cines.allSatisfy { $0.id == 0 || $0.state == .empty })
            }
        }
        .disabled(!model.connected)
        .controlSize(.large)
        .card()
        .confirmationDialog("Overwrite RAM \(model.recordTarget)?", isPresented: $confirmCapture, titleVisibility: .visible) {
            Button("Record and overwrite", role: .destructive) { model.capture(model.recordTarget) }
        } message: { Text("RAM \(model.recordTarget) is not saved yet. Recording overwrites it.") }
        .confirmationDialog("Erase RAM \(model.selectedCine)?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Erase", role: .destructive) { model.deleteSelectedCine() }
        } message: {
            Text(model.cineUnsaved(model.selectedCine) ? "⚠️ RAM \(model.selectedCine) is not saved yet. Erasing loses it."
                                                       : "RAM \(model.selectedCine) is saved. Erasing removes it from camera RAM.")
        }
        .confirmationDialog("Erase all RAM?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Erase", role: .destructive) { model.clearAllRam() }
        } message: {
            let n = model.unsavedCineCount()
            Text("This erases every partition in RAM." + (n > 0 ? " ⚠️ Not saved yet: \(model.unsavedCineNames). Erasing loses \(n == 1 ? "it" : "them")."
                                                              : " All recorded partitions are already saved."))
        }
        .confirmationDialog("Abort recording RAM \(model.activeRecordingCine ?? 0)?", isPresented: $confirmAbort, titleVisibility: .visible) {
            Button("Abort and erase", role: .destructive) { model.abortRecording() }
        } message: { Text("What this partition has recorded so far is discarded. Stop & Save keeps it.") }
        .alert("Black reference", isPresented: $confirmBref) {
            Button("Run") { model.blackReference() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Cap the lens or close the shutter first.") }
    }
}

// MARK: - Right column: clips (RAM and CineMag)

struct ClipsPanel: View {
    @EnvironmentObject var model: CameraModel
    @EnvironmentObject var cineStation: CineStationModel
    @Environment(\.openWindow) private var openWindow
    @State private var showInfo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Clips").font(.headline)
                Spacer()
                Button { showInfo = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless).help("Clip info and metadata")
                    .popover(isPresented: $showInfo) { ClipInfoPopover() }
                Button { model.refreshMag() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Read the CineMag again")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    let stored = model.cines.filter { $0.id > 0 && $0.state == .stored }
                    if stored.isEmpty && model.magTakes.isEmpty { Text("No clips").foregroundStyle(.secondary) }
                    ForEach(stored) { c in
                        row("RAM \(c.id)", "\(c.lastFrame - c.firstFrame + 1) fr", on: !model.playbackIsMag && model.mode == .play && model.selectedCine == c.id,
                            saved: !model.cineUnsaved(c.id)) { model.selectCine(c.id) }
                    }
                    if !model.magTakes.isEmpty {
                        Text("CineMag").foregroundStyle(.secondary).padding(.top, 4)
                        ForEach(model.magTakes.reversed()) { t in
                            let name = model.takeName(t)
                            row(name.map { "\(t.label) · \($0)" } ?? "Take \(t.label)", "\(t.frames) fr",
                                on: { if case .mag(let i) = model.playbackSource { return i == t.id }; return false }(), saved: true) {
                                model.selectMagTake(t)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 60, maxHeight: 200)
            HStack {
                Button("CineMag…") { openWindow(id: "cinemag-manager") }.disabled(!model.magPresent)
                Button(cineStation.connected ? "CineStation" : "CineStation…") { openWindow(id: "cinestation") }
                Spacer()
                Button("Download all") { model.downloadAllStored() }
                    .disabled(model.queuedDownloads > 0 || !model.cines.contains { $0.state == .stored })
                    .help("Queue every stored partition for download to this Mac")
            }
        }
        .card()
    }

    private func row(_ title: String, _ detail: String, on: Bool, saved: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack {
                Text(title).lineLimit(1)
                if !saved { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).help("Not saved yet") }
                Spacer()
                Text(detail).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(on ? UI.accent.opacity(0.35) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ClipInfoPopover: View {
    @EnvironmentObject var model: CameraModel
    var body: some View {
        Form {
            if let slot = model.cines.first(where: { $0.id == model.selectedCine }) {
                Section("RAM \(slot.id)") {
                    LabeledContent("Frames", value: "\(slot.frameCount)  (\(slot.firstFrame) … \(slot.lastFrame))")
                    LabeledContent("State", value: slot.flags.joined(separator: " "))
                    Button("Read the frame range again") { model.refreshSelectedCineRange() }
                }
            }
            Section("Metadata written with each download") {
                TextField("Client", text: $model.meta.client)
                TextField("Job", text: $model.meta.job)
                TextField("Production", text: $model.meta.production)
                TextField("Director", text: $model.meta.director)
                TextField("DP", text: $model.meta.dp)
                TextField("Operator", text: $model.meta.cameraOp)
                TextField("Lens", text: $model.meta.lens)
                TextField("Focal length", text: $model.meta.focalLength)
                TextField("T-stop", text: $model.meta.aperture)
                TextField("ND / filter", text: $model.meta.ndFilter)
                TextField("Scene", text: $model.meta.scene)
                TextField("Take", text: $model.meta.take)
                TextField("Notes", text: $model.meta.notes)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380, height: 520)
    }
}

// MARK: - Right column: ranges and saving

struct SavePanel: View {
    @EnvironmentObject var model: CameraModel

    var body: some View {
        let ranges = model.currentRanges
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Ranges").font(.headline)
                Spacer()
                Button { model.addRange() } label: { Label("Add", systemImage: "plus") }
                    .disabled(model.playbackIsMag || model.mode != .play)
                    .help("Add the current In→Out as a range  [M]")
            }
            ScrollView {
                VStack(spacing: 2) {
                    if ranges.isEmpty {
                        Text(model.playbackIsMag ? "CineMag take: In / Out only" : "No ranges: mark In and Out, then Add")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(ranges.enumerated()), id: \.element.id) { i, r in
                        let sel = r.id == model.selectedRangeID
                        Button { model.selectRange(r) } label: {
                            HStack(spacing: 6) {
                                Text("R\(i + 1)").font(.body.weight(.bold))
                                Text("\(r.lo) → \(r.hi)").monospacedDigit()
                                Spacer()
                                Text("\(r.frames) fr").monospacedDigit().foregroundStyle(.secondary)
                                if r.savedMac { Image(systemName: "laptopcomputer").foregroundStyle(UI.saved).help("Saved to this Mac") }
                                if r.savedMag { Image(systemName: "internaldrive").foregroundStyle(UI.saved).help("Saved to the CineMag") }
                            }
                            .padding(.horizontal, 8).frame(height: 28)
                            .background((r.saved ? UI.saved : UI.accent).opacity(sel ? 0.6 : (r.saved ? 0.3 : 0.12)),
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .menuHint()
                        .contextMenu { Button("Remove R\(i + 1)", role: .destructive) { model.removeRange(r) } }
                    }
                }
            }
            .frame(minHeight: 40, maxHeight: 160)
            // Save status: progress while a save runs, else the last result. Fixed height.
            VStack(alignment: .leading, spacing: 2) {
                if let p = model.downloadProgress {
                    ProgressView(value: p)
                    HStack {
                        Text("\(Int(p * 100))%  \(model.downloadStatus)").lineLimit(1).monospacedDigit()
                        Spacer()
                        Button { model.cancelDownload() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
                    }
                } else if let m = model.magBusy {
                    Text(m).lineLimit(1)
                } else {
                    Text(model.queuedDownloads > 0 ? "\(model.queuedDownloads) waiting to download"
                         : (model.downloadStatus.isEmpty ? "Nothing saving" : model.downloadStatus))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(height: 40, alignment: .top)
        }
        .card()
    }
}

/// Which ranges to save, where. Saved ranges show their Mac / CineMag marks.
struct SavePicker: View {
    @EnvironmentObject var model: CameraModel
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID> = []

    var body: some View {
        let ranges = model.currentRanges
        VStack(alignment: .leading, spacing: 12) {
            Text("Save RAM \(model.selectedCine)").font(.title2.weight(.bold))
            TextField("Shot name (blank = RAM \(model.selectedCine))", text: $model.shotName)
            if ranges.isEmpty {
                Text("In→Out: \(Int(model.inPoint)) → \(Int(model.outPoint)), \(Int(model.outPoint - model.inPoint) + 1) frames")
            } else {
                ForEach(Array(ranges.enumerated()), id: \.element.id) { i, r in
                    Toggle(isOn: Binding(get: { picked.contains(r.id) }, set: { if $0 { picked.insert(r.id) } else { picked.remove(r.id) } })) {
                        HStack {
                            Text("R\(i + 1)   \(r.lo) → \(r.hi)   \(r.frames) fr").monospacedDigit()
                            if r.savedMac { Label("Mac", systemImage: "laptopcomputer").foregroundStyle(UI.saved) }
                            if r.savedMag { Label("CineMag", systemImage: "internaldrive").foregroundStyle(UI.saved) }
                        }
                    }
                }
                HStack {
                    Button("All") { picked = Set(ranges.map(\.id)) }
                    Button("Not saved yet") { picked = Set(ranges.filter { !$0.saved }.map(\.id)) }
                    Button("None") { picked = [] }
                }
            }
            let frames = ranges.isEmpty ? Int(model.outPoint - model.inPoint) + 1 : ranges.filter { picked.contains($0.id) }.reduce(0) { $0 + $1.frames }
            Text(String(format: "%d frames · about %.1f GB · %@ free", frames,
                        Double(model.estimatedDownloadBytes(frames: frames)) / 1e9, model.freeSpaceString))
                .foregroundStyle(model.downloadWontFit(frames: frames) ? .red : .secondary)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                if model.sdi.isRunning {
                    Button("Record SDI proxy") { model.saveSDIProxy(); dismiss() }
                        .help("Plays In→Out and records the SDI to a .mov on the Desktop")
                }
                if model.magSize > 0 {
                    Button("Save to CineMag") { save(mag: true) }.disabled(!ranges.isEmpty && picked.isEmpty)
                }
                Button("Save to this Mac") { save(mag: false) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ranges.isEmpty && picked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { picked = Set(ranges.filter { !$0.saved }.map(\.id)) }
    }

    private func save(mag: Bool) {
        if model.currentRanges.isEmpty {
            if mag { model.saveToMag() } else { model.downloadSelectedCine() }
        } else {
            model.saveRanges(picked, toMag: mag)
        }
        dismiss()
    }
}

// MARK: - Bottom: timeline and transport

struct TimelineDeck: View {
    @EnvironmentObject var model: CameraModel

    var body: some View {
        VStack(spacing: 8) {
            if model.mode == .live { LiveBufferBar() } else { ClipTimeline() }
            HStack(spacing: 8) {
                Spacer()
                Toggle(isOn: Binding(get: { model.playMode == .allRanges }, set: { model.playMode = $0 ? .allRanges : .range })) {
                    Label("Play all ranges", systemImage: "list.bullet.rectangle")
                }
                .toggleStyle(.button)
                .disabled(model.currentRanges.count < 2)
                Toggle(isOn: $model.loopPlayback) { Label("Loop", systemImage: "repeat") }.toggleStyle(.button)
            }
            .controlSize(.large)
            .frame(height: 32)
        }
        .card()
    }
}

/// Bottom of the right column: jump, play, step, In / Out / ranges, and the shuttle.
struct TransportPanel: View {
    @EnvironmentObject var model: CameraModel
    @State private var askClear = false
    @State private var showPicker = false

    private var jump: String { String(format: "%gs", model.jumpSeconds) }

    var body: some View {
        let back = model.isPlaying && model.playReverse, fwd = model.isPlaying && !model.playReverse
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button("−" + jump) { model.jump(-1) }.help("Back \(jump)")
                Button { model.stepFrame(-1) } label: { Image(systemName: "backward.frame.fill").frame(width: 28, height: 24) }
                    .keyboardShortcut(.leftArrow, modifiers: []).help("Step back  [←]")
                Button { model.shuttle("j") } label: { playLabel(back, reverse: true) }
                    .tint(back ? UI.accent : nil).buttonStyle(.borderedProminent).help("Play backwards  [J]; again for faster")
                Button { model.shuttle("k") } label: { Image(systemName: "pause.fill").frame(width: 32, height: 24) }
                    .help("Pause  [K]")
                Button { model.shuttle("l") } label: { playLabel(fwd, reverse: false) }
                    .tint(fwd ? UI.accent : nil).buttonStyle(.borderedProminent).help("Play  [L]; again for faster")
                Button { model.stepFrame(1) } label: { Image(systemName: "forward.frame.fill").frame(width: 28, height: 24) }
                    .keyboardShortcut(.rightArrow, modifiers: []).help("Step forward  [→]")
                Button("+" + jump) { model.jump(1) }.help("Forward \(jump)")
            }
            HStack(spacing: 6) {
                Button { model.markIn() } label: { Text("In").frame(maxWidth: .infinity) }.keyboardShortcut("i", modifiers: []).help("Mark In  [I]")
                Button { model.markOut() } label: { Text("Out").frame(maxWidth: .infinity) }.keyboardShortcut("o", modifiers: []).help("Mark Out  [O]")
                Button { model.addRange() } label: { Text("Add Range").frame(maxWidth: .infinity) }
                    .keyboardShortcut("m", modifiers: []).disabled(model.playbackIsMag).help("Add the current In→Out as a range  [M]")
                Button { askClear = true } label: { Text("Clear…").frame(maxWidth: .infinity) }
            }
            ShuttleBar()
            let busy = model.magBusy != nil || model.magSavingCine != nil || model.downloadProgress != nil
            let canSave = model.canSaveDeckClip && !busy
            HStack(spacing: 6) {
                Button { save(mag: false) } label: { Label("Save to Mac", systemImage: "laptopcomputer").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).disabled(!canSave)
                    .help("Save In→Out, or pick ranges when there are several")
                if model.magSize > 0 {
                    Button { save(mag: true) } label: { Label("Save to CineMag", systemImage: "internaldrive").frame(maxWidth: .infinity) }
                        .disabled(!canSave)
                }
            }
            // Hidden: P plays/pauses in the play mode; J K L shuttle.
            Group {
                Button("") { model.isPlaying ? model.stopPlayback() : model.startPlayback() }.keyboardShortcut("p", modifiers: [])
                Button("") { model.shuttle("j") }.keyboardShortcut("j", modifiers: [])
                Button("") { model.shuttle("k") }.keyboardShortcut("k", modifiers: [])
                Button("") { model.shuttle("l") }.keyboardShortcut("l", modifiers: [])
            }
            .frame(width: 0, height: 0).opacity(0)
        }
        .controlSize(.large)
        .disabled(model.mode != .play)
        .card()
        .sheet(isPresented: $showPicker) { SavePicker() }
        .confirmationDialog("Clear", isPresented: $askClear, titleVisibility: .visible) {
            if model.currentRanges.count <= 1 {
                Button(model.currentRanges.isEmpty ? "Clear In and Out" : "Delete the range", role: .destructive) { model.clearAllRanges() }
            } else {
                if model.selectedRangeID != nil { Button("Current range", role: .destructive) { model.clearCurrentRange() } }
                Button("All \(model.currentRanges.count) ranges", role: .destructive) { model.clearAllRanges() }
            }
        }
    }

    private func save(mag: Bool) {
        if model.currentRanges.count > 1 { showPicker = true }
        else if mag { model.saveRangesToMag() }
        else { model.saveRangesToMac() }
    }

    private func playLabel(_ on: Bool, reverse: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill").scaleEffect(x: reverse ? -1 : 1)
            if on && model.playbackSpeed != 1 { Text(String(format: "%g×", model.playbackSpeed)).monospacedDigit() }
        }
        .frame(minWidth: 40, minHeight: 24)
    }
}

/// Live: the partition around the trigger, filling while it records. Drag the red trigger
/// to move it, drag the green flag to set where auto-play starts.
struct LiveBufferBar: View {
    @EnvironmentObject var model: CameraModel
    @State private var drag: Drag?
    enum Drag { case start, trigger }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let f = filled(ctx.date), r = Double(max(model.frameRate, 1))
            VStack(spacing: 6) {
                HStack {
                    Text("LIVE").font(.title3.weight(.heavy)).foregroundStyle(UI.rec)
                    Text(model.armedAt == nil ? "Not recording"
                         : model.triggeredAt == nil ? "Buffer \(f.pre) / \(model.preTriggerFrames) fr"
                         : "After trigger \(f.post) / \(model.postTriggerFrames) fr")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "Before %.2f s · after %.2f s", Double(model.preTriggerFrames) / r, Double(model.postTriggerFrames) / r))
                        .monospacedDigit().foregroundStyle(UI.rec)
                    Text("Auto-play starts at \(Int((model.playStartPct * 100).rounded()))%")
                        .foregroundStyle(model.autoPlayEnabled ? UI.start : .secondary).monospacedDigit()
                }
                .frame(height: 24)
                bar(f)
            }
        }
    }

    private func filled(_ now: Date) -> (pre: Int, post: Int) {
        let r = Double(max(model.frameRate, 1))
        guard let a = model.armedAt else { return (0, 0) }
        if let t = model.triggeredAt {
            return (min(model.preTriggerFrames, Int(t.timeIntervalSince(a) * r)), min(model.postTriggerFrames, Int(now.timeIntervalSince(t) * r)))
        }
        return (min(model.preTriggerFrames, Int(now.timeIntervalSince(a) * r)), 0)
    }

    private func bar(_ f: (pre: Int, post: Int)) -> some View {
        GeometryReader { g in
            let w = g.size.width, lo = -model.preTriggerFrames, hi = max(model.postTriggerFrames, lo + 1)
            let x = { (fr: Int) -> CGFloat in w * CGFloat(Double(fr - lo) / Double(hi - lo)) }
            let startX = w * CGFloat(min(1, max(0, model.playStartPct)))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(UI.line)
                RoundedRectangle(cornerRadius: 5).fill(UI.accent.opacity(0.45))
                    .frame(width: max(0, x(lo + f.pre) - x(lo))).offset(x: x(lo))
                RoundedRectangle(cornerRadius: 5).fill(UI.accent.opacity(0.45))
                    .frame(width: max(0, x(f.post) - x(0))).offset(x: x(0))
                Rectangle().fill(UI.rec).frame(width: 4).offset(x: x(0) - 2)
                TriggerFlag().offset(x: min(max(0, x(0) - 13), w - 26), y: -16)
                Rectangle().fill(UI.start).frame(width: 3).offset(x: startX - 1.5)
                StartFlag(pct: model.playStartPct).offset(x: min(max(0, startX - 24), w - 48), y: -16)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if drag == nil { drag = abs(v.startLocation.x - startX) < 24 ? .start : abs(v.startLocation.x - x(0)) < 24 ? .trigger : nil }
                    let px = min(max(0, v.location.x), w)
                    switch drag {
                    case .start: model.playStartPct = Double(px / w)
                    case .trigger: model.postTriggerFrames = Int((Double(model.capacityFrames) * Double(1 - px / w)).rounded())
                    case nil: break
                    }
                }
                .onEnded { _ in
                    if drag == .trigger { model.applySettings() }
                    drag = nil
                })
        }
        .frame(height: 30)
        .padding(.top, 16)
    }
}

/// Playback: the clip, its ranges (green once saved), In/Out, the trigger (frame 0) and the playhead.
struct ClipTimeline: View {
    @EnvironmentObject var model: CameraModel

    var body: some View {
        let (lo, hi) = model.playbackRange
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.playbackSourceLabel).font(.headline).foregroundStyle(.secondary)
                Text("\(Int(model.playFrame))").font(UI.readout(24))
                Text("fr").foregroundStyle(.secondary)
                Text(time(model.playFrame - lo)).font(UI.readout(20))
                Text(String(format: "at %g fps", (model.playbackFPS * 100).rounded() / 100)).foregroundStyle(.secondary)
                Spacer()
                Text("In \(Int(model.inPoint))").font(UI.readout(17)).foregroundStyle(.yellow)
                Text("\(Int(model.outPoint - model.inPoint) + 1) fr · \(time(model.outPoint - model.inPoint + 1))").font(UI.readout(17))
                    .foregroundStyle(.secondary)
                Text("Out \(Int(model.outPoint))").font(UI.readout(17)).foregroundStyle(.yellow)
            }
            .frame(height: 28)
            bar(lo, hi)
        }
    }

    private func time(_ frames: Double) -> String {
        let t = frames / max(model.playbackFPS, 1)
        return t < 60 ? String(format: "%.2f s", t) : String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }

    private func bar(_ lo: Double, _ hi: Double) -> some View {
        let span = max(hi - lo, 1)
        return GeometryReader { geo in
            let w = geo.size.width
            let x: (Double) -> CGFloat = { v in
                guard w > 0 else { return 0 }
                let f = CGFloat((v - lo) / span) * w
                return f.isFinite ? min(max(f, 0), w) : 0
            }
            let frameAt: (CGFloat) -> Double = { px in lo + Double(min(max(px / max(w, 1), 0), 1)) * span }
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(UI.line)
                ForEach(model.currentRanges) { r in
                    RoundedRectangle(cornerRadius: 4).fill((r.saved ? UI.saved : UI.accent).opacity(r.id == model.selectedRangeID ? 0.85 : 0.45))
                        .frame(width: max(4, x(Double(r.hi)) - x(Double(r.lo)))).offset(x: x(Double(r.lo)))
                }
                Rectangle().fill(.yellow.opacity(0.7)).frame(width: max(2, x(model.outPoint) - x(model.inPoint)), height: 5)
                    .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 3).offset(x: x(model.inPoint))
                if lo <= 0 && 0 <= hi {
                    Rectangle().fill(UI.rec).frame(width: 3).offset(x: x(0) - 1.5)
                    TriggerFlag().frame(maxHeight: .infinity, alignment: .top).offset(x: min(max(0, x(0) - 13), w - 26), y: -18)
                }
                // where auto-play starts in this clip
                let sx = x(lo + span * min(1, max(0, model.playStartPct)))
                Rectangle().fill(UI.start.opacity(0.8)).frame(width: 2).offset(x: sx - 1)
                StartFlag(pct: model.playStartPct).frame(maxHeight: .infinity, alignment: .top).offset(x: min(max(0, sx - 24), w - 48), y: -18)
                handle(x(model.inPoint)) { v in model.inPoint = min(frameAt(v), model.outPoint) }
                handle(x(model.outPoint)) { v in model.outPoint = max(frameAt(v), model.inPoint) }
                Capsule().fill(.white).frame(width: 4).offset(x: min(max(0, x(model.playFrame) - 2), w - 4))
            }
            .coordinateSpace(name: "clipbar")
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    model.isScrubbing = true
                    let f = frameAt(v.location.x)
                    model.playFrame = f
                    model.liveScrub(to: Int(f))
                }
                .onEnded { v in
                    model.scrub(to: Int(model.playFrame))
                    model.isScrubbing = false
                    // A click on another range selects it.
                    if abs(v.translation.width) < 4 {
                        let f = Int(frameAt(v.location.x))
                        if let r = model.currentRanges.first(where: { $0.lo <= f && f <= $0.hi }), r.id != model.selectedRangeID { model.selectRange(r) }
                    }
                })
            .menuHint()
            .contextMenu {
                let f = Int(model.playFrame)
                Button("Mark In at frame \(f)") { model.markIn() }
                Button("Mark Out at frame \(f)") { model.markOut() }
                if model.canSaveDeckClip {
                    Divider()
                    Button(model.saveDeckDestinationLabel) { model.saveInOutSmart() }
                }
            }
        }
        .frame(height: 40)
        .padding(.top, 18)   // room for the flags
    }

    /// Gold In / Out handle with a wide grab area.
    private func handle(_ at: CGFloat, _ move: @escaping (CGFloat) -> Void) -> some View {
        Capsule().fill(.yellow).frame(width: 5, height: 40).frame(width: 16, height: 40)
            .contentShape(Rectangle()).offset(x: at - 8)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("clipbar")).onChanged { v in move(v.location.x) })
    }
}

/// Spring shuttle: drag left or right for faster playback that way; let go and it returns.
struct ShuttleBar: View {
    @EnvironmentObject var model: CameraModel
    @State private var offset: CGFloat = 0
    @State private var position = 0
    @State private var grabbed = false

    var body: some View {
        GeometryReader { g in
            let half = g.size.width / 2 - 50
            let steps = max(1, model.shuttleSteps.count)
            ZStack {
                Capsule().fill(UI.line)
                HStack {
                    Image(systemName: "backward.fill"); Text("Shuttle")
                    Spacer()
                    Text("Shuttle"); Image(systemName: "forward.fill")
                }
                .padding(.horizontal, 16).foregroundStyle(.secondary)
                Capsule().fill(position == 0 ? Color.white.opacity(0.85) : UI.accent)
                    .frame(width: 100, height: 26)
                    .overlay(Text(label).font(.body.weight(.bold)).monospacedDigit().foregroundStyle(position == 0 ? .black : .white))
                    .offset(x: offset)
                    .gesture(DragGesture()
                        .onChanged { v in
                            if !grabbed { grabbed = true; model.shuttleGrab() }
                            offset = min(half, max(-half, v.translation.width))
                            let p = Int((offset / max(half, 1) * CGFloat(steps)).rounded(.towardZero))
                            let k = offset == 0 ? 0 : (p == 0 ? (offset > 0 ? 1 : -1) : p)
                            if k != position { position = k; model.shuttle(position: k) }
                        }
                        .onEnded { _ in
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { offset = 0 }
                            position = 0; grabbed = false
                            model.shuttleRelease()
                        })
            }
        }
        .frame(height: 32)
    }

    private var label: String {
        guard position != 0, !model.shuttleSteps.isEmpty else { return "‖" }
        let s = model.shuttleSteps[min(abs(position), model.shuttleSteps.count) - 1]
        return (position < 0 ? "◀ " : "") + "\(s)×" + (position > 0 ? " ▶" : "")
    }
}

/// The trigger's flag: a red dot in a black box, on top of the trigger line.
struct TriggerFlag: View {
    var body: some View {
        Circle().fill(UI.rec).frame(width: 10, height: 10)
            .frame(width: 26, height: 20)
            .background(.black, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(UI.rec, lineWidth: 1.5))
            .help("Trigger")
    }
}

/// The green flag: where playback starts after Live.
struct StartFlag: View {
    let pct: Double
    var body: some View {
        Text("\(Int((pct * 100).rounded()))%").font(.body.weight(.bold)).monospacedDigit().foregroundStyle(.black)
            .frame(width: 48, height: 20).background(UI.start, in: RoundedRectangle(cornerRadius: 5))
            .help("Playback starts here after Live")
    }
}
