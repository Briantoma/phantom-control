import Foundation
import PhantomCore

/// The iPad is a pure controller: no picture, the camera's SDI output is the monitor.
/// Talks to the camera directly (PH16 text protocol) and, when a Mac link is set,
/// shares the in/out ranges with Phantom Control on the Mac through its HTTP remote.
@MainActor
final class PadModel: ObservableObject {
    struct Cine: Identifiable, Equatable {
        let id: Int
        var flags: [String]
        var first = 0, last = 0
        var stored: Bool { flags.contains("STR") }
        var state: String {
            if flags.contains("STR") { return "Stored" }
            if flags.contains("WTR") { return "Recording" }
            if flags.contains("TRG") { return "Post-trigger" }
            if flags.contains("RDY") { return "Ready" }
            return "Empty"
        }
    }
    struct ClipRange: Hashable, Identifiable, Codable {
        var lo: Int, hi: Int
        var id: String { "\(lo)-\(hi)" }
        var frames: Int { hi - lo + 1 }
    }
    enum PlayMode: String, CaseIterable, Identifiable {
        case range = "In→Out", allRanges = "All Ranges", wholeClip = "Whole Clip"
        var id: String { rawValue }
        var next: PlayMode { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
    }

    // MARK: connection
    @Published var host = UserDefaults.standard.string(forKey: "host") ?? "" {
        didSet { UserDefaults.standard.set(host, forKey: "host") }
    }
    @Published var connected = false
    @Published var status = "Not connected"
    @Published var title = ""
    @Published var log: [String] = []

    // MARK: settings (re-read from the camera every second; the last writer wins)
    @Published var rate = 1000
    @Published var shutterAngle = 180.0
    @Published var resW = 1920
    @Published var resH = 1080
    @Published var postTrigger = 0
    @Published var eiChoices: [Int] = []
    @Published var ei = 0
    private var baseEI = 0
    private var gainIsFloat = true   // set from the camera's video.adj.gain on each poll
    private var cineMem = 0          // info.cinemem: RAM units the Flex slices into partitions
    private var partitionVerb = false // VEO-class: `partition N`; Flex: `alloc {…}`
    private var xMax = 4096, yMax = 2304, xInc = 8, yInc = 8
    private var editingUntil = Date.distantPast

    // MARK: cines and playback
    @Published var cines: [Cine] = []
    @Published var selectedCine = 1 { didSet { if oldValue != selectedCine { cineChanged() } } }
    @Published var playFrame = 0
    @Published var isPlaying = false
    @Published var reverse = false
    @Published var speed = 1
    @Published var loop = true
    @Published var playMode = PlayMode.range
    @Published var inPoint = 0 { didSet { if inPoint != oldValue { pushSaveRange() } } }
    @Published var outPoint = 0 { didSet { if outPoint != oldValue { pushSaveRange() } } }
    /// The camera's video.play.in/out are read-only (they echo the last vplay), so the
    /// marks go to its CineMag save range (auto.firstframe/lastframe, as PCC does): a
    /// save started on the camera body uses them. Sent once the marks stop moving.
    private var saveRangeTask: Task<Void, Never>?
    private func pushSaveRange() {
        guard connected, magTake == nil, cines.first(where: { $0.id == selectedCine })?.stored == true else { return }
        saveRangeTask?.cancel()
        saveRangeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled else { return }
            let lo = self.inPoint, hi = max(self.inPoint, self.outPoint)
            await self.send("set auto.firstframe \(lo)")
            await self.send("set auto.lastframe \(hi)")
        }
    }

