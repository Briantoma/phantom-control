import Foundation
import Darwin

/// A pretend Phantom on 127.0.0.1:7115, so the app can be tried without a camera.
/// Speaks the same text protocol as a real one (and as tools/fake_camera.py): one stored
/// clip in C1, an empty C2, a CineMag, SDI playback that moves `video.play.fn`,
/// record / trigger / delete, and settings that stick. Frames are a moving test pattern.
public final class DemoCamera {
    public static let shared = DemoCamera()
    public static let port: UInt16 = 7115

    public private(set) var running = false
    private let lock = NSLock()
    private var playGeneration = 0
    private static let W = 512, H = 288

    // Values are reply text, or nested dictionaries (sent as `{ k : v, … }`).
    private var state: [String: Any] = [:]

    private init() { reset() }

    private func reset() {
        let res = "\(Self.W) x \(Self.H)"
        func clip(_ flags: String, stored: Bool) -> [String: Any] {
            ["state": "{ \(flags) }", "firstfr": stored ? "-200" : "0", "lastfr": stored ? "99" : "0",
             "frcount": stored ? "300" : "0", "res": res, "rate": "1000", "exp": "500000", "ptframes": "100",
             "frsize": "147456", "frspace": "442368000"]   // room for 3000 frames
        }
        state = [
            "info": ["model": "\"Phantom Demo\"", "serial": "4242", "name": "\"demo\"", "features": "\"attach\"",
                     "cinemem": "8", "xinc": "64", "yinc": "4", "xmax": "2560", "ymax": "1600", "xmin": "64",
                     "ymin": "8", "baseei": "320", "maxcines": "2", "sensor": "1", "cfa": "0", "videosystems": "20 21 36 44 1073741892 1073741893 1073741900"],
            "cam": ["cines": "2", "timezone": "0", "tc": "\"00:00:00:00\""],
            "defc": ["res": res, "rate": "1000", "exp": "500000", "ptframes": "100", "edrexp": "0", "shoff": "0"],
            "c0": clip("RDY", stored: false),
            "c1": clip("STR", stored: true),
            "c2": clip("RDY", stored: false),
            "mag": ["takes": "0", "progress": "0", "size": "1000000000", "used": "0", "state": "4", "protect": "0"],
            "video": ["system": "20", "play": ["fn": "0", "speed": "1", "step": "1", "live": "1", "cine": "1"],
                      "adj": ["gamma": "2.22", "toe": "1", "offset": "0", "flare": "0", "sat": "1", "hue": "0",
                              "wbtemp": "5600", "gain": "1"]],   // VEO-style float gain (1 = native); it reports wbtemp like a VEO
        ]
    }

