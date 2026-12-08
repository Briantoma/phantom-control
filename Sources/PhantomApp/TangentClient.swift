import Foundation
import Network

/// Tangent panel support: connects to Tangent Hub (Element, Wave, Ripple) or to Panel Hub
/// (Blackmagic Micro Color Panel), which both listen on 127.0.0.1:64246.
///
/// Managed mode: the app publishes its controls in a controls.xml, the user lays them out in
/// Tangent Mapper (or Panel Hub's Mapping), and the Hub sends back action presses, parameter
/// turns and jog/shuttle. Protocol (TUBE 3.x): frames are a 4-byte big-endian length plus a
/// payload of 4-byte big-endian fields; strings are a 4-byte length plus bytes; floats IEEE.
@MainActor
final class TangentClient {
    static let appName = "Phantom Control"

    private weak var model: CameraModel?
    private var conn: NWConnection?
    private var buffer = Data()
    private var settingsWork: DispatchWorkItem?
    private var playheadRemainder: Float = 0
    // Hidden setting for tests: a fake hub can run beside the real one.
    private let port = UInt16(UserDefaults.standard.integer(forKey: "tangentPort")).nonZero ?? 64246

    init(model: CameraModel) { self.model = model }

    // MARK: - Controls (published in controls.xml)

    private enum Kind { case action, parameter(min: Double, max: Double, step: Double) }
    private struct Control { let id: UInt32; let name: String; let kind: Kind }

    private static let mode: UInt32 = 0x0001_0001
    private enum A {   // actions
        static let playPause: UInt32 = 0x0002_0001, playForward: UInt32 = 0x0002_0002, playReverse: UInt32 = 0x0002_0003
        static let stop: UInt32 = 0x0002_0004, back1: UInt32 = 0x0002_0005, fwd1: UInt32 = 0x0002_0006
        static let back10: UInt32 = 0x0002_0007, fwd10: UInt32 = 0x0002_0008
        static let markIn: UInt32 = 0x0002_0009, markOut: UInt32 = 0x0002_000A, addRange: UInt32 = 0x0002_000B
        static let prevRange: UInt32 = 0x0002_000C, nextRange: UInt32 = 0x0002_000D
        static let rangesMac: UInt32 = 0x0002_000E, rangesMag: UInt32 = 0x0002_000F
        static let modeRange: UInt32 = 0x0002_0010, modeAll: UInt32 = 0x0002_0011, modeClip: UInt32 = 0x0002_0012
        static let loop: UInt32 = 0x0002_0013, trigger: UInt32 = 0x0002_0014, live: UInt32 = 0x0002_0015
        static let clearInOut: UInt32 = 0x0002_0016
        static let clearRAM: UInt32 = 0x0002_0017, deleteCine: UInt32 = 0x0002_0018, confirm: UInt32 = 0x0002_0019
    }
    private enum P {   // parameters
        static let rate: UInt32 = 0x0003_0001, shutter: UInt32 = 0x0003_0002, ei: UInt32 = 0x0003_0003
        static let speed: UInt32 = 0x0003_0004, playhead: UInt32 = 0x0003_0005
    }