    // MARK: ranges, kept per cine until the cine is deleted
    @Published var ranges: [Int: [ClipRange]] = PadModel.loadRanges() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(ranges.mapKeys { "\($0)" }), forKey: "ranges") }
    }
    @Published var selectedRange: ClipRange?
    /// Ranges saved from this iPad (CineMag or Mac), drawn green: "<cine>:<lo>-<hi>".
    @Published var savedRanges: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "savedRanges") ?? []) {
        didSet { UserDefaults.standard.set(Array(savedRanges), forKey: "savedRanges") }
    }
    func isSaved(_ r: ClipRange) -> Bool { savedRanges.contains("\(selectedCine):\(r.id)") }
    private func forgetSaved(_ cine: Int) { savedRanges = savedRanges.filter { !$0.hasPrefix("\(cine):") } }

    // MARK: Mac link
    /// The Mac's remote address with its token, as Phantom Control shows it: http://<mac-ip>:8989/<token>
    @Published var macURL = UserDefaults.standard.string(forKey: "macURL") ?? "" {
        didSet { UserDefaults.standard.set(macURL, forKey: "macURL"); macOnline = false }
    }
    @Published var macOnline = false

    // MARK: saving
    @Published var saveStatus: String?
    @Published var saving = false

    // MARK: app settings (the Settings sheet), kept between launches
    /// SDI video systems (`video.system` codes, Phantom SDK VideoSystem enum, same table as the Mac).
    /// The chosen one is the playback clock: its rate times jumps and playback durations.
    struct VideoSystem { let code: Int; let rate: Double; let format: String; let clean: Bool
        /// rate 0 = a code the camera reports that we don't know: listed as "code N", playback rate left alone.
        var label: String { rate == 0 ? "code \(code)" : "\(String(format: "%g", (rate * 100).rounded() / 100)) — \(format)" }
    }
    static let videoSystemTable: [VideoSystem] = [
        .init(code: 44, rate: 23.976, format: "1080p", clean: true),
        .init(code: 92, rate: 23.976, format: "1080PsF", clean: false),
        .init(code: 36, rate: 24, format: "1080p", clean: true),
        .init(code: 84, rate: 24, format: "1080PsF", clean: false),
        .init(code: 21, rate: 25, format: "1080p", clean: true),
        .init(code: 53, rate: 25, format: "1080PsF", clean: false),
        .init(code: 1, rate: 25, format: "PAL", clean: false),
        .init(code: 28, rate: 29.97, format: "1080p", clean: true),
        .init(code: 60, rate: 29.97, format: "1080PsF", clean: false),
        .init(code: 0, rate: 29.97, format: "NTSC", clean: false),
        .init(code: 20, rate: 30, format: "1080p", clean: true),
        .init(code: 52, rate: 30, format: "1080PsF", clean: false),
        .init(code: 5, rate: 50, format: "720p", clean: true),
        .init(code: 1073741893, rate: 50, format: "1080p (3G)", clean: true),
        .init(code: 69, rate: 50, format: "1080i", clean: false),
        .init(code: 12, rate: 59.94, format: "720p", clean: true),
        .init(code: 1073741900, rate: 59.94, format: "1080p (3G)", clean: true),
        .init(code: 76, rate: 59.94, format: "1080i", clean: false),
        .init(code: 4, rate: 60, format: "720p", clean: true),
        .init(code: 1073741892, rate: 60, format: "1080p (3G)", clean: true),
        .init(code: 68, rate: 60, format: "1080i", clean: false),
    ]
    /// Codes the camera reports in `info.videosystems`; `videoSystem` is the current `video.system`.
    @Published var videoSystems: [Int] = []
    @Published private(set) var videoSystem: Int?
    /// What the picker lists: the camera's own systems (the Mac's fallback, progressive ones, if it lists none).
    var videoSystemOptions: [VideoSystem] {
        // 3G 1080p codes are bit 30 over the 1080i code of the same rate (from PhSharp.dll VIDEOSYS_*).
        let own = Self.videoSystemTable.filter { videoSystems.contains($0.code) }
            + videoSystems.filter { c in !Self.videoSystemTable.contains { $0.code == c } }
                .map { VideoSystem(code: $0, rate: 0, format: "", clean: false) }
        return own.isEmpty ? Self.videoSystemTable.filter(\.clean) : own
    }
    /// Sets the camera's SDI video system; its rate becomes the playback clock.
    func setVideoSystem(_ code: Int) {
        adoptVideoSystem(code)
        Task { await send("set video.system \(code)") }
    }
    private func adoptVideoSystem(_ code: Int) {
        videoSystem = code
        if let v = Self.videoSystemTable.first(where: { $0.code == code }) { playbackFPS = v.rate }
    }
    /// Reads the current system (on connect and every 5 s, so a change made on the Mac shows here). Never writes it.
    private func readVideoSystem() async {
        guard let code = await run({ PhantomProtocol.find("system", in: try $0.get("video.system"))?.intValue }) ?? nil,
              code != videoSystem else { return }
        adoptVideoSystem(code)
    }
    @Published var playbackFPS = UserDefaults.standard.object(forKey: "playbackFPS") as? Double ?? 25 {
        didSet { UserDefaults.standard.set(playbackFPS, forKey: "playbackFPS") }
    }
    /// Jump size in seconds of playback time (at playbackFPS).
    @Published var jumpSeconds = UserDefaults.standard.object(forKey: "jumpSeconds") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(jumpSeconds, forKey: "jumpSeconds") }
    }
    /// Shuttle speeds from the centre outwards, × normal playback, same both ways.
    @Published var shuttleSteps = UserDefaults.standard.array(forKey: "shuttleSteps") as? [Int] ?? [1, 2, 4, 8, 16, 32] {
        didSet { UserDefaults.standard.set(shuttleSteps, forKey: "shuttleSteps") }
    }
    @Published var haptics = UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true {
        didSet { UserDefaults.standard.set(haptics, forKey: "haptics") }
    }
    @Published var keepAwake = UserDefaults.standard.object(forKey: "keepAwake") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepAwake, forKey: "keepAwake") }
    }
    /// Tried in turn on connect: iPadOS blocks the broadcast search without Apple's multicast grant.
    @Published var cameraIPs = UserDefaults.standard.stringArray(forKey: "cameraIPs") ?? ["100.100.111.76", "172.16.36.248"] {
        didSet { UserDefaults.standard.set(cameraIPs, forKey: "cameraIPs") }
    }
    /// Frames the selected partition holds: before + after the trigger.
    @Published var capacity = 0
    @Published var autoPlayback = UserDefaults.standard.object(forKey: "autoPlayback") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoPlayback, forKey: "autoPlayback") }
    }
    /// The green marker: where playback starts after Live, as a fraction (0…1) of the clip's length,
    /// so it keeps its place whatever the clip length or trigger position. Kept between takes.
    @Published var playStartPct = UserDefaults.standard.object(forKey: "playStartPct") as? Double ?? 0 {
        didSet { UserDefaults.standard.set(playStartPct, forKey: "playStartPct") }
    }
    /// The green marker as a frame of the current clip.
    var playStartFrame: Int { clip.lo + Int((Double(clip.hi - clip.lo) * min(1, max(0, playStartPct))).rounded()) }

    /// Black reference: the conditions it was done in, compared with now (info.snstemp / camtemp).
    struct BrefInfo: Codable, Equatable { var sensor = 0, camera = 0, rate = 0, w = 0, h = 0, at = Date() }
    @Published var bref: BrefInfo? = (UserDefaults.standard.data(forKey: "bref")).flatMap { try? JSONDecoder().decode(BrefInfo.self, from: $0) } {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(bref), forKey: "bref") }
    }
    @Published var sensorTemp = 0
    @Published var cameraTemp = 0
    /// Red flag: fps or resolution changed, or the sensor moved more than 5 °C since the black reference.
    var brefStale: Bool {
        guard let b = bref else { return false }
        return b.rate != rate || b.w != resW || b.h != resH || (sensorTemp != 0 && abs(sensorTemp - b.sensor) > 5)
    }

    /// The production area (the camera's SDI box, video.pa*), in pixels of the recorded picture.
    /// x/y: the box's offset from the picture's centre (0, 0 = centred). shortcut: assumes paox/paoy
    /// are centre offsets; check on a camera and flip to top-left if the box lands off.
    struct ProdArea: Equatable { var w = 0, h = 0, x = 0, y = 0, on = false }
    @Published var prodArea = ProdArea()
    @Published private(set) var prodAreaOK = false   // the camera answered video.pax (else: Mac guide only)

    /// Take names, on this iPad only (the camera doesn't keep names on CineMag takes). Key: MagTake.key.
    @Published var takeNames: [String: String] = UserDefaults.standard.dictionary(forKey: "takeNames") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(takeNames, forKey: "takeNames") }
    }
    /// The white balance spot, as a fraction of the picture (0.5, 0.5 = centre).
    @Published var wbSpot = CGPoint(x: 0.5, y: 0.5)

    /// True while the SDI shows the live picture; false while it plays a clip back.
    @Published var live = true
    /// When the recording partition started filling and when it was triggered, as this iPad saw it.
    @Published var armedAt: Date?
    @Published var triggeredAt: Date?
    private var autoPlayCine: Int?

    struct MagTake: Identifiable, Equatable {
        let id: Int                     // 0-based flash index; the camera's PVP label is id+1 "F"
        var first = 0, last = 0, rate = 0
        var name = ""
        var key = ""                    // "<trigger time secs>-<frame count>": the same take on any mag reader
        var label: String { "\(id + 1)F" }
        var frames: Int { last - first + 1 }
    }
    @Published var magTakes: [MagTake] = []
    /// The CineMag take being played back; nil = the selected RAM partition.
    @Published var magTake: Int? {
        didSet {   // back on a RAM clip: its own in/out, not the take's
            if oldValue != nil, magTake == nil, let c = cines.first(where: { $0.id == selectedCine }) { inPoint = c.first; outPoint = c.last }
        }
    }

    // MARK: video settings (video.adj) shown in Settings
    @Published var adj: [String: Double] = [:]
    private var adjFloat = true
    private var adjFixed: Set<String> = []   // keys this camera sends ×1024 (Flex red/blue)
    private var adjTask: [String: Task<Void, Never>] = [:]

    private var conn: CameraConnection?
    private let queue = DispatchQueue(label: "camera")
    private var pollTask: Task<Void, Never>?
    private var playTask: Task<Void, Never>?
    private var applyTask: Task<Void, Never>?
    private var failures = 0
    private var pollCount = 0
    private var cineID: [Int: String] = [:]   // what each stored cine was when its ranges were marked

    // MARK: - Connect

    func connect(demo: Bool = false) {
        disconnect()
        if demo {
            // Another app on this machine (the Mac app in the simulator) may already serve it.
            try? DemoCamera.shared.start()
            host = "127.0.0.1"
        }
        // The last camera first, then the list from Settings.
        var seen = Set<String>()
        let candidates = (demo ? [host] : [host] + cameraIPs)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !candidates.isEmpty else { status = "Add the camera's IP in Settings"; return }
        status = "Looking for the camera…"
        Task {
            var found: (String, CameraConnection)?
            for h in candidates {
                status = "Trying \(h)…"
                let c = CameraConnection(host: h)
                let ok = await withCheckedContinuation { k in queue.async { k.resume(returning: (try? c.connect()) != nil) } }
                if ok { found = (h, c); break }
            }
            guard let (h, c) = found else { status = "No camera at \(candidates.joined(separator: ", "))"; return }
            host = h
            conn = c
            connected = true
            failures = 0
            let info = await run { try $0.get("info") } ?? [:]
            let model = PhantomProtocol.find("model", in: info)?.stringValue ?? "Phantom"
            let serial = PhantomProtocol.find("serial", in: info)?.intValue ?? 0
            title = "\(model) #\(serial)"
            xMax = PhantomProtocol.find("xmax", in: info)?.intValue ?? xMax
            yMax = PhantomProtocol.find("ymax", in: info)?.intValue ?? yMax
            xInc = max(1, PhantomProtocol.find("xinc", in: info)?.intValue ?? xInc)
            yInc = max(1, PhantomProtocol.find("yinc", in: info)?.intValue ?? yInc)
            baseEI = PhantomProtocol.find("baseei", in: info)?.intValue ?? 0
            cineMem = PhantomProtocol.find("cinemem", in: info)?.intValue ?? 0
            videoSystems = (PhantomProtocol.find("videosystems", in: info)?.stringValue ?? "").split(separator: " ").compactMap { Int($0) }
            videoSystem = nil
            await readVideoSystem()
            partitionVerb = (await run { try $0.command("get cam.cines") } ?? "").contains("cines :")
            ei = baseEI
            eiChoices = baseEI > 0 ? [baseEI] + Self.eiLadder.filter { $0 > baseEI && $0 <= baseEI * 16 } : []
            status = "Connected to \(title) @ \(h)"
            live = true
            refreshMag()
            readVideoSettings()
            readProdArea()
            note("connected to \(h)")
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.poll()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    func disconnect() {
        pollTask?.cancel(); playTask?.cancel(); applyTask?.cancel()
        pollTask = nil; playTask = nil
        isPlaying = false
        if let c = conn { queue.async { c.close() } }
        conn = nil
        connected = false
        status = "Not connected"
    }

    /// Runs blocking camera I/O off the main thread, one command at a time. nil on any error.
    private func run<T>(tag: String? = nil, _ body: @escaping (CameraConnection) throws -> T) async -> T? {
        guard let c = conn else { return nil }
        let queued = Date()
        let (r, wait, ran): (T?, Double, Double) = await withCheckedContinuation { k in
            queue.async {
                let started = Date()
                let r = try? body(c)
                k.resume(returning: (r, started.timeIntervalSince(queued) * 1000, Date().timeIntervalSince(started) * 1000))
            }
        }
        // Lag debugging: shows in the app's log and in Xcode's console.
        if wait > 150 || ran > 150 {
            let line = String(format: "slow: waited %.0f ms, ran %.0f ms: %@", wait, ran, tag ?? "(poll)")
            print(line); note(line)
        }
        return r
    }

    private func send(_ cmd: String) async {
        guard let r = await run(tag: cmd, { try $0.command(cmd) }) else { return note("no reply: \(cmd)") }
        if !r.contains("Ok") && r.lowercased().contains("err") { note("\(cmd) → \(r.trimmingCharacters(in: .whitespacesAndNewlines))") }
    }

    private func note(_ s: String) {
        log.append(s)
        if log.count > 50 { log.removeFirst(log.count - 50) }
    }

    // MARK: - Poll (about every second)

    private func poll() async {
        guard let parsed = await run({ PhantomProtocol.parse(try $0.command("cstats")) }) else {
            failures += 1
            if failures >= 3 { disconnect(); status = "Lost the camera at \(host)" }
            return
        }
        failures = 0
        let prev = Dictionary(cines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var list: [Cine] = []
        var i = 1
        while let v = parsed["c\(i)"] {
            let flags = v.flagsValue ?? []
            if flags.contains("INV") { break }
            var c = Cine(id: i, flags: flags)
            if let p = prev[i] { c.first = p.first; c.last = p.last }
            list.append(c)
            i += 1
        }
        if list != cines {
            let wasRec = cines.contains { $0.flags.contains("WTR") }, isRec = list.contains { $0.flags.contains("WTR") }
            let wasTrg = cines.contains { $0.flags.contains("TRG") }, isTrg = list.contains { $0.flags.contains("TRG") }
            // shortcut: buffer fill is timed from when this iPad first saw the state, not read from the camera.
            if isRec && !wasRec { armedAt = Date(); triggeredAt = nil }
            if isTrg && !wasTrg { triggeredAt = triggeredAt ?? Date() }
            // A stored take keeps its filled buffer on screen; with nothing left, the bar empties.
            if !isRec && !isTrg && !list.contains(where: \.stored) { armedAt = nil; triggeredAt = nil }
            cines = list
        }
        if let n = autoPlayCine, cines.first(where: { $0.id == n })?.stored == true {
            autoPlayCine = nil
            magTake = nil
            if selectedCine != n { selectedCine = n }
            await refreshSelectedRange()
            enterPlayback()
        }
        await refreshSelectedRange()
        dropStaleRanges()
        if Date() > editingUntil { await readSettings() }
        pollCount += 1
        if pollCount % 5 == 1 { await readTemps(); await readVideoSystem() }
        if !isPlaying, let fn = await run({ PhantomProtocol.find("fn", in: try $0.get("video.play.fn"))?.intValue }) ?? nil {
            playFrame = fn
        }
        await syncWithMac()
    }

    private func refreshSelectedRange() async {
        let n = selectedCine
        guard let i = cines.firstIndex(where: { $0.id == n }), cines[i].stored else { return }
        guard let c = await run({ try $0.get("c\(n)") }) else { return }
        let first = PhantomProtocol.find("firstfr", in: c)?.intValue ?? 0
        let last = PhantomProtocol.find("lastfr", in: c)?.intValue ?? 0
        guard let j = cines.firstIndex(where: { $0.id == n }) else { return }
        if cines[j].first != first || cines[j].last != last {
            let fresh = cines[j].first == 0 && cines[j].last == 0
            cines[j].first = first; cines[j].last = last
            if fresh || inPoint < first || outPoint > last || inPoint >= outPoint { inPoint = first; outPoint = last }
        }
        // A cine that recorded again is a new clip: its old ranges no longer apply.
        let stamp = "\(first)…\(last) \(PhantomProtocol.find("trigtime", in: c)?.dictValue?["secs"]?.intValue ?? 0)"
        if let old = cineID[n], old != stamp {   // a new recording: fresh ranges and in/out
            ranges[n] = nil
            forgetSaved(n)
            selectedRange = nil
            if magTake == nil { inPoint = first; outPoint = last }
        }
        cineID[n] = stamp
    }

    /// Ranges live until their cine is deleted (or records again).
    private func dropStaleRanges() {
        let stored = Set(cines.filter(\.stored).map(\.id))
        let listed = Set(cines.map(\.id))
        for k in ranges.keys where listed.contains(k) && !stored.contains(k) { ranges[k] = nil }  // the Mac does the same
        for k in listed where !stored.contains(k) { forgetSaved(k) }
    }

    private func readSettings() async {
        guard let d = await run({ try $0.get("defc") }) else { return }
        guard Date() > editingUntil else { return }   // the user started editing meanwhile
        if let r = PhantomProtocol.find("rate", in: d)?.intValue, r > 0 { rate = r }
        if let s = PhantomProtocol.find("res", in: d)?.sizeValue, s.width != resW || s.height != resH {
            let a = prodArea
            resW = s.width; resH = s.height
            // A new resolution: keep the production area's shape, the largest that fits, centred.
            if a.w > 0, a.h > 0 { fitProdArea(Double(a.w) / Double(a.h)); prodArea.on = a.on }
        }
        if let e = PhantomProtocol.find("exp", in: d)?.doubleValue, rate > 0 {
            shutterAngle = min(360, (e / (1e9 / Double(rate)) * 360).rounded())
        }
        if let p = PhantomProtocol.find("ptframes", in: d)?.intValue { postTrigger = p }
        let n = max(selectedCine, 1)
        if let cap = await run({ c -> Int in
            let size = PhantomProtocol.find("frsize", in: try c.get("c\(n).frsize"))?.intValue ?? 0
            let space = PhantomProtocol.find("frspace", in: try c.get("c\(n).frspace"))?.intValue ?? 0
            return size > 0 ? space / size : 0
        }), cap > 0 { capacity = cap }
        if baseEI > 0, let g = await run({ PhantomProtocol.find("gain", in: try $0.get("video.adj.gain"))?.doubleValue }) ?? nil, g > 0 {
            // VEO-class bodies hold gain as a float multiplier (1.0 = native), older ones as
            // fixed point (1024 = 1×). Anything under 100 is the float kind.
            gainIsFloat = g < 100
            let raw = Int((Double(baseEI) * (gainIsFloat ? g : g / 1024)).rounded())
            ei = Self.eiLadder.min(by: { abs($0 - raw) < abs($1 - raw) }) ?? raw
        }
    }

    // MARK: - Settings

    static let eiLadder = [50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000,
                           1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800,
                           16000, 20000, 25600, 32000, 40000, 51200, 64000, 80000, 102400]
    static let shutterAngles: [Double] = [11.25, 22.5, 45, 90, 144, 172.8, 180, 270, 360]

    var resolutions: [(w: Int, h: Int)] {
        let sizes = [(4096, 2304), (4096, 2160), (4096, 1872), (4096, 1716), (4096, 1536), (4096, 1280),
                     (4096, 1080), (4096, 864), (4096, 720), (2048, 1536), (2048, 1152), (2048, 1080),
                     (2048, 858), (2048, 720), (2048, 512), (2560, 1600), (2560, 1440), (2560, 1080),
                     (2304, 1296), (1920, 1080), (1792, 1008), (1280, 720), (1024, 576)]
        var list = sizes.filter { $0.0 <= xMax && $0.1 <= yMax && $0.0 % xInc == 0 && $0.1 % yInc == 0 }
        if !list.contains(where: { $0 == (resW, resH) }) { list.insert((resW, resH), at: 0) }
        return list.map { (w: $0.0, h: $0.1) }
    }

    var exposureMicros: Double {
        let period = 1e6 / Double(max(rate, 1))
        return min(period * 0.997, max(1, shutterAngle / 360 * period))
    }

    /// The shutter as a fraction of a second: 2000 means 1/2000 s.
    var shutterDenominator: Int { Int((1e6 / exposureMicros).rounded()) }

    /// Sets the shutter from 1/x s, kept as an angle so it follows fps changes.
    func setShutterFraction(_ denominator: Int) {
        guard denominator > 0 else { return }
        shutterAngle = min(360, max(0.1, 360 * Double(rate) / Double(denominator)))
        settingsEdited()
    }

    /// Frames kept before the trigger; the rest of the partition is after it.
    var preTrigger: Int { max(0, capacity - postTrigger) }

    func setPostTrigger(_ frames: Int) {
        postTrigger = capacity > 0 ? min(capacity, max(0, frames)) : max(0, frames)
        settingsEdited()
    }

    /// Call after any settings edit: applies once the controls rest, keeping the shutter angle.
    func settingsEdited() {
        editingUntil = Date().addingTimeInterval(2)
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.applySettings()
        }
    }

    private func applySettings() async {
        let w = max(xInc, min(xMax, resW / xInc * xInc)), h = max(yInc, min(yMax, resH / yInc * yInc))
        let r = max(rate, 10), pt = postTrigger
        let expNS = Int(exposureMicros * 1000)
        // shortcut: unlike the Mac app this doesn't abort and re-arm a partition that is
        // recording, so new settings reach it on its next recording.
        for t in ["defc", "c0"] {
            await send("set \(t).res \(w) x \(h)")
            await send("set \(t).rate \(r)")
            await send("set \(t).exp \(expNS)")
            await send("set \(t).ptframes \(pt)")
        }
        note("settings → \(w)×\(h) @ \(r) fps, \(shutterAngle)°")
        editingUntil = Date().addingTimeInterval(1)
    }

    func setEI(_ value: Int) {
        guard baseEI > 0, value >= baseEI else { return }
        ei = value
        editingUntil = Date().addingTimeInterval(2)
        // Sending the fixed-point value to a VEO (e.g. 1280 for EI 400) pinned it at 8× gain.
        let gain = gainIsFloat ? String(format: "%.4f", Double(value) / Double(baseEI)) : "\(1024 * value / baseEI)"
        Task { await send("set video.adj.gain \(gain)") }
    }

    // MARK: - Record

    func record() { Task { await send("rec {cine:\(max(selectedCine, 1))}") } }
    func trigger() {
        let rec = cines.first { $0.flags.contains("WTR") }?.id
        if rec != nil { triggeredAt = Date() }
        if autoPlayback { autoPlayCine = rec }
        Task { await send("trig") }
    }
    func goLive() { stop(); live = true; Task { await send("set video.play.live:1") } }

    /// Leaves Live and plays the clip from the green marker.
    func enterPlayback() {
        guard magTake != nil || cines.first(where: { $0.id == selectedCine })?.stored == true else { return }
        live = false
        // Once an IN is set (a range, or a moved IN), playback starts there, not at the green marker.
        let firstIn = selectedRange?.lo ?? currentRanges.first?.lo ?? (inPoint != clip.lo ? inPoint : nil)
        playFrame = firstIn ?? playStartFrame
        play()
    }
    /// Erases every partition, then arms the selected one so the camera is recording again.
    func eraseRAMAndArm() {
        let ids = cines.map(\.id)
        magTake = nil
        goLive()
        armedAt = Date(); triggeredAt = nil
        for n in ids { ranges[n] = nil; forgetSaved(n) }
        stop()
        let arm = max(selectedCine, 1)
        Task {
            for n in ids { await send("del {cine:\(n)}") }
            await send("rec {cine:\(arm)}")
            note("erased RAM (\(ids.count) partitions), RAM \(arm) recording")
        }
    }

    /// Black reference (CSR). Bodies without a mechanical shutter need the lens capped.
    func blackReference() {
        Task {
            let r = await run { try $0.command("bref", timeout: 10) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "no reply"
            note("black reference: \(r)")
            status = r.hasPrefix("Ok") ? "Black reference running…" : "Black reference: \(r)"
            guard r.hasPrefix("Ok") else { return }
            await readTemps()
            bref = BrefInfo(sensor: sensorTemp, camera: cameraTemp, rate: rate, w: resW, h: resH, at: Date())
        }
    }

    private func readTemps() async {
        guard let t = await run({ c -> (Int, Int) in
            (PhantomProtocol.find("snstemp", in: try c.get("info.snstemp"))?.intValue ?? 0,
             PhantomProtocol.find("camtemp", in: try c.get("info.camtemp"))?.intValue ?? 0)
        }) else { return }
        sensorTemp = t.0; cameraTemp = t.1
    }

    /// MAX key: the camera's top frame rate for the current resolution (info.maxrate).
    func setMaxRate() {
        Task {
            guard let r = await run({ PhantomProtocol.find("maxrate", in: try $0.get("info.maxrate"))?.intValue }) ?? nil, r > 0
            else { return note("the camera didn't give its max frame rate") }
            rate = r
            settingsEdited()
        }
    }

    /// Splits the camera's RAM into `count` partitions. Erases RAM. Same commands as the Mac app:
    /// VEO takes `partition N`; the Flex slices info.cinemem with `alloc` and needs its cines re-armed.
    func setPartitions(_ count: Int) {
        guard count >= 1 else { return }
        // Only partitions holding footage (stored, recording, post-trigger), as the Mac app does.
        let ids = cines.filter { $0.stored || $0.flags.contains("WTR") || $0.flags.contains("TRG") }.map(\.id)
        let verb = partitionVerb, mem = cineMem
        guard verb || mem > 0 else { return note("this camera doesn't report how to partition its RAM") }
        stop(); magTake = nil; goLive()
        for n in ids { ranges[n] = nil; forgetSaved(n) }
        selectedCine = 1
        status = "Partitioning RAM…"
        Task {
            for n in ids { await send("del {cine:\(n)}") }
            // The camera needs ~3 s to free the memory: re-slicing sooner garbles the SDI (Mac app, verified on the Flex).
            if !ids.isEmpty { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            // partition/alloc answer slowly: a 2.5 s timeout let the late reply be read as the next command's.
            let cmd = verb ? "partition \(count)" : "alloc {\(Array(repeating: "\(mem / count)", count: count).joined(separator: ","))}"
            let reply = await run { try $0.command(cmd, timeout: 8) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "no reply"
            note("\(cmd) → \(reply)")
            if !verb {   // partition N arms every cine itself; alloc needs the states set
                await send("set c0.state { PRE ACT }")
                for i in 1...count { await send("set c\(i).state { RDY ABL }") }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await applySettings()          // re-push res / rate / exposure / trigger position
            await send("rec {cine:1}")    // recording again, as after an erase
            armedAt = Date(); triggeredAt = nil
            status = "Connected to \(title) @ \(host)"
            note("RAM split into \(count) partition(s), RAM 1 recording")
        }
    }

    /// The camera's own white balance on the spot (`wbal {x,y}` in pixels); a body that refuses
    /// coordinates (the Flex) balances on the centre instead, and says so.
    func autoWhiteBalance() {
        let centred = abs(wbSpot.x - 0.5) < 0.01 && abs(wbSpot.y - 0.5) < 0.01
        let px = Int(wbSpot.x * Double(resW)), py = Int(wbSpot.y * Double(resH))
        Task {
            var cmd = centred ? "wbal" : "wbal {x:\(px), y:\(py)}"
            for _ in 0..<6 {
                let r = await run { try $0.command(cmd, timeout: 10) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "no reply"
                // A black reference still running answers "in progress": wait it out.
                if r.localizedCaseInsensitiveContains("in progress") { try? await Task.sleep(nanoseconds: 1_500_000_000); continue }
                note("\(cmd): \(r)")
                if !r.hasPrefix("Ok"), cmd != "wbal" {
                    status = "This camera balances on the centre only: put the grey card there"
                    cmd = "wbal"
                    continue
                }
                if r.hasPrefix("Ok") { status = cmd == "wbal" ? "White balanced on the centre" : "White balanced on the spot" }
                else { status = "White balance: \(r)" }
                break
            }
            readVideoSettings()
        }
    }

    /// Names a CineMag take on this iPad (nothing is written to the camera) and tells the Mac.
    func renameTake(_ t: MagTake, _ name: String) {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !t.key.isEmpty else { return }
        takeNames[t.key] = clean.isEmpty ? nil : clean
        sendTakeNames([t.key: clean])
    }
    func takeName(_ t: MagTake) -> String { takeNames[t.key] ?? t.name }

    private func sendTakeNames(_ names: [String: String]) {
        guard let base = macBase, macOnline else { return }
        Task {
            for (k, v) in names {
                guard let enc = v.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))),
                      let u = URL(string: "\(base)/takename/\(k)/\(enc)") else { continue }
                _ = try? await URLSession.shared.data(from: u)
            }
        }
    }

    // MARK: - Playback on the camera's SDI output

    var clip: (lo: Int, hi: Int) {
        if let i = magTake, let t = magTakes.first(where: { $0.id == i }) { return (t.first, max(t.first, t.last)) }
        let c = cines.first { $0.id == selectedCine }
        return (c?.first ?? 0, max(c?.first ?? 0, c?.last ?? 0))
    }
    /// Ranges belong to RAM partitions (shared with the Mac); a CineMag take has only its in/out.
    var currentRanges: [ClipRange] { magTake != nil ? [] : (ranges[selectedCine] ?? []).sorted { $0.lo < $1.lo } }

    /// What the play button runs, per play mode.
    private var sequence: [ClipRange] {
        switch playMode {
        case .range: return [ClipRange(lo: inPoint, hi: max(inPoint, outPoint))]
        case .allRanges: return currentRanges.isEmpty ? [ClipRange(lo: inPoint, hi: max(inPoint, outPoint))] : currentRanges
        case .wholeClip: return [ClipRange(lo: clip.lo, hi: clip.hi)]
        }
    }

    private func vplay(_ first: Int, _ last: Int) async {
        if let i = magTake {
            await send("vplay {cine:\(i), firstframe:\(first), lastframe:\(last), from:mag}")   // 0-based take index
        } else {
            await send("vplay {cine:\(selectedCine), firstframe:\(first), lastframe:\(last)}")
        }
    }

    func togglePlay() { isPlaying ? stop() : play() }

    func play() {
        guard connected, magTake != nil || cines.first(where: { $0.id == selectedCine })?.stored == true else { return }
        live = false
        playTask?.cancel()
        let seq = sequence
        var idx = seq.firstIndex { $0.lo <= playFrame && playFrame <= $0.hi } ?? 0
        var f = playFrame
        if !(seq[idx].lo...seq[idx].hi).contains(f) || f == (reverse ? seq[idx].lo : seq[idx].hi) {
            f = reverse ? seq[idx].hi : seq[idx].lo
        }
        isPlaying = true
        let rev = reverse, step = speed, loops = loop
        playTask = Task { [weak self] in
            guard let self else { return }
            // Advances to the next range (or the previous one in reverse); false = stop.
            func advance() -> Bool {
                idx += rev ? -1 : 1
                if idx < 0 || idx >= seq.count {
                    guard loops else { return false }
                    idx = rev ? seq.count - 1 : 0
                }
                return true
            }
            // The camera plays either way by itself: a negative step is reverse (as PCC's
            // PhVideoPlay does it), the range stays in normal order.
            await self.send("set video.play {speed:1, step:\(rev ? -step : step)}")
            await self.vplay(rev ? seq[idx].lo : f, rev ? f : seq[idx].hi)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let fn = await self.run({ PhantomProtocol.find("fn", in: try $0.get("video.play.fn"))?.intValue }) ?? nil else { continue }
                if Task.isCancelled { break }
                self.playFrame = fn
                if rev ? fn <= seq[idx].lo : fn >= seq[idx].hi {
                    guard advance() else { break }
                    self.playFrame = rev ? seq[idx].hi : seq[idx].lo
                    await self.vplay(seq[idx].lo, seq[idx].hi)
                }
            }
            if !Task.isCancelled { self.isPlaying = false }
        }
    }

    /// Pause: hold the current frame on SDI.
    func stop() {
        guard isPlaying else { return }
        playTask?.cancel(); playTask = nil
        isPlaying = false
        let f = playFrame, reset = reverse || speed != 1
        Task {
            await vplay(f, f)
            // The step persists on the camera: don't leave it playing backwards or fast.
            if reset { await send("set video.play {speed:1, step:1}") }
        }
    }

    /// J / K / L. A repeated J or L doubles the speed up to the top shuttle step; K stops and resets.
    func shuttle(_ key: Character) {
        switch key {
        case "k":
            stop(); reverse = false; speed = 1
        default:
            let back = key == "j"
            if isPlaying && reverse == back { speed = min(shuttleSteps.max() ?? 32, speed * 2) } else { reverse = back; speed = 1 }
            play()
        }
    }

    /// Pressed again while already playing that way: twice as fast, up to the top shuttle step.
    func playForward() { shuttle("l") }
    func playBackward() { shuttle("j") }
    func pause() { stop(); speed = 1 }

    /// Spring shuttle: 0 stops; ±k plays forwards / backwards at the k-th shuttle step.
    func shuttle(position k: Int) {
        guard k != 0 else { return shuttle("k") }
        let steps = shuttleSteps.isEmpty ? [1] : shuttleSteps
        let s = steps[min(abs(k), steps.count) - 1]
        guard !(isPlaying && reverse == (k < 0) && speed == s) else { return }
        reverse = k < 0; speed = s
        play()
    }

    /// Shuttle grabbed: remember how it was playing. Released: back to exactly that.
    func shuttleGrab() { shuttleSaved = (isPlaying, reverse, speed) }
    func shuttleRelease() {
        let s = shuttleSaved ?? (false, false, 1)
        shuttleSaved = nil
        if s.playing { reverse = s.reverse; speed = s.speed; play() } else { shuttle("k") }
    }
    private var shuttleSaved: (playing: Bool, reverse: Bool, speed: Int)?

    /// Jumps by the Settings jump size, counted in playback time (seconds at playbackFPS).
    func jump(_ direction: Int) {
        step(direction * max(1, Int((jumpSeconds * playbackFPS).rounded())))
    }

    func step(_ n: Int) {
        stop()
        let f = min(clip.hi, max(clip.lo, playFrame + n))
        playFrame = f
        live = false
        cue(f)
    }

    func seek(_ f: Int) {
        stop()
        live = false
        playFrame = min(clip.hi, max(clip.lo, f))
        cue(playFrame)
    }

    // Latest position wins: one vplay in flight, then jump to wherever the playhead is
    // by then, so dragging the timeline never queues up stale frames.
    private var cueTarget: Int?, cueBusy = false
    private func cue(_ f: Int) {
        cueTarget = f
        guard !cueBusy else { return }
        cueBusy = true
        Task {
            while let g = cueTarget {
                cueTarget = nil
                await vplay(g, g)
            }
            cueBusy = false
        }
    }

    func restartIfPlaying() { if isPlaying { play() } }

    private func cineChanged() {
        stop()
        magTake = nil
        selectedRange = nil
        if let c = cines.first(where: { $0.id == selectedCine }) { inPoint = c.first; outPoint = c.last; playFrame = c.first }
    }

    // MARK: - In / out = ranges
    // IN / OUT edit the current range (selectedRange). An IN with no range, or past the current
    // range's OUT, starts a new range running to the clip's end; OUT then closes it.

    func markIn() {
        guard magTake == nil else { inPoint = playFrame; outPoint = max(playFrame, outPoint); return }
        if let r = selectedRange, playFrame < r.hi { replaceRange(r, ClipRange(lo: playFrame, hi: r.hi)) }
        else { newRange(ClipRange(lo: playFrame, hi: max(playFrame, clip.hi))) }
    }
    func markOut() {
        guard magTake == nil else { outPoint = playFrame; inPoint = min(inPoint, playFrame); return }
        if let r = selectedRange { replaceRange(r, ClipRange(lo: min(r.lo, playFrame), hi: playFrame)) }
        else { newRange(ClipRange(lo: min(clip.lo, playFrame), hi: playFrame)) }
    }
    /// Long press on IN / OUT: that point goes back to the clip's start / end.
    func clearIn() {
        if let r = selectedRange { replaceRange(r, ClipRange(lo: clip.lo, hi: r.hi)) } else { inPoint = clip.lo }
    }
    func clearOut() {
        if let r = selectedRange { replaceRange(r, ClipRange(lo: r.lo, hi: clip.hi)) } else { outPoint = clip.hi }
    }

    private func newRange(_ r: ClipRange) {
        if !(ranges[selectedCine] ?? []).contains(r) {
            ranges[selectedCine, default: []].append(r)
            macCall("putrange", selectedCine, r)
        }
        selectedRange = r
        inPoint = r.lo; outPoint = r.hi
    }

    private func replaceRange(_ old: ClipRange, _ new: ClipRange) {
        guard old != new else { return }
        var list = ranges[selectedCine] ?? []
        if let i = list.firstIndex(of: old) { list[i] = new } else { list.append(new) }
        ranges[selectedCine] = list
        selectedRange = new
        inPoint = new.lo; outPoint = new.hi
        macCall("delrange", selectedCine, old)
        macCall("putrange", selectedCine, new)
    }

    /// Goes to the range's start; playing carries on playing.
    func selectRange(_ r: ClipRange) {
        let wasPlaying = isPlaying
        selectedRange = r
        inPoint = r.lo; outPoint = r.hi
        if wasPlaying { playFrame = r.lo; play() } else { seek(r.lo) }
    }

    func removeRange(_ r: ClipRange) {
        ranges[selectedCine]?.removeAll { $0 == r }
        if selectedRange == r { selectedRange = nil; inPoint = clip.lo; outPoint = clip.hi }
        macCall("delrange", selectedCine, r)
    }

    /// Clear with one range or none: the current range (its IN / OUT go with it).
    func clearCurrentRange() {
        if let r = selectedRange ?? (currentRanges.count == 1 ? currentRanges[0] : nil) { removeRange(r) }
        selectedRange = nil; inPoint = clip.lo; outPoint = clip.hi
    }

    func clearAllRanges() {
        for r in currentRanges { removeRange(r) }
        clearCurrentRange()
    }

    private var rangesToSave: [ClipRange] {
        currentRanges.isEmpty ? [ClipRange(lo: inPoint, hi: max(inPoint, outPoint))] : currentRanges
    }

    // MARK: - Mac link

    private var macBase: String? {
        var s = macURL.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Range edits go to the Mac one after the other: an edit is a delete + add that must not cross.
    private func macCall(_ verb: String, _ cine: Int, _ r: ClipRange) {
        localEditUntil = Date().addingTimeInterval(2)
        guard let base = macBase, macOnline, let u = URL(string: "\(base)/\(verb)/\(cine)/\(r.lo)/\(r.hi)") else { return }
        let prev = macQueue
        macQueue = Task { await prev?.value; _ = try? await URLSession.shared.data(from: u) }
    }
    private var macQueue: Task<Void, Never>?
    private var localEditUntil = Date.distantPast   // don't take the Mac's list while our edits are on their way

    /// The Mac holds the ranges while it is reachable. On (re)connecting, the iPad's own
    /// ranges are added to the Mac's first, so nothing marked offline is lost.
    private func syncWithMac() async {
        guard let base = macBase, let u = URL(string: base + "/status") else { macOnline = false; return }
        var req = URLRequest(url: u)
        req.timeoutInterval = 1.5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if macOnline { note("Mac link lost") }
            macOnline = false
            return
        }
        let mac = Self.parseRanges(json["allRanges"])
        // Ranges the Mac says are saved (downloaded, or saved to the CineMag): added to the iPad's own marks.
        let macSaved = Self.parseSavedKeys(json["rangesSaved"])
        if !macSaved.isSubset(of: savedRanges) { savedRanges.formUnion(macSaved) }
        if !macOnline {
            macOnline = true
            note("Mac link up")
            sendProdAreaToMac()
            sendTakeNames(takeNames.filter { k, _ in magTakes.contains { $0.key == k } })
            var pushed = false
            for (cine, list) in ranges {
                for r in list where !(mac[cine] ?? []).contains(r) {
                    pushed = true
                    if let pu = URL(string: "\(base)/putrange/\(cine)/\(r.lo)/\(r.hi)") {
                        _ = try? await URLSession.shared.data(from: pu)
                    }
                }
            }
            if pushed { return }   // read the merged list on the next poll
        }
        if mac != ranges, Date() > localEditUntil {
            ranges = mac
            if let s = selectedRange, !(mac[selectedCine] ?? []).contains(s) { selectedRange = nil; inPoint = clip.lo; outPoint = clip.hi }
        }
    }

    /// "2.39", "2.39:1", "9:16" or "4096x2160" as width ÷ height.
    static func parseRatio(_ text: String) -> Double? {
        let p = text.replacingOccurrences(of: ",", with: ".").split(whereSeparator: { ":x×/ ".contains($0) }).compactMap { Double($0) }
        let r = p.count == 2 && p[1] > 0 ? p[0] / p[1] : p.count == 1 ? p[0] : 0
        return r >= 0.2 && r <= 5 ? r : nil
    }

    /// /status "rangesSaved": {"<cine>": [{lo, hi, mac, mag}]} → "cine:lo-hi" keys of the ranges saved anywhere.
    static func parseSavedKeys(_ any: Any?) -> Set<String> {
        guard let d = any as? [String: [[String: Any]]] else { return [] }
        var out = Set<String>()
        for (cine, list) in d {
            for e in list where (e["mac"] as? Bool ?? false) || (e["mag"] as? Bool ?? false) {
                if let lo = e["lo"] as? Int, let hi = e["hi"] as? Int { out.insert("\(cine):\(lo)-\(hi)") }
            }
        }
        return out
    }

    static func parseRanges(_ any: Any?) -> [Int: [ClipRange]] {
        guard let d = any as? [String: [[Int]]] else { return [:] }
        var out: [Int: [ClipRange]] = [:]
        for (k, v) in d {
            guard let n = Int(k) else { continue }
            let list = v.compactMap { $0.count == 2 ? ClipRange(lo: $0[0], hi: $0[1]) : nil }
            if !list.isEmpty { out[n] = list }
        }
        return out
    }

    private static func loadRanges() -> [Int: [ClipRange]] {
        guard let d = UserDefaults.standard.data(forKey: "ranges"),
              let m = try? JSONDecoder().decode([String: [ClipRange]].self, from: d) else { return [:] }
        return m.mapKeys { Int($0) ?? 0 }
    }

    // MARK: - Saving

    /// One CineMag take per range, one after the other. RAM is kept: a range is part of the shot.
    func saveRangesToMag(only: [ClipRange]? = nil) {
        guard !saving, connected, magTake == nil else { return }
        let n = selectedCine, list = only ?? rangesToSave, h = host
        saving = true
        saveStatus = "Saving \(list.count) range(s) to CineMag…"
        Thread.detachNewThread { [weak self] in
            // Its own connection, so polling and transport keep running during the save.
            let c = CameraConnection(host: h)
            var msg = "Saved \(list.count) range(s) to CineMag"
            do {
                try c.connect()
                for (i, r) in list.enumerated() {
                    Self.ui { self?.saveStatus = "CineMag: range \(i + 1)/\(list.count)…" }
                    let before = PhantomProtocol.find("takes", in: (try? c.get("mag.takes")) ?? [:])?.intValue ?? -1
                    let reply = try c.command("fsave {cine:\(n), firstframe:\(r.lo), lastframe:\(r.hi)}", timeout: 15)
                    guard reply.contains("Ok") else { throw PhantomError.protocolError("CineMag refused: \(reply.trimmingCharacters(in: .whitespacesAndNewlines))") }
                    // Wait until the take lands (count goes up, mag idle) before the next one.
                    let deadline = Date().addingTimeInterval(600)
                    while true {
                        let takes = PhantomProtocol.find("takes", in: (try? c.get("mag.takes")) ?? [:])?.intValue ?? -1
                        let prog = PhantomProtocol.find("progress", in: (try? c.get("mag.progress")) ?? [:])?.intValue ?? -1
                        if before >= 0, takes > before, prog <= 0 || prog >= 100 { break }
                        if Date() > deadline { throw PhantomError.protocolError("couldn't confirm range \(i + 1) landed on the CineMag") }
                        Thread.sleep(forTimeInterval: 0.5)
                    }
                    Self.ui { self?.savedRanges.insert("\(n):\(r.id)") }
                }
            } catch {
                msg = "CineMag save stopped: \(error)"
            }
            c.close()
            Self.ui { self?.saving = false; self?.saveStatus = msg; self?.note(msg); self?.refreshMag() }
        }
    }

    /// Asks Phantom Control on the Mac to download the ranges, one .cine each. The ranges are
    /// shared, so the Mac saves the same list; with none marked it saves this in→out.
    func saveRangesToMac(only: [ClipRange]? = nil) {
        guard let base = macBase, macOnline, magTake == nil else { saveStatus = "Link the Mac in Settings to save there"; return }
        let n = selectedCine, count = (only ?? rangesToSave).count
        var paths = ["/selectcine/\(n)"]
        if let only, only.count < currentRanges.count {
            paths += only.map { "/saverange/\(n)/\($0.lo)/\($0.hi)" }   // just the ranges picked
        } else {
            if currentRanges.isEmpty { paths += ["/setin/\(inPoint)", "/setout/\(outPoint)", "/setin/\(inPoint)"] }
            paths.append("/rangesmac")
        }
        saveStatus = "Asking the Mac to download…"
        let picked = only ?? currentRanges
        Task {
            for p in paths {
                guard let u = URL(string: base + p) else { continue }
                _ = try? await URLSession.shared.data(from: u)
                try? await Task.sleep(nanoseconds: 500_000_000)   // let the Mac load the clip first
            }
            for r in picked { savedRanges.insert("\(n):\(r.id)") }
            saveStatus = "The Mac is downloading \(count) range(s)"
            note(saveStatus ?? "")
        }
    }

    // MARK: - CineMag takes

    func refreshMag() {
        Task {
            guard let list = await run({ c -> [MagTake] in
                let count = PhantomProtocol.find("takes", in: try c.get("mag.takes"))?.intValue ?? 0
                return (0..<min(count, 64)).map { i in
                    let d = (try? c.get("fc\(i)")) ?? [:]
                    // The clip name specifically (meta.name), as the Mac app reads it.
                    let name = PhantomProtocol.find("name", in: (try? c.get("fc\(i).meta.name")) ?? [:])?.stringValue ?? ""
                    let first = PhantomProtocol.find("firstfr", in: d)?.intValue ?? 0
                    let last = PhantomProtocol.find("lastfr", in: d)?.intValue ?? 0
                    let secs = PhantomProtocol.find("trigtime", in: d)?.dictValue?["secs"]?.intValue ?? 0
                    let frames = PhantomProtocol.find("frcount", in: d)?.intValue ?? (last - first + 1)
                    return MagTake(id: i, first: first, last: last, rate: PhantomProtocol.find("rate", in: d)?.intValue ?? 0,
                                   name: name, key: secs > 0 ? "\(secs)-\(frames)" : "")
                }
            }) else { return }
            magTakes = list
            // The Mac names its downloads from these (when its setting is on): resend for this mag.
            sendTakeNames(takeNames.filter { k, _ in list.contains { $0.key == k } })
        }
    }

    /// Plays a CineMag take on the SDI output; the RAM partitions are left alone.
    func selectMagTake(_ t: MagTake) {
        stop()
        selectedRange = nil
        magTake = t.id
        live = false
        inPoint = t.first; outPoint = t.last
        playFrame = t.first
        Task { await vplay(t.first, t.first) }
    }

    // MARK: - Production area (the camera's SDI box, also drawn by the Mac)

    func readProdArea() {
        Task {
            guard let v = await run({ c -> ProdArea? in
                func g(_ k: String) -> Int? { PhantomProtocol.find(k, in: (try? c.get("video.\(k)")) ?? [:])?.intValue }
                guard let w = g("pax"), let h = g("pay") else { return nil }
                return ProdArea(w: w, h: h, x: g("paox") ?? 0, y: g("paoy") ?? 0, on: (g("pamode") ?? 0) != 0)
            }) else { return }
            guard let v else {
                prodAreaOK = false
                if prodArea.w == 0 { prodArea = ProdArea(w: resW, h: resH, x: 0, y: 0, on: false) }
                return note("this camera has no production area (video.pax): Mac guide only")
            }
            prodAreaOK = true
            prodArea = v.w > 0 && v.h > 0 ? v : ProdArea(w: resW, h: resH, x: 0, y: 0, on: v.on)
            sendProdAreaToMac()
        }
    }

    /// Writes the area to the camera's SDI and to the Mac's production-area guide.
    func setProdArea(_ a: ProdArea) {
        var a = a
        a.w = min(resW, max(16, a.w)); a.h = min(resH, max(16, a.h))
        a.x = min((resW - a.w) / 2, max(-(resW - a.w) / 2, a.x))
        a.y = min((resH - a.h) / 2, max(-(resH - a.h) / 2, a.y))
        prodArea = a
        adjTask["pa"]?.cancel()
        adjTask["pa"] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)   // coalesce drags and typing
            guard !Task.isCancelled, let self else { return }
            if self.prodAreaOK {
                for (k, v) in [("pax", a.w), ("pay", a.h), ("paox", a.x), ("paoy", a.y), ("pamode", a.on ? 1 : 0)] {
                    await self.send("set video.\(k) \(v)")
                }
            }
            self.sendProdAreaToMac()
        }
    }

    /// The largest box of that width ÷ height inside the current resolution, centred.
    func fitProdArea(_ ratio: Double) {
        guard ratio > 0 else { return }
        var w = resW, h = Int(Double(resW) / ratio)
        if h > resH { h = resH; w = Int(Double(resH) * ratio) }
        setProdArea(ProdArea(w: w / 2 * 2, h: h / 2 * 2, x: 0, y: 0, on: true))
    }

    /// Mac: /prodarea/<left>/<top>/<width>/<height>/<on>, pixels of the recorded picture.
    private func sendProdAreaToMac() {
        guard let base = macBase, macOnline else { return }
        let a = prodArea, left = (resW - a.w) / 2 + a.x, top = (resH - a.h) / 2 + a.y
        guard let u = URL(string: "\(base)/prodarea/\(left)/\(top)/\(a.w)/\(a.h)/\(a.on ? 1 : 0)") else { return }
        Task { _ = try? await URLSession.shared.data(from: u) }
    }

    // MARK: - Camera picker

    /// The cameras from Settings' IP list that answer, as (ip, "model #serial").
    func findCameras() async -> [(ip: String, title: String)] {
        let ips = Array(Set(([host] + cameraIPs).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "127.0.0.1" }))
        return await withTaskGroup(of: (String, String)?.self) { g in
            for ip in ips {
                g.addTask {
                    await withCheckedContinuation { k in
                        DispatchQueue.global().async {
                            let c = CameraConnection(host: ip)
                            guard (try? c.connect(timeout: 1.5)) != nil, let info = try? c.get("info") else { c.close(); return k.resume(returning: nil) }
                            let t = "\(PhantomProtocol.find("model", in: info)?.stringValue ?? "Phantom") #\(PhantomProtocol.find("serial", in: info)?.intValue ?? 0)"
                            c.close()
                            k.resume(returning: (ip, t))
                        }
                    }
                }
            }
            var out: [(ip: String, title: String)] = []
            for await r in g { if let r { out.append((ip: r.0, title: r.1)) } }
            return out.sorted { $0.ip < $1.ip }
        }
    }

    func connect(to ip: String) {
        host = ip
        connect()
    }

    // MARK: - Video settings (the camera's SDI picture: video.adj)

    /// Reads video.adj: values are floats on VEO / Flex 4K, ×1024 on older bodies.
    func readVideoSettings() {
        Task {
            guard let d = await run({ try $0.get("video.adj") }) else { return }
            var out: [String: Double] = [:]
            adjFloat = (PhantomProtocol.find("gamma", in: d)?.doubleValue ?? 2.2) < 100
            adjFixed = []
            for c in Self.videoControls {
                guard let v = PhantomProtocol.find(c.key, in: d)?.doubleValue else { continue }
                // per key: a gain of 1 reads 1.0 as a float or 1024 fixed-point
                let fixed = c.scaled && (abs(v) > 50 || (!adjFloat && v == 0))
                if fixed { adjFixed.insert(c.key) }
                out[c.key] = fixed ? v / 1024 : v
            }
            if adj.isEmpty { note("video.adj keys: \((d["adj"]?.dictValue ?? d).keys.sorted().joined(separator: " "))") }   // what this body offers
            adj = out
        }
    }

    func setVideo(_ key: String, _ value: Double) {
        guard let c = Self.videoControls.first(where: { $0.key == key }) else { return }
        let v = min(c.max, max(c.min, value))
        adj[key] = v
        adjTask[key]?.cancel()
        adjTask[key] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)   // coalesce slider drags
            guard !Task.isCancelled, let self else { return }
            let text = c.scaled ? (!self.adjFixed.contains(key) ? String(format: "%.4f", v) : String(Int((v * 1024).rounded())))
                                : String(Int(v.rounded()))
            await self.send("set video.adj.\(key) \(text)")
        }
    }

    struct VideoControl { let key, label: String; let min, max, neutral: Double; let scaled: Bool }
    /// The same keys and ranges the Mac app's develop panel uses (ImageAdjust); shown only if the camera reports them.
    static let videoControls: [VideoControl] = [
        .init(key: "gamma", label: "Gamma", min: 0.1, max: 4, neutral: 2.22, scaled: true),
        .init(key: "toe", label: "Toe", min: 0.1, max: 2, neutral: 1, scaled: true),
        .init(key: "offset", label: "Offset", min: -1, max: 1, neutral: 0, scaled: true),
        .init(key: "flare", label: "Flare", min: -1, max: 1, neutral: 0, scaled: true),
        .init(key: "sat", label: "Saturation", min: 0, max: 2, neutral: 1, scaled: true),
        .init(key: "hue", label: "Hue (°)", min: -180, max: 180, neutral: 0, scaled: false),
        .init(key: "wbtemp", label: "Colour temperature (K)", min: 2000, max: 11000, neutral: 5600, scaled: false),
        // shortcut: CC range guessed (−1…1, 0 neutral); check against the camera's own menu.
        .init(key: "wbcc", label: "CC (green ↔ magenta)", min: -1, max: 1, neutral: 0, scaled: true),
        .init(key: "red", label: "Red gain", min: 0.25, max: 4, neutral: 1, scaled: true),
        .init(key: "blue", label: "Blue gain", min: 0.25, max: 4, neutral: 1, scaled: true),
    ]
    static let whiteBalanceKeys: Set<String> = ["wbtemp", "wbcc", "red", "blue"]

    nonisolated private static func ui(_ b: @escaping @MainActor () -> Void) { Task { @MainActor in b() } }
}

private extension Dictionary {
    func mapKeys<K: Hashable>(_ f: (Key) -> K) -> [K: Value] {
        Dictionary<K, Value>(map { (f($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
    }
}
