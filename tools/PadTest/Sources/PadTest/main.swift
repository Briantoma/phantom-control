import Foundation
import PhantomCore

let MAC = "http://127.0.0.1:8989"
func mac(_ path: String) async -> [String: Any] {
    let (d, _) = try! await URLSession.shared.data(from: URL(string: MAC + path)!)
    return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
}
@MainActor func macRanges() async -> [Int: [PadModel.ClipRange]] { PadModel.parseRanges((await mac("/status"))["allRanges"]) }
func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { exit(1) } }
typealias R = PadModel.ClipRange

@MainActor func run() async {
    // production-area ratios as typed on the iPad
    for (t, r) in [("2.39", 2.39), ("2.39:1", 2.39), ("9:16", 0.5625), ("4096x2160", 4096.0 / 2160), ("1,85", 1.85)] {
        check(abs((PadModel.parseRatio(t) ?? 0) - r) < 0.001, "ratio \(t)")
    }
    check(PadModel.parseRatio("abc") == nil && PadModel.parseRatio("0") == nil, "bad ratios refused")
    // the Mac's /status "rangesSaved" (decoded the way JSONSerialization gives it)
    let saved = try! JSONSerialization.jsonObject(with: Data(#"{"1":[{"lo":-187,"hi":-154,"mac":true,"mag":false},{"lo":0,"hi":9,"mac":false,"mag":false}],"2":[{"lo":5,"hi":8,"mac":false,"mag":true}]}"#.utf8))
    check(PadModel.parseSavedKeys(saved) == ["1:-187--154", "2:5-8"], "rangesSaved keeps only saved ranges")
    check(PadModel.parseSavedKeys(nil).isEmpty, "rangesSaved missing on an older Mac")
    if CommandLine.arguments.count < 2 { print("parser checks only"); exit(0) }   // no Mac app folder
    if CommandLine.arguments[1] == "--camera" { await realCamera(CommandLine.arguments[2]); exit(0) }
    let m = PadModel()
    m.ranges = [:]
    m.macURL = ""
    let out = URL(fileURLWithPath: CommandLine.arguments[1])   // the Mac app's saveFolder for this run
    for (c, list) in await macRanges() { for r in list { _ = await mac("/delrange/\(c)/\(r.lo)/\(r.hi)") } }  // leftovers from earlier runs
    m.connect(demo: true)               // the Mac app already serves the demo camera: share it
    await sleep(3)
    check(m.connected && m.title.contains("Demo"), "connects: \(m.title)")
    check(m.cines.first?.stored == true && m.clip == (-200, 99), "C1 stored -200…99: \(m.cines)")

    // marks and a range, offline
    m.seek(-100); m.markIn(); m.seek(-50); m.markOut()   // IN starts a range, OUT closes it
    check(m.currentRanges == [R(lo: -100, hi: -50)], "iPad range added offline")

    // link up: the offline range is merged into the Mac's
    m.macURL = MAC
    await sleep(3.5)
    check(m.macOnline, "Mac link up")
    check((await macRanges())[1]?.contains(R(lo: -100, hi: -50)) == true, "offline range pushed to the Mac")

    // a range marked on the Mac shows up on the iPad
    _ = await mac("/selectcine/1"); await sleep(1.5)   // the Mac marks on the clip it shows
    for p in ["/seek/20", "/markout", "/seek/0", "/markin", "/addrange"] { _ = await mac(p); await sleep(0.3) }
    await sleep(2.5)
    check(m.currentRanges.contains(R(lo: 0, hi: 20)), "Mac range reaches the iPad: \(m.currentRanges)")

    // add and remove on the iPad while linked
    m.selectedRange = nil; m.seek(40); m.markIn(); m.seek(60); m.markOut()
    m.removeRange(R(lo: -100, hi: -50))
    await sleep(2.5)
    let mr = (await macRanges())[1] ?? []
    check(mr.contains(R(lo: 40, hi: 60)) && !mr.contains(R(lo: -100, hi: -50)), "iPad add/remove reach the Mac: \(mr)")
    check(Set(m.currentRanges) == Set(mr), "both sides agree: \(m.currentRanges)")

    // All Ranges playback stays inside the ranges and visits both
    m.playMode = .allRanges; m.loop = true
    m.seek(0)
    m.play()
    var seen: [Int] = []
    for _ in 0..<60 { await sleep(0.1); seen.append(m.playFrame) }
    let inside = seen.allSatisfy { f in m.currentRanges.contains { $0.lo <= f && f <= $0.hi } }
    check(m.isPlaying && inside, "plays inside ranges only")
    check(seen.contains { $0 <= 20 } && seen.contains { $0 >= 40 }, "visits both ranges: \(Set(seen).sorted())")

    // J reverse, K stop
    m.shuttle("j"); await sleep(0.3)
    let a = m.playFrame; await sleep(0.5); let b = m.playFrame
    check(m.isPlaying && m.reverse && b < a || (b > a + 5), "J plays backwards (\(a) → \(b))")  // b > a: wrapped to the range end
    let probe = CameraConnection(host: "127.0.0.1")
    try? probe.connect()
    func camStep() -> Int? { PhantomProtocol.find("step", in: (try? probe.get("video.play.step")) ?? [:])?.intValue }
    check(camStep() == -1, "camera plays backwards itself (step \(camStep() ?? 0)), no per-frame vplay")
    m.shuttle("j"); await sleep(0.4)
    check(camStep() == -2, "J again: 2× backwards (step \(camStep() ?? 0))")
    m.shuttle("k"); await sleep(0.3)
    check(!m.isPlaying && !m.reverse && m.speed == 1, "K stops")
    check(camStep() == 1, "K leaves the camera playing forwards (step \(camStep() ?? 0))")
    probe.close()

    // settings: frame rate and shutter angle reach the camera, angle kept
    m.rate = 2000; m.shutterAngle = 90; m.settingsEdited()
    await sleep(3.5)
    let s = await mac("/status")
    check(s["rate"] as? Int == 2000 && s["shutter"] as? Int == 90, "settings on the camera: \(s["rate"] ?? "?") fps \(s["shutter"] ?? "?")°")
    check(m.rate == 2000 && m.shutterAngle == 90, "iPad still shows them after re-reading")
    // the other device's change shows here within a couple of seconds
    _ = await mac("/rate/1000"); await sleep(3)
    check(m.rate == 1000, "Mac's rate change shows on the iPad: \(m.rate)")

    // playback buttons, spring shuttle, jumps in playback time
    let probe2 = CameraConnection(host: "127.0.0.1"); try? probe2.connect()
    func step2() -> Int? { PhantomProtocol.find("step", in: (try? probe2.get("video.play.step")) ?? [:])?.intValue }
    m.playMode = .wholeClip
    m.shuttle(position: -4); await sleep(0.5)
    check(m.isPlaying && m.reverse && step2() == -8, "shuttle -4 plays backwards at 8× (step \(step2() ?? 0))")
    m.shuttle(position: 6); await sleep(0.5)
    check(step2() == 32, "shuttle +6 plays at 32× (step \(step2() ?? 0))")
    m.shuttle(position: 0); await sleep(0.4)
    check(!m.isPlaying && step2() == 1, "shuttle released: stopped")
    m.playBackward(); await sleep(0.5)
    check(m.isPlaying && m.reverse && step2() == -1, "Reverse button plays backwards at 1×")
    m.playForward(); await sleep(0.5)
    check(m.isPlaying && !m.reverse && step2() == 1, "Play button plays forwards at 1×")
    probe2.close()
    m.playbackFPS = 25; m.jumpSeconds = 1
    m.seek(-150); m.jump(1); await sleep(0.3)
    check(m.playFrame == -125, "jump +1 s at 25 fps = 25 frames: \(m.playFrame)")
    m.jump(-1); m.jump(-1)
    check(m.playFrame == -175, "jump −2 s: \(m.playFrame)")

    // shutter as 1/x s, post-trigger against capacity
    m.setShutterFraction(2000)
    check(m.rate == 1000 && abs(m.shutterAngle - 180) < 0.01 && m.shutterDenominator == 2000, "1/2000 at 1000 fps = 180°: \(m.shutterAngle)°")
    await sleep(3)
    check(m.capacity > 0, "partition capacity read: \(m.capacity) frames")
    m.setPostTrigger(100)
    check(m.postTrigger == 100 && m.preTrigger == m.capacity - 100, "post 100 → pre \(m.preTrigger)")
    m.setPostTrigger(m.capacity + 500)
    check(m.postTrigger == m.capacity && m.preTrigger == 0, "post-trigger capped at capacity")
    m.setPostTrigger(100); await sleep(3)

    // saves: the Mac downloads the shared ranges; CineMag takes
    m.selectedCine = 1; await sleep(1)
    m.saveRangesToMac()
    var files: [String] = []
    for _ in 0..<60 {
        await sleep(0.5)
        files = (FileManager.default.enumerator(atPath: out.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".cine") }
        if files.count >= 2 { break }
    }
    await sleep(1)
    check(files.count == 2, "the Mac saved two .cine files: \(files) (\(m.saveStatus ?? ""))")
    m.saveRangesToMag()
    while m.saving { await sleep(0.3) }
    check(m.saveStatus == "Saved 2 range(s) to CineMag", m.saveStatus ?? "")

    // hold-trigger erase: RAM cleared, recording again
    m.eraseRAMAndArm(); await sleep(3)
    check(m.ranges.isEmpty || m.ranges.values.allSatisfy(\.isEmpty), "ranges cleared")
    check(m.cines.first { $0.id == 1 }?.stored == false, "C1 no longer holds a clip: \(m.cines)")
    check(m.cines.contains { $0.state.contains("Recording") || $0.state.contains("WTR") || $0.state.contains("ACT") }, "a partition is recording: \(m.cines)")
    print("all good")
    exit(0)
}
/// DESTRUCTIVE: the iPad model on a real camera (erases RAM, records, triggers).
/// swift run PadTest --camera <ip>. Restores rate, shutter, gain, post-trigger, WB and 1 partition.
@MainActor func realCamera(_ ip: String) async {
    var fails: [String] = []
    func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { fails.append(what) } }  // keep going: restore at the end
    let probe = CameraConnection(host: ip); try! probe.connect()
    func get(_ k: String) -> PhValue? { PhantomProtocol.find(String(k.split(separator: ".").last!), in: (try? probe.get(k)) ?? [:]) }
    func num(_ k: String) -> Double { get(k)?.doubleValue ?? .nan }
    func c1() -> [String] { get("c1.state")?.flagsValue ?? [] }
    func until(_ t: Double = 5, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(t)
        while Date() < end { if cond() { return true }; await sleep(0.2) }
        return cond()
    }
    let rate0 = Int(num("defc.rate")), exp0 = Int(num("defc.exp")), pt0 = Int(num("defc.ptframes"))
    let wbKeys = ["wbred", "wbblue", "wbtemp"]
    let wb0 = Dictionary(uniqueKeysWithValues: wbKeys.map { ($0, (try? probe.command("get video.adj.\($0)")) ?? "") })

    let m = PadModel()
    m.ranges = [:]; m.macURL = ""; m.host = ip
    m.connect(); await sleep(4)
    check(m.connected && m.title.contains("VEO"), "connects: \(m.title)")

    // settings: rate, shutter, EI, post-trigger
    m.rate = 24; m.shutterAngle = 90; m.settingsEdited()
    check(await until(6) { num("defc.rate") == 24 && abs(num("defc.exp") - 90 / 360 / 24 * 1e9) < 2e5 },
          "24 fps 90° on the camera (exp \(num("defc.exp") / 1e6) ms)")
    let base = m.eiChoices.first ?? 0
    m.setEI(base * 2)
    check(await until { abs(num("video.adj.gain") - 2) < 0.01 }, "EI \(base * 2) = gain 2 (\(num("video.adj.gain")))")
    m.setEI(base)
    check(await until { abs(num("video.adj.gain") - 1) < 0.01 }, "EI back to base: gain 1")
    m.setPostTrigger(0)
    check(await until(6) { num("defc.ptframes") <= 1 }, "post-trigger ≤ 1, the camera's minimum")

    // partitions: 2 then 1 (each re-arms RAM 1)
    m.setPartitions(2)
    check(await until(25) { num("cam.cines") == 2 && c1().contains("WTR") }, "2 partitions, RAM 1 recording (\(c1()))")
    check(await until(5) { m.cines.count == 2 }, "iPad shows 2 partitions")
    m.setPartitions(1)
    check(await until(25) { num("cam.cines") == 1 && c1().contains("WTR") }, "1 partition, RAM 1 recording")

    // trigger the take, play it back
    await sleep(3)
    m.selectedCine = 1; m.trigger()
    check(await until(20) { c1().contains("STR") }, "trigger stores RAM 1 (\(c1()))")
    check(await until(5) { m.cines.first?.stored == true }, "iPad sees it stored")
    let lo = Int(num("c1.firstfr")), n = Int(num("c1.frcount")), hi = lo + n - 1
    check(n > 20, "\(n) frames \(lo)…\(hi)")
    m.enterPlayback(); await sleep(2)
    check(await until { m.clip == (lo, hi) }, "iPad clip \(m.clip)")
    m.playMode = .wholeClip; m.seek(lo); await sleep(0.5)
    check(num("video.play.fn") == Double(lo), "seek on the camera (\(num("video.play.fn")))")
    m.step(5); await sleep(0.5)
    check(num("video.play.fn") == Double(lo + 5), "step +5")
    m.play(); await sleep(0.8)
    let f1 = num("video.play.fn"); await sleep(0.6); let f2 = num("video.play.fn")
    check(m.isPlaying && f2 > f1, "plays forwards \(f1) → \(f2)")
    m.shuttle("j"); await sleep(0.6)
    check(num("video.play.step") == -1 && m.reverse, "J: camera reverse")
    m.shuttle("k")
    check(!m.isPlaying, "K stops")
    check(await until(3) { num("video.play.step") == 1 }, "K: camera back to step 1")

    // in/out = camera save range
    m.seek(lo + 4); m.markIn(); m.seek(lo + 12); m.markOut()
    await sleep(4)   // the Mac app on the same camera used to overwrite it within a second
    check(await until { num("auto.firstframe") == Double(lo + 4) && num("auto.lastframe") == Double(lo + 12) },
          "in/out = save range (\(num("auto.firstframe"))…\(num("auto.lastframe")))")

    // camera white balance, then restore it
    m.wbSpot = .init(x: 0.5, y: 0.5); m.autoWhiteBalance(); await sleep(3)
    check(m.status.contains("White balanced"), "white balance: \(m.status)")
    for k in wbKeys { _ = try? probe.command("set video.adj.\(k) \(wb0[k]!.split(separator: ":").last!.trimmingCharacters(in: .whitespacesAndNewlines))") }

    // go live, erase and re-arm
    m.goLive(); await sleep(1)
    check(num("video.play.live") == 1, "Go Live")
    m.eraseRAMAndArm()
    check(await until(10) { !c1().contains("STR") && c1().contains("WTR") }, "erase RAM & arm: recording again (\(c1()))")
    _ = try? probe.command("trig")   // store the re-armed take (post-trigger is 1 here): leaves a clip for the Mac tests
    _ = await until(15) { c1().contains("STR") }

    // restore
    m.disconnect()
    for c in ["set defc.rate \(rate0)", "set defc.exp \(exp0)", "set defc.ptframes \(pt0)",
              "set c0.rate \(rate0)", "set c0.exp \(exp0)", "set c0.ptframes \(pt0)", "set video.adj.gain 1"] { _ = try? probe.command(c) }
    check(num("defc.rate") == Double(rate0) && num("defc.ptframes") == Double(pt0), "restored \(rate0) fps, post \(pt0)")
    probe.close()
    print(fails.isEmpty ? "all good" : "\(fails.count) failed: \(fails)")
}
Task { await run() }
RunLoop.main.run()
