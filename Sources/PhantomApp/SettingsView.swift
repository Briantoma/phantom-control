import SwiftUI
import AVFoundation
import PhantomCore

/// Settings window (⌘,): everything that is set once and left, out of the main window.
struct SettingsView: View {
    @EnvironmentObject var model: CameraModel
    var body: some View {
        TabView {
            CameraSettings().tabItem { Label("Camera", systemImage: "camera") }
            RecordingSettings().tabItem { Label("Recording & Saving", systemImage: "square.and.arrow.down") }
            DisplaySettings(monitor: model.monitor).tabItem { Label("Display", systemImage: "display") }
            LookSettings().tabItem { Label("Look", systemImage: "camera.filters") }
            PlaybackSettings().tabItem { Label("Playback", systemImage: "play.rectangle") }
            RemoteSettings().tabItem { Label("Remote & Panels", systemImage: "dot.radiowaves.left.and.right") }
        }
        .frame(width: 640, height: 640)
        .preferredColorScheme(.dark)
        // Esc closes Settings
        .background { Button("") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut(.cancelAction).opacity(0) }
    }
}

/// Secondary explanation under a setting; 13 pt like everything else.
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Camera

struct CameraSettings: View {
    @EnvironmentObject var model: CameraModel
    @State private var newIP = ""
    @State private var showSyncHelp = false
    @State private var pendingPartitions: Int?
    @State private var presetName = ""