    private static let controls: [Control] = [
        .init(id: A.playPause, name: "Play / Pause", kind: .action),
        .init(id: A.playForward, name: "Play Forward (L)", kind: .action),
        .init(id: A.playReverse, name: "Play Reverse (J)", kind: .action),
        .init(id: A.stop, name: "Stop (K)", kind: .action),
        .init(id: A.back1, name: "Step Back", kind: .action),
        .init(id: A.fwd1, name: "Step Forward", kind: .action),
        .init(id: A.back10, name: "Back 10 Frames", kind: .action),
        .init(id: A.fwd10, name: "Forward 10 Frames", kind: .action),
        .init(id: A.markIn, name: "Mark In", kind: .action),
        .init(id: A.markOut, name: "Mark Out", kind: .action),
        .init(id: A.addRange, name: "Add Range", kind: .action),
        .init(id: A.prevRange, name: "Previous Range", kind: .action),
        .init(id: A.nextRange, name: "Next Range", kind: .action),
        .init(id: A.rangesMac, name: "Save Ranges to Mac", kind: .action),
        .init(id: A.rangesMag, name: "Save Ranges to CineMag", kind: .action),
        .init(id: A.modeRange, name: "Play Mode In-Out", kind: .action),
        .init(id: A.modeAll, name: "Play Mode All Ranges", kind: .action),
        .init(id: A.modeClip, name: "Play Mode Whole Clip", kind: .action),
        .init(id: A.loop, name: "Loop On/Off", kind: .action),
        .init(id: A.trigger, name: "Trigger", kind: .action),
        .init(id: A.live, name: "Go Live", kind: .action),
        .init(id: A.clearInOut, name: "Clear In/Out", kind: .action),
        .init(id: A.clearRAM, name: "Erase All RAM (hold, then Confirm)", kind: .action),
        .init(id: A.deleteCine, name: "Erase Selected Cine (hold, then Confirm)", kind: .action),
        .init(id: A.confirm, name: "Confirm Erase", kind: .action),
        .init(id: P.rate, name: "Frame Rate", kind: .parameter(min: 1, max: 100_000, step: 1)),
        .init(id: P.shutter, name: "Shutter Angle", kind: .parameter(min: 1, max: 360, step: 1)),
        .init(id: P.ei, name: "Exposure Index", kind: .parameter(min: 0, max: 100_000, step: 1)),
        .init(id: P.speed, name: "Playback Speed", kind: .parameter(min: 0.05, max: 5, step: 0.01)),
        .init(id: P.playhead, name: "Playhead", kind: .parameter(min: -1_000_000, max: 1_000_000, step: 1)),
    ]