    /// Starts listening (once). Throws if the port is taken, e.g. by tools/fake_camera.py.
    public func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PhantomError.socketError("demo camera socket") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw PhantomError.socketError("demo camera: port \(Self.port) is busy")
        }
        running = true
        Thread.detachNewThread { [weak self] in
            while true {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { continue }
                var off: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &off, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { self?.serve(c) }
            }
        }
    }

    // MARK: - One client

    private func serve(_ fd: Int32) {
        var data: Int32 = -1
        var pending = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        defer { Darwin.close(fd); if data >= 0 { Darwin.close(data) } }
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { return }
            pending.append(contentsOf: buf[0..<n])
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                pending.removeSubrange(pending.startIndex...nl)
                guard !line.isEmpty else { continue }
                if line.hasPrefix("img") {
                    // Reply first, then the pixels on the data channel.
                    let a = Self.ints(line)
                    let wide = line.contains("fmt")      // fmt:P16 = 16-bit; no fmt = 8-bit
                    let start = a["start"] ?? 0, cnt = max(1, a["cnt"] ?? 1)
                    sendAll(fd, "Ok! { cine : \(a["cine"] ?? 0), res : \(Self.W) x \(Self.H), fmt : \(wide ? "P16" : "8") }\r\n")
                    if data >= 0 { for i in 0..<cnt { sendAll(data, Self.frame(start + i, wide: wide)) } }
                    continue
                }
                if line.hasPrefix("startdata") || line.hasPrefix("attach"), let port = Self.ints(line)["port"] {
                    data = Self.connectBack(UInt16(port))
                }
                sendAll(fd, reply(to: line) + "\r\n")
            }
        }
    }

    private func reply(to cmd: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if cmd.hasPrefix("get ") {
            let path = String(cmd.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            guard let v = lookup(path) else { return "ERR: unknown variable \(path)" }
            return "\(path.split(separator: ".").last ?? "") : \(Self.format(v))"
        }
        if cmd == "cstats" {
            return (0...2).map { "c\($0) : \((state["c\($0)"] as? [String: Any])?["state"] ?? "{ RDY }")" }
                .joined(separator: ", ") + ", c3 : { INV }"
        }
        if cmd.hasPrefix("vplay") {
            let a = Self.ints(cmd)
            startPlay(first: a["firstframe"] ?? 0, last: a["lastframe"] ?? 0)
        } else if cmd.hasPrefix("set video.play") {
            for (k, v) in Self.ints(cmd) where k == "speed" || k == "step" { store("video.play.\(k)", "\(v)") }
        } else if cmd.hasPrefix("set ") {
            // "set path value" or "set path:value"
            let body = cmd.dropFirst(4)
            if let cut = body.firstIndex(where: { $0 == " " || $0 == ":" }) {
                store(String(body[..<cut]), String(body[body.index(after: cut)...]).trimmingCharacters(in: .whitespaces))
            }
        } else if cmd.hasPrefix("rec") {
            let n = Self.ints(cmd)["cine"] ?? Int(cmd.split(separator: " ").last ?? "") ?? 1
            if n == 0 {    // abort recording
                for i in 1...2 where (lookup("c\(i).state") as? String)?.contains("WTR") == true { store("c\(i).state", "{ RDY }") }
            } else {
                store("c\(n).state", "{ WTR }")
            }
        } else if cmd == "trig" {
            // The armed cine becomes a stored 300-frame clip.
            for i in 1...2 where (lookup("c\(i).state") as? String)?.contains("WTR") == true {
                store("c\(i).state", "{ STR }"); store("c\(i).firstfr", "-200")
                store("c\(i).lastfr", "99"); store("c\(i).frcount", "300")
            }
        } else if cmd.hasPrefix("del"), let n = Self.ints(cmd)["cine"] {
            store("c\(n).state", "{ RDY }"); store("c\(n).frcount", "0")
            store("c\(n).firstfr", "0"); store("c\(n).lastfr", "0")
        } else if cmd.hasPrefix("fsave") {
            // A CineMag write takes a moment; the app waits for mag.takes to go up.
            let a = Self.ints(cmd)
            let lo = a["firstframe"] ?? -200, hi = a["lastframe"] ?? 99
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.lock.lock(); defer { self.lock.unlock() }
                let n = Int(self.lookup("mag.takes") as? String ?? "0") ?? 0
                // The new take, as `get fc<n>` lists it (frames keep their trigger-relative numbers).
                self.state["fc\(n)"] = ["firstfr": "\(lo)", "lastfr": "\(hi)", "frcount": "\(hi - lo + 1)",
                                       "rate": "1000", "res": "\(Self.W) x \(Self.H)", "exp": "500000",
                                       // when it was shot, so take names (keyed secs-frcount) can match
                                       "trigtime": ["secs": "\(Int(Date().timeIntervalSince1970))", "frac": "0"]]
                self.store("mag.takes", "\(n + 1)")
            }
        }
        return "Ok!"
    }

    /// SDI playback: walk video.play.fn through first…last at ~24 fps × step / speed.
    /// A negative step plays backwards from last, as on the camera.
    private func startPlay(first: Int, last: Int) {
        playGeneration += 1
        let gen = playGeneration
        func step() -> Int { Int(lookup("video.play.step") as? String ?? "1") ?? 1 }
        var fn = step() < 0 ? last : first
        store("video.play.fn", "\(fn)")
        Thread.detachNewThread { [weak self] in
            while true {
                guard let self else { return }
                self.lock.lock()
                let speed = max(1, Int(self.lookup("video.play.speed") as? String ?? "1") ?? 1)
                self.lock.unlock()
                Thread.sleep(forTimeInterval: Double(speed) / 24)
                self.lock.lock()
                defer { self.lock.unlock() }
                if self.playGeneration != gen { return }   // a newer vplay took over
                let s = step() == 0 ? 1 : step()
                if s > 0 ? fn >= last : fn <= first { return }
                fn = min(last, max(first, fn + s))
                self.store("video.play.fn", "\(fn)")
            }
        }
    }

    // MARK: - State helpers (call with the lock held)

    private func lookup(_ path: String) -> Any? {
        var node: Any? = state
        for part in path.split(separator: ".") { node = (node as? [String: Any])?[String(part)] }
        return node
    }

    private func store(_ path: String, _ value: String) {
        let parts = path.split(separator: ".").map(String.init)
        func put(_ dict: [String: Any], _ i: Int) -> [String: Any]? {
            var d = dict
            if i == parts.count - 1 {
                guard d[parts[i]] is String else { return nil }   // only overwrite known leaves
                d[parts[i]] = value
                return d
            }
            guard let child = d[parts[i]] as? [String: Any], let new = put(child, i + 1) else { return nil }
            d[parts[i]] = new
            return d
        }
        if let new = put(state, 0) { state = new }
    }

    private static func format(_ v: Any) -> String {
        guard let d = v as? [String: Any] else { return "\(v)" }
        return "{ " + d.sorted { $0.key < $1.key }.map { "\($0.key) : \(format($0.value))" }.joined(separator: ", ") + " }"
    }

    /// `key:number` pairs of a command, e.g. `img {cine:1, start:-5, cnt:2}`.
    private static func ints(_ s: String) -> [String: Int] {
        var out: [String: Int] = [:]
        let re = try! NSRegularExpression(pattern: #"(\w+)\s*:\s*(-?\d+)"#)
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            if let k = Range(m.range(at: 1), in: s), let v = Range(m.range(at: 2), in: s) { out[String(s[k])] = Int(s[v]) }
        }
        return out
    }

    // MARK: - Pixels and sockets

    /// A diagonal ramp that slides with the frame number, plus a bright bar, so motion shows.
    private static func frame(_ n: Int, wide: Bool) -> Data {
        var d = Data(count: W * H * (wide ? 2 : 1))
        let bar = ((n % W) + W) % W * 8 % W
        d.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
            for y in 0..<H {
                for x in 0..<W {
                    var v12 = ((x + y + n * 6) % W + W) % W * 4095 / W
                    if x >= bar && x < bar + 12 { v12 = 4095 }
                    let i = y * W + x
                    if wide {
                        let v = UInt16(v12 << 4)
                        p[i * 2] = UInt8(v & 0xFF); p[i * 2 + 1] = UInt8(v >> 8)
                    } else {
                        p[i] = UInt8(v12 >> 4)
                    }
                }
            }
        }
        return d
    }

    private static func connectBack(_ port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { Darwin.close(fd); return -1 }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    private func sendAll(_ fd: Int32, _ s: String) { sendAll(fd, Data(s.utf8)) }
    private func sendAll(_ fd: Int32, _ d: Data) {
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var off = 0
            while off < d.count {
                let n = send(fd, p.baseAddress! + off, d.count - off, 0)
                if n <= 0 { return }
                off += n
            }
        }
    }
}