    var body: some View {
        Form {
            Section("Cameras") {
                ForEach(model.knownCameraIPs, id: \.self) { ip in
                    HStack {
                        Text(ip).monospacedDigit()
                        if model.connected && model.host == ip { Text("connected").foregroundStyle(.green) }
                        Spacer()
                        Button("Connect") { model.host = ip; model.connect() }
                            .disabled(model.connected && model.host == ip)
                        Button(role: .destructive) { model.knownCameraIPs.removeAll { $0 == ip } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("Add camera IP", text: $newIP).onSubmit(addIP)
                    Button("Add", action: addIP).disabled(newIP.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack {
                    Button("Search the network") { model.discoverAndConnect() }
                    Button("Demo camera") { model.connectDemoCamera() }
                    Spacer()
                    if model.connected { Button("Disconnect", role: .destructive) { model.disconnect() } }
                }
                Note("The app tries these addresses and a network broadcast on launch.")
            }

            Section("SDI video system and playback rate") {
                Picker("Playback rate", selection: Binding(get: { model.currentVideoSystem },
                                                           set: { model.setVideoSystem($0) })) {
                    if !model.videoSystemOptions.contains(where: { $0.id == model.currentVideoSystem }) {
                        Text(CameraModel.videoSystemRateLabel(model.currentVideoSystem)).tag(model.currentVideoSystem)
                    }
                    ForEach(model.videoSystemOptions) { o in
                        Text(CameraModel.videoSystemRateLabel(o.id) + (o.clean ? "" : "  (can bounce on USB capture)")).tag(o.id)
                    }
                }
                .disabled(!model.connected)
                Note("Sets the camera's SDI output. Its rate is the playback clock for jumps and times. Only the systems this camera supports are listed; connecting never changes it.")
            }

            Section {
                Picker("Sync source", selection: Binding(get: { model.syncMode }, set: { model.setSyncMode($0) })) {
                    ForEach(CameraModel.SyncMode.allCases) { Text($0.label).tag($0) }
                }
                if model.syncMode != .internalClock {
                    Label(model.genlockLocked ? "Locked to \(model.syncMode.short)" : "No lock: check the \(model.syncMode.short) signal",
                          systemImage: "circle.fill")
                        .foregroundStyle(model.genlockLocked ? .green : .orange)
                }
                Picker("Timecode format", selection: Binding(get: { model.tcMode }, set: { model.setTCMode($0) })) {
                    Text("IRIG").tag(0); Text("SMPTE").tag(1)
                }
                .pickerStyle(.segmented)
                Toggle("Set timecode to time of day on connect", isOn: $model.syncTCOnConnect)
                Picker("Time zone", selection: Binding(get: { model.tcTimeZoneID },
                                                       set: { model.tcTimeZoneID = $0
                                                              if model.connected { model.syncTimecodeToTimeOfDay() } })) {
                    Text("Match this Mac").tag("")
                    ForEach(Self.zones, id: \.1) { Text($0.0).tag($0.1) }
                }
                Button("Set timecode to time of day now") { model.syncTimecodeToTimeOfDay() }
            } header: {
                HStack {
                    Text("Genlock and timecode")
                    Button { showSyncHelp = true } label: { Image(systemName: "questionmark.circle") }
                        .buttonStyle(.borderless)
                        .popover(isPresented: $showSyncHelp) { SyncHelp() }
                }
            }
            .onAppear { if model.connected { model.refreshGenlock() } }

            Section("Black reference") {
                Toggle("Remind me to run a black reference", isOn: $model.brefRemindEnabled)
                Stepper("Every \(model.brefRemindMinutes) minutes", value: $model.brefRemindMinutes, in: 5...240, step: 5)
                    .disabled(!model.brefRemindEnabled)
                Note("The Flex 2K drifts with temperature; the VEO and Flex 4K hold their calibration much longer. After a frame-rate change the app always asks for a new black reference.")
            }

            Section("Sensor and RAM") {
                Toggle("HQ mode (cleaner image, lower maximum frame rate)", isOn: $model.hqMode)
                    .onChange(of: model.hqMode) { _, _ in model.settingsEdited() }
                Toggle("Apply settings to all empty partitions", isOn: $model.applyToAllCines)
                if model.supportsDark {
                    Toggle("Internal shutter closed", isOn: Binding(get: { model.shutterClosed }, set: { _ in model.toggleShutterClosed() }))
                }
                if model.supportsQuiet {
                    Toggle("Quiet fan", isOn: Binding(get: { model.quietMode }, set: { _ in model.toggleQuiet() }))
                }
                Picker("Partitions", selection: Binding(get: { model.partitionCount }, set: { pendingPartitions = $0 })) {
                    ForEach([1, 2, 3, 4, 6, 8, 12, 16, 24, 32], id: \.self) { Text("\($0)").tag($0) }
                    if ![1, 2, 3, 4, 6, 8, 12, 16, 24, 32].contains(model.partitionCount) {
                        Text("\(model.partitionCount)").tag(model.partitionCount)
                    }
                }
                .disabled(!model.connected)
            }
            .confirmationDialog("Erase RAM and set \(pendingPartitions ?? 0) partitions?",
                                isPresented: Binding(get: { pendingPartitions != nil }, set: { if !$0 { pendingPartitions = nil } }),
                                titleVisibility: .visible) {
                Button("Erase", role: .destructive) { if let n = pendingPartitions { model.setPartitions(n) } }
            } message: {
                Text(model.unsavedCineCount() > 0 ? "Not saved yet: \(model.unsavedCineNames). Erasing loses them."
                                                  : "Every clip in RAM is erased.")
            }

            Section("Presets") {
                ForEach(model.presets) { p in
                    HStack {
                        Text("\(p.name)  ·  \(p.width)×\(p.height) at \(p.rate) fps")
                        Spacer()
                        Button("Apply") { model.apply(preset: p) }.disabled(!model.connected)
                        Button(role: .destructive) { model.presets.removeAll { $0.id == p.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("Name for the current settings", text: $presetName)
                    Button("Save") { model.saveCurrentAsPreset(named: presetName); presetName = "" }
                        .disabled(presetName.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func addIP() {
        let ip = newIP.trimmingCharacters(in: .whitespaces)
        if !ip.isEmpty, !model.knownCameraIPs.contains(ip) { model.knownCameraIPs.append(ip) }
        newIP = ""
    }

    static let zones = [("Los Angeles · PT", "America/Los_Angeles"), ("Denver · MT", "America/Denver"),
                        ("Chicago · CT", "America/Chicago"), ("New York · ET", "America/New_York"), ("UTC", "UTC"),
                        ("London", "Europe/London"), ("Paris · CET", "Europe/Paris"), ("Tokyo · JST", "Asia/Tokyo"),
                        ("Sydney · AET", "Australia/Sydney"), ("Honolulu · HT", "Pacific/Honolulu")]
}

struct SyncHelp: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Phantom sync and genlock").font(.headline)
                Text("The VEO has no genlock input. Its only sync line is F-Sync on the capture cable: a pulse per frame, not a tri-level or black-burst reference.")
                Text("Internal: the camera's own clock. External (F-Sync): a frame pulse sets the rate; use it to gang Phantoms, one master and the others slaves. IRIG: an IRIG-B timecode drives the rate (multiples of 100 fps). Lock to Video: the rate follows the SDI output rate.")
                Text("A sync generator's tri-level or black burst cannot drive F-Sync directly: feed IRIG-B and use IRIG, or convert the reference to a per-frame pulse.")
            }
            .padding(16).frame(width: 380)
        }
        .frame(maxHeight: 420)
    }
}

// MARK: - Recording & Saving

struct RecordingSettings: View {
    @EnvironmentObject var model: CameraModel
    @State private var showPackingHelp = false

    var body: some View {
        Form {
            Section("After each trigger") {
                Toggle("Auto-save to this Mac (downloads, then re-arms the partition)", isOn: $model.autoSaveTriggered)
                Toggle("Auto-save to the CineMag", isOn: $model.autoSaveToMag)
                    .disabled(!model.magPresent)
                Picker("After a CineMag save", selection: $model.magSaveKeepsRAM) {
                    Text("Clear RAM and re-arm").tag(false)
                    Text("Keep the clip in RAM too").tag(true)
                }
                .disabled(!model.magPresent)
                Toggle("Continuous recording to the CineMag (the camera saves and re-arms by itself)", isOn: $model.autoSaveMagRestart)
                    .disabled(!model.magPresent)
                if !model.magPresent { Note("No CineMag in this camera: the CineMag options are off.") }
            }

            Section("Downloads to this Mac") {
                TextField("Project", text: $model.projectName)
                HStack {
                    Text("Folder")
                    Text(model.saveFolderPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { model.chooseSaveFolder() }
                }
                HStack {
                    Picker("Packing", selection: $model.downloadPacking) {
                        ForEach(CameraModel.DownloadPacking.allCases) { Text($0.label).tag($0) }
                    }
                    Button { showPackingHelp = true } label: { Image(systemName: "questionmark.circle") }
                        .buttonStyle(.borderless)
                        .popover(isPresented: $showPackingHelp) {
                            Text("Auto picks the fastest complete format: 10-bit packed over 10 GbE, full 12-bit over 1 GbE. 10-bit packed (P10) is the camera's native compact format. 12-bit (16-bit file) is the full sensor data, largest and slowest.")
                                .padding(14).frame(width: 340)
                        }
                }
                Toggle("Verify downloads (MD5 checksum)", isOn: $model.verifyDownloads)
                Toggle(".xml and .mhl sidecars", isOn: $model.writeSidecars)
                Toggle("Record an SDI proxy (.mov) while downloading", isOn: $model.proxyOnDownload)
                    .disabled(!model.sdi.isRunning)
                Toggle("Name CineMag downloads after the iPad's take names", isOn: $model.nameDownloadsFromTakeNames)
            }

            Section("10G fast downloads") {
                let st = model.tenGigStatus
                Label(st?.summary ?? "Not checked yet.",
                      systemImage: st?.fastPathReady == true ? "bolt.horizontal.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(st?.fastPathReady == true ? .green : .orange)
                HStack {
                    if let st, !st.bpfAvailable {
                        Button("Turn on fast downloads…") { if TenGigEnabler.enable() { model.refreshTenGigStatus() } }
                    }
                    if TenGigEnabler.isInstalled, let st, st.bpfAvailable {
                        Button("Turn off fast downloads…") { if TenGigEnabler.disable() { model.refreshTenGigStatus() } }
                    }
                    Spacer()
                    Button("Check again") { model.refreshTenGigStatus() }
                }
                LabeledContent("Download speed limit") {
                    Slider(value: $model.downloadThrottle, in: 5...100, step: 5).frame(width: 220)
                    Text(model.downloadThrottle >= 100 ? "Full" : "\(Int(model.downloadThrottle))%").monospacedDigit().frame(width: 44)
                }
                Note("Leave it on Full; lower it only if a 10G download reports lost packets.")
            }
            .onAppear { model.refreshTenGigStatus() }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Display

struct DisplaySettings: View {
    @EnvironmentObject var model: CameraModel
    @ObservedObject var monitor: SDIProcessor
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Viewer source") {
                Picker("Show", selection: Binding(get: { model.viewerSource },
                                                  set: { model.viewerSourceUserSet = true; model.viewerSource = $0
                                                         if $0 == .sdi { model.sdi.requestAccessAndStart() } else { model.sdi.stop() } })) {
                    ForEach(CameraModel.ViewerSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.viewerSource == .sdi {
                    Picker("Capture device", selection: Binding(get: { model.sdi.selectedDeviceID ?? "" },
                                                                set: { model.sdi.select(deviceID: $0) })) {
                        ForEach(model.sdi.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                    HStack {
                        Circle().fill(model.sdi.isLive ? .green : (model.sdi.isRunning ? .yellow : .orange)).frame(width: 8, height: 8)
                        Text(model.sdi.statusMessage).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button("Rescan") { model.sdi.refreshDevices(); model.sdi.requestAccessAndStart() }
                        Button("Reconnect") { model.sdi.forceReconnect() }
                        Button("Release") { model.sdi.stop() }.disabled(!model.sdi.isRunning)
                    }
                    if !model.sdi.authorized && AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                        Button("Open camera privacy settings") { model.sdi.openPrivacySettings() }
                    }
                } else {
                    Picker("Ethernet feed", selection: $model.feedMode) {
                        ForEach(CameraModel.FeedMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Match the SDI colour (camera white balance and gamma)", isOn: $model.matchSDI)
                    Note("The Ethernet feed is a raw preview for framing and focus; its colour is close, not calibrated. Recordings are unaffected.")
                }
            }

            Section("SDI frameline (drawn by the camera on its SDI out)") {
                let a = model.prodArea
                HStack {
                    ForEach([("2.39", 2.39), ("1.85", 1.85), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16), ("4:3", 4.0 / 3)], id: \.0) { n, r in
                        Button(n) { model.fitFrameline(r) }
                    }
                    Spacer()
                    Button("Off") { var b = a; b.on = false; model.setFrameline(b) }.disabled(!a.on)
                }
                .disabled(!model.connected)
                LabeledContent("Size") { Text("\(a.w) × \(a.h) px").monospacedDigit() }
                LabeledContent("Position (top left)") { Text("\(a.x), \(a.y) px").monospacedDigit() }
                HStack {
                    Text("Move")
                    Spacer()
                    Button { model.nudgeFrameline(dx: -8, dy: 0) } label: { Image(systemName: "arrow.left") }
                    Button { model.nudgeFrameline(dx: 8, dy: 0) } label: { Image(systemName: "arrow.right") }
                    Button { model.nudgeFrameline(dx: 0, dy: -8) } label: { Image(systemName: "arrow.up") }
                    Button { model.nudgeFrameline(dx: 0, dy: 8) } label: { Image(systemName: "arrow.down") }
                    Button("Centre") { var b = a; b.x = (model.resWidth - a.w) / 2; b.y = (model.resHeight - a.h) / 2; model.setFrameline(b) }
                }
                .disabled(!a.on || !model.connected)
                Note("One frameline at a time, shared with the iPad: the last one set wins. The Video Out window shows it too.")
            }

            Section("Mac guides (this screen only)") {
                Toggle("Show guides", isOn: $model.guidesVisible)
                Button("Edit guides…") { openWindow(id: "frame-guides") }
                Toggle("Grid", isOn: $model.showGrid)
                Stepper("Columns: \(model.gridColumns)", value: $model.gridColumns, in: 1...12)
                Stepper("Rows: \(model.gridRows)", value: $model.gridRows, in: 1...12)
                Toggle("Centre crosshair", isOn: $model.gridCrosshair)
                Picker("Grid colour", selection: $model.gridColorName) {
                    ForEach(CameraModel.gridColors.map(\.0), id: \.self) { Text($0.capitalized).tag($0) }
                }
                LabeledContent("Grid opacity") { Slider(value: $model.gridOpacity, in: 0.05...1).frame(width: 220) }
            }

            Section("Geometry (this screen and Video Out)") {
                Toggle("Flip horizontally (flop)", isOn: $monitor.tools.flipH)
                Toggle("Flip vertically (flip)", isOn: $monitor.tools.flipV)
                Toggle("Invert", isOn: $monitor.tools.invert)
                Picker("Rotate", selection: Binding(get: { monitor.tools.rotate },
                                                    set: { monitor.tools.rotate = $0; ExportRotation.current = $0 })) {
                    Text("Off").tag(0); Text("90° clockwise").tag(90); Text("90° counter-clockwise").tag(270)
                }
                Picker("Anamorphic desqueeze", selection: $monitor.tools.anamorphic) {
                    Text("Off").tag(1.0)
                    ForEach([1.33, 1.5, 1.8, 2.0], id: \.self) { Text(String(format: "%.2f×", $0)).tag($0) }
                }
            }

            Section("LUT") {
                HStack {
                    Text(monitor.tools.lutName.isEmpty ? "No LUT" : monitor.tools.lutName).foregroundStyle(.secondary)
                    Spacer()
                    Button("Load .cube…") { model.chooseLUT() }
                    if !monitor.tools.lutName.isEmpty { Button("Clear", role: .destructive) { monitor.clearLUT() } }
                }
            }

            Section("Exposure tools") {
                Picker("False colour scale", selection: $monitor.tools.falseColorMode) {
                    ForEach(SDIProcessor.falseColorModes, id: \.id) { Text($0.name).tag($0.id) }
                }
                Toggle("False colour legend", isOn: $monitor.tools.showLegend)
                LabeledContent("Zebra level") {
                    Slider(value: $monitor.tools.zebraLevel, in: 0.5...1.0).frame(width: 220)
                    Text("\(Int(monitor.tools.zebraLevel * 100))%").monospacedDigit().frame(width: 44)
                }
                LabeledContent("Focus peaking sensitivity") {
                    Slider(value: Binding(get: { (0.5 - monitor.tools.peakingThreshold) / 0.35 },
                                          set: { monitor.tools.peakingThreshold = 0.5 - $0 * 0.35 }), in: 0...1).frame(width: 220)
                }
                Picker("Focus peaking colour", selection: $monitor.tools.peakingColor) {
                    ForEach(["red", "yellow", "green", "blue"], id: \.self) { Text($0.capitalized).tag($0) }
                }
                Picker("Scopes position", selection: $monitor.scopeCorner) {
                    Text("Top left").tag(0); Text("Top right").tag(1); Text("Bottom left").tag(2); Text("Bottom right").tag(3)
                }
                LabeledContent("Scopes size") { Slider(value: $monitor.scopeScale, in: 0.6...1.8).frame(width: 220) }
                Toggle("Scopes on a light background", isOn: $monitor.scopeLightBG)
            }

            Section("Ethernet viewer picture (this screen only)") {
                Button("Auto") { model.autoTunePreview() }
                tune("Black", $model.previewBlack, 0...0.6)
                tune("White", $model.previewWhite, 0.4...1)
                tune("Contrast", $model.previewContrast, 1...2.5)
                tune("Saturation", $model.previewSaturation, 1...2)
                tune("White balance red", $model.wbRed, 0.5...3)
                tune("White balance blue", $model.wbBlue, 0.5...3)
                tune("Gain", $model.gain, 0.5...4)
            }

            Section("Video Out window and phone feed") {
                Toggle("Show Mac guides and grid on Video Out", isOn: $model.videoOutOverlays)
                LabeledContent("Phone and iPad feed quality") {
                    Slider(value: $model.streamBitrateMbps, in: 2...25, step: 1).frame(width: 220)
                    Text(model.streamBitrateMbps >= 25 ? "Max" : "\(Int(model.streamBitrateMbps)) Mbps").monospacedDigit().frame(width: 70)
                }
                Button("Open Video Out window") { openWindow(id: "video-output") }
            }
        }
        .formStyle(.grouped)
    }

    private func tune(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledContent(label) {
            Slider(value: value, in: range).frame(width: 220)
                .onChange(of: value.wrappedValue) { _, _ in model.rerenderLastFrame() }
            Text(String(format: "%.2f", value.wrappedValue)).monospacedDigit().frame(width: 44)
        }
    }
}

// MARK: - Look

struct LookSettings: View {
    @EnvironmentObject var model: CameraModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Tone (SDI output)") {
                HStack {
                    Button("Linear") { model.setTone(0) }
                    if !model.supportsWBTemp {
                        Button("Medium") { model.setTone(1) }
                        Button("Strong") { model.setTone(2) }
                        Button("Highs") { model.setTone(3) }
                    }
                }
                if model.supportsLog {
                    Picker("Log", selection: Binding(get: { model.logMode }, set: { model.setLogMode($0) })) {
                        Text("Off").tag(0); Text("Log 1").tag(1); Text("Log 2").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                if model.supportsWBTemp {
                    HStack {
                        Text("White balance")
                        Spacer()
                        ForEach([3200, 4300, 5500, 6500, 7500], id: \.self) { k in Button("\(k) K") { model.setWBTemp(k) } }
                    }
                }
                Button("Image tools (gamma, saturation, pedestal…)") { openWindow(id: "image-tools") }
            }
            .disabled(!model.connected)

            Section("Camera video out") {
                ForEach([("Recording border", "wtr_color"), ("Triggered border", "trg_color"), ("Stored border", "cst_color"),
                         ("Preview border", "pre_color"), ("Acquiring border", "acq_color")], id: \.1) { label, key in
                    Picker(label, selection: Binding(get: { "" }, set: { model.setVideoVar(key, $0) })) {
                        Text("Choose").tag("")
                        ForEach(CameraModel.borderColorChoices, id: \.1) { Text($0.0).tag($0.1) }
                    }
                }
                Button("Reset border colours") { model.resetBorderColors() }
                Toggle("1:1 punch-in on the SDI (focus check)", isOn: Binding(get: { model.punchIn }, set: { _ in model.togglePunchIn() }))
                Picker("Sharpening", selection: Binding(get: { "" }, set: { model.setVideoVar("detail", $0) })) {
                    Text("Choose").tag(""); Text("Off").tag("0"); Text("Low").tag("2"); Text("Medium").tag("4"); Text("High").tag("6")
                }
            }
            .disabled(!model.connected)
        }
        .formStyle(.grouped)
    }
}

// MARK: - Playback

struct PlaybackSettings: View {
    @EnvironmentObject var model: CameraModel
    @State private var stepsText = ""

    var body: some View {
        Form {
            Section("After a trigger") {
                Toggle("Play the new clip automatically", isOn: $model.autoPlayEnabled)
                LabeledContent("Start playing at") {
                    Slider(value: $model.playStartPct, in: 0...1).frame(width: 220)
                    Text("\(Int((model.playStartPct * 100).rounded()))%").monospacedDigit().frame(width: 44)
                }
                Note("Auto-play uses the current play mode (In→Out, All Ranges or Whole Clip). The green flag on the live timeline sets the same start point.")
            }
            Section("Transport") {
                Picker("Play mode", selection: $model.playMode) {
                    ForEach(CameraModel.PlayMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Loop", isOn: $model.loopPlayback)
                Stepper(String(format: "Jump size: %g s (%d frames at %g fps)", model.jumpSeconds,
                               Int((model.jumpSeconds * model.playbackFPS).rounded()), (model.playbackFPS * 100).rounded() / 100),
                        value: $model.jumpSeconds, in: 0.25...30, step: 0.25)
                HStack {
                    Text("Shuttle speeds")
                    TextField("1 2 4 8 16 32", text: $stepsText).multilineTextAlignment(.trailing).onSubmit(applySteps)
                    Button("Reset") { model.shuttleSteps = [1, 2, 4, 8, 16, 32]; stepsText = "1 2 4 8 16 32" }
                }
                Note("Whole numbers from 1 to 32, slowest first. J and L double up to the fastest.")
                LabeledContent("Playback speed") { SpeedRampSlider() }
            }
        }
        .formStyle(.grouped)
        .onAppear { stepsText = model.shuttleSteps.map(String.init).joined(separator: " ") }
        .onDisappear(perform: applySteps)
    }

    private func applySteps() {
        let v = stepsText.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.map { min(32, max(1, $0)) }
        let steps = Array(Set(v)).sorted()
        if !steps.isEmpty { model.shuttleSteps = steps }
        stepsText = model.shuttleSteps.map(String.init).joined(separator: " ")
    }
}

// MARK: - Remote & Panels

struct RemoteSettings: View {
    @EnvironmentObject var model: CameraModel
    @StateObject private var hotspot = FieldHotspot()
    @State private var nonce = 0

    var body: some View {
        Form {
            Section("Phone and iPad") {
                HStack(alignment: .top, spacing: 14) {
                    if let qr = makeQRImage(model.remoteURLString) {
                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 130, height: 130)
                            .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Note("Same Wi-Fi as this Mac. Scan the code on a phone, or paste the address in the iPad app's Settings › Mac.")
                        Text(model.remoteURLString).font(.body.monospaced()).textSelection(.enabled)
                        HStack {
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(model.remoteURLString, forType: .string)
                            }
                            Button("Refresh") { nonce += 1 }
                        }
                        if !model.remoteAltURLs.isEmpty {
                            Note("Other addresses: \(model.remoteAltURLs.joined(separator: "  ·  "))")
                        }
                    }
                    .id(nonce)
                }
                FieldHotspotSection(hotspot: hotspot, onNetworkUp: { nonce += 1 })
            }
            .onAppear { hotspot.refreshActive() }

            Section("Trigger and erase on remotes") {
                Toggle("Trigger on press (otherwise on release)", isOn: $model.triggerOnPress)
                Note("Stream Deck, Tangent panels and the phone. Erasing needs a 1.5 s hold, then Confirm within 5 s; holding Trigger arms Erase RAM and re-arm. Space in this app always triggers on press.")
            }

            Section("Tangent panels") {
                Note("Phantom Control connects to Tangent Hub by itself. In the Micro profile Trigger is on the User key and Confirm on the Disable key; Clear RAM and Delete Cine can be mapped in Tangent Mapper.")
            }

            Section("Stream Deck") {
                Note("Install the Phantom Control plugin; it comes with a 15-key profile with Trigger and Confirm at opposite ends of the bottom row. Website actions can also call http://127.0.0.1:8989/trigger, /capture, /live, /play, /pause, /preset/<name>.")
            }

            Section("Keyboard") {
                Text("""
                Space  Trigger          C  Capture        ⇧L  Live
                P      Play / Pause     J K L  Shuttle    ← →  Step
                I / O  Mark In / Out    M  Add range      ⌘1–9  Partition
                F  False colour   E  Focus   Z  Zebra   H W V  Scopes
                G  Grid   A  Mac guides   B  Overlay   N  Invert   X Y  Flip
                """).font(.body.monospaced())
            }
        }
        .formStyle(.grouped)
    }
}