    static func controlsXML() -> String {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        let hex = { (v: UInt32) in String(format: "0x%08X", v) }
        var x = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <TangentWave fileType="ControlSystem" fileVersion="3.0">
            <Capabilities>
                <Jog enabled="true"/>
                <Shuttle enabled="true"/>
                <StatusDisplay lineCount="3"/>
            </Capabilities>
            <Modes>
                <Mode id="\(hex(mode))"><Name>Phantom</Name></Mode>
            </Modes>
            <Controls>
                <Group name="Phantom Control">

        """
        for c in controls {
            switch c.kind {
            case .action:
                x += "            <Action id=\"\(hex(c.id))\"><Name>\(esc(c.name))</Name></Action>\n"
            case .parameter(let lo, let hi, let step):
                x += "            <Parameter id=\"\(hex(c.id))\"><Name>\(esc(c.name))</Name>"
                    + "<MinValue>\(lo)</MinValue><MaxValue>\(hi)</MaxValue><StepSize>\(step)</StepSize></Parameter>\n"
            }
        }
        return x + "        </Group>\n    </Controls>\n</TangentWave>\n"
    }

    /// ~/Library/Application Support/Phantom Control/Tangent, holding controls.xml (rewritten every start
    /// so it always matches this build) and the user folder where Tangent Mapper keeps its maps.
    private static func systemFolder() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Phantom Control/Tangent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("User"), withIntermediateDirectories: true)
        try? controlsXML().write(to: dir.appendingPathComponent("controls.xml"), atomically: true, encoding: .utf8)
        return dir
    }

    // MARK: - Connection

    func start() {
        guard conn == nil else { return }
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        conn = c
        buffer.removeAll()
        c.stateUpdateHandler = { [weak self] st in
            Task { @MainActor in
                switch st {
                case .failed, .cancelled: self?.retry()
                case .waiting: c.cancel()    // no hub yet
                default: break
                }
            }
        }
        receive(on: c)
        c.start(queue: .main)
    }

    /// No hub, or the hub went away (Panel Hub hands over to Tangent Hub when the Micro is unplugged).
    private func retry() {
        conn = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.start() }
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, self.conn === c else { return }
                if let data { self.feed(data) }
                if done || error != nil { c.cancel(); return }
                self.receive(on: c)
            }
        }
    }

    private func feed(_ data: Data) {
        buffer.append(data)
        while buffer.count >= 4 {
            let len = Int(Self.u32(buffer, 0))
            guard len < 1 << 20 else { buffer.removeAll(); return }   // garbage: drop it
            guard buffer.count >= 4 + len else { return }
            let payload = buffer.subdata(in: buffer.startIndex + 4 ..< buffer.startIndex + 4 + len)
            buffer.removeSubrange(buffer.startIndex ..< buffer.startIndex + 4 + len)
            handle(payload)
        }
    }

    private static func u32(_ d: Data, _ at: Int) -> UInt32 {
        let s = d.startIndex + at
        return UInt32(d[s]) << 24 | UInt32(d[s + 1]) << 16 | UInt32(d[s + 2]) << 8 | UInt32(d[s + 3])
    }

    private func send(_ fields: [Field]) {
        var p = Data()
        for f in fields {
            switch f {
            case .int(let v): p.append(contentsOf: withUnsafeBytes(of: v.bigEndian, Array.init))
            case .float(let v): p.append(contentsOf: withUnsafeBytes(of: v.bitPattern.bigEndian, Array.init))
            case .string(let s):
                let b = Data(s.utf8)
                p.append(contentsOf: withUnsafeBytes(of: UInt32(b.count).bigEndian, Array.init))
                p.append(b)
            }
        }
        var frame = Data(withUnsafeBytes(of: UInt32(p.count).bigEndian, Array.init))
        frame.append(p)
        conn?.send(content: frame, completion: .idempotent)
    }
    private enum Field { case int(UInt32), float(Float), string(String) }

    // MARK: - Hub messages

    /// Each hub frame carries one command; we only read the fields we need.
    private func handle(_ p: Data) {
        guard p.count >= 4 else { return }
        let arg = { (i: Int) -> UInt32 in p.count >= 4 * (i + 2) ? Self.u32(p, 4 * (i + 1)) : 0 }
        switch Self.u32(p, 0) {
        case 0x01:   // InitiateComms: introduce ourselves, then every parameter's value
            let dir = Self.systemFolder()
            send([.int(0x81), .string(Self.appName), .string(dir.path), .string(dir.appendingPathComponent("User").path)])
            send([.int(0x85), .int(Self.mode)])
            for c in Self.controls { if case .parameter = c.kind { sendValue(c.id) } }
        case 0x02: parameterChange(arg(0), Float(bitPattern: arg(1)))
        case 0x03: parameterReset(arg(0))
        case 0x04: sendValue(arg(0))       // ParameterValueRequest
        case 0x08: press(arg(0))           // ActionOn
        case 0x0B: release(arg(0))         // ActionOff
        case 0x0A:                         // Transport: jog counts, shuttle position
            transport(jog: Int32(bitPattern: arg(0)), shuttle: Int32(bitPattern: arg(1)))
        default: break
        }
    }

    private func value(_ id: UInt32) -> Float? {
        guard let m = model else { return nil }
        switch id {
        case P.rate: return Float(m.frameRate)
        case P.shutter: return Float(m.shutterAngle)
        case P.ei: return Float(m.baseEI * m.videoGain / 1024)
        case P.speed: return Float(m.playbackSpeed)
        case P.playhead: return Float(m.playFrame)
        default: return nil
        }
    }

    private func sendValue(_ id: UInt32) {
        guard let v = value(id) else { return }
        send([.int(0x82), .int(id), .float(v), .int(0)])
    }

    // Trigger and the erase keys act on how long they're held: a 1.5 s hold arms an erase
    // (Confirm then does it); a short Trigger press fires on release, or on press if set.
    private var holdWork: [UInt32: DispatchWorkItem] = [:]
    private var heldLong: Set<UInt32> = []
    private static let holdKeys: [UInt32: CameraModel.ArmedErase] =
        [A.trigger: .eraseRearm, A.clearRAM: .clearRAM, A.deleteCine: .deleteCine]

    private func press(_ id: UInt32) {
        guard let m = model else { return }
        guard let erase = Self.holdKeys[id] else {
            if id == A.confirm { m.confirmErase() } else { m.disarmErase(); action(id) }
            return
        }
        m.disarmErase()
        if id == A.trigger && m.triggerOnPress { m.trigger() }
        heldLong.remove(id)
        let w = DispatchWorkItem { [weak self] in
            self?.heldLong.insert(id)
            self?.model?.armErase(erase)
        }
        holdWork[id]?.cancel()
        holdWork[id] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }

    private func release(_ id: UInt32) {
        guard Self.holdKeys[id] != nil else { return }
        holdWork[id]?.cancel(); holdWork[id] = nil
        if id == A.trigger, !heldLong.contains(id), let m = model, !m.triggerOnPress { m.trigger() }
        heldLong.remove(id)
    }

    private func action(_ id: UInt32) {
        guard let m = model else { return }
        switch id {
        case A.playPause: m.isPlaying ? m.stopPlayback() : m.startPlayback()
        case A.playForward: m.shuttle("l")
        case A.playReverse: m.shuttle("j")
        case A.stop: m.shuttle("k")
        case A.back1: m.stepFrame(-1)
        case A.fwd1: m.stepFrame(1)
        case A.back10: m.stepFrame(-10)
        case A.fwd10: m.stepFrame(10)
        case A.markIn: m.markIn()
        case A.markOut: m.markOut()
        case A.addRange: m.addRange()
        case A.prevRange: m.selectNeighbourRange(-1)
        case A.nextRange: m.selectNeighbourRange(1)
        case A.rangesMac: m.saveRangesToMac()
        case A.rangesMag: m.saveRangesToMag()
        case A.modeRange: m.playMode = .range
        case A.modeAll: m.playMode = .allRanges
        case A.modeClip: m.playMode = .wholeClip
        case A.loop: m.loopPlayback.toggle()
        case A.live: m.goLive()
        case A.clearInOut: m.clearInOut()
        default: return
        }
        sendValue(P.playhead)
    }

    private func parameterChange(_ id: UInt32, _ inc: Float) {
        guard let m = model, inc.isFinite else { return }
        switch id {
        case P.rate:
            m.frameRate = min(100_000, max(1, m.frameRate + Int(inc.rounded(.awayFromZero))))
            applySoon()
        case P.shutter:
            m.shutterAngle = min(360, max(1, m.shutterAngle + Double(inc)))
            applySoon()
        case P.ei:
            // Steps through the camera's EI ladder, one notch per turn direction.
            let choices = m.eiChoices
            let cur = m.baseEI * m.videoGain / 1024
            guard !choices.isEmpty else { return }
            let i = choices.firstIndex { $0 >= cur } ?? choices.count - 1
            m.setEI(choices[min(choices.count - 1, max(0, i + (inc > 0 ? 1 : -1)))])
        case P.speed:
            m.playbackSpeed = min(5, max(0.05, m.playbackSpeed + Double(inc)))
        case P.playhead:
            playheadRemainder += inc
            let n = Int(playheadRemainder.rounded(.towardZero))
            guard n != 0 else { return }
            playheadRemainder -= Float(n)
            m.stepFrame(n)
        default: return
        }
        sendValue(id)
    }

    private func parameterReset(_ id: UInt32) {
        guard let m = model else { return }
        switch id {
        case P.shutter: m.shutterAngle = 180; applySoon()
        case P.speed: m.playbackSpeed = 1
        case P.ei: if m.baseEI > 0 { m.setEI(m.baseEI) }
        default: return
        }
        sendValue(id)
    }

    private func transport(jog: Int32, shuttle: Int32) {
        guard let m = model else { return }
        // A jog turn arrives with shuttle 0: only treat shuttle when nothing was jogged.
        if jog != 0 { m.stepFrame(Int(jog)); sendValue(P.playhead); return }
        // Shuttle ring: centre stops, each notch either side doubles the speed (1×, 2×, 4×).
        if shuttle == 0 { if m.isPlaying { m.stopPlayback() }; return }
        m.playReverse = shuttle < 0
        m.playbackSpeed = min(4, Double(1 << min(2, Int(abs(shuttle)) - 1)))
        if !m.isPlaying { m.startPlayback() }
    }

    /// Frame rate and shutter changes reach the camera once the knob rests: applying
    /// settings aborts and re-arms recording, so not on every count.
    private func applySoon() {
        settingsWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.model?.applySettings() }
        settingsWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }
}

private extension UInt16 {
    var nonZero: UInt16? { self == 0 ? nil : self }
}
