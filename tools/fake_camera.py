#!/usr/bin/env python3
"""Fake Phantom camera for testing Phantom Control without hardware.

Speaks the PH16 text protocol the way phantom-control expects it: TCP 7115 control,
`startdata {port:N}` makes the camera dial back to the client for image data.
Every command is logged to stdout so a test can check what the app sent.

Run: python3 tools/fake_camera.py [--port 7115]
"""
import argparse
import re
import socket
import threading
import time

W, H = 64, 48  # tiny frames keep downloads instant

STATE = {
    "info": {"model": '"Phantom FakeVEO"', "serial": 4242, "name": '"fake"', "features": '"attach"',
             "cinemem": 8, "xinc": 64, "yinc": 4, "xmax": 2560, "ymax": 1600, "xmin": 64, "ymin": 8,
             "baseei": 320, "maxcines": 2, "sensor": 1, "cfa": 0, "videosystems": "20 21"},
    "cam": {"cines": 2, "timezone": 0, "tc": '"00:00:00:00"'},
    "defc": {"res": f"{W} x {H}", "rate": 1000, "exp": 500000, "ptframes": 100, "edrexp": 0, "shoff": 0},
    "c0": {"state": "{ RDY }", "firstfr": 0, "lastfr": 0, "frcount": 0, "res": f"{W} x {H}", "rate": 1000},
    "c1": {"state": "{ STR }", "firstfr": -200, "lastfr": 99, "frcount": 300, "res": f"{W} x {H}",
           "rate": 1000, "exp": 500000, "ptframes": 100, "in": -200, "out": 99},
    "c2": {"state": "{ RDY }", "firstfr": 0, "lastfr": 0, "frcount": 0, "res": f"{W} x {H}", "rate": 1000},
    "mag": {"takes": 0, "progress": 0, "size": 1000000000, "used": 0, "state": 4, "protect": 0},
    "video": {"system": 20, "play": {"fn": 0, "speed": 1, "step": 1, "live": 1, "cine": 1}},
}
LOCK = threading.Lock()


def fmt(v):
    if isinstance(v, dict):
        return "{ " + ", ".join(f"{k} : {fmt(x)}" for k, x in v.items()) + " }"
    return str(v)


def lookup(path):
    node = STATE
    for part in path.split("."):
        if not isinstance(node, dict) or part not in node:
            return None
        node = node[part]
    return node


def frame_bytes(cine, n, wide=True):
    """Distinct, checkable pixels: each 16-bit pixel = frame number + 1000 (mod 65536);
    8-bit frames (no fmt asked) carry the low byte."""
    v = (n + 1000) & 0xFFFF
    return (bytes([v & 0xFF, v >> 8]) if wide else bytes([v & 0xFF])) * (W * H)


def save_later(first, last):
    time.sleep(1.0)  # a CineMag write takes time; the app polls mag.takes
    with LOCK:
        STATE["mag"]["takes"] += 1
    print(f"MAG take {STATE['mag']['takes']} written: {first}..{last}", flush=True)


PLAY_GEN = [0]


def vplay(first, last):
    """Walk video.play.fn through first..last at ~24 fps x step / speed, like SDI playback.
    A negative step plays backwards from last, as on the camera."""
    play = STATE["video"]["play"]
    with LOCK:
        PLAY_GEN[0] += 1
        gen = PLAY_GEN[0]
        fn = last if play["step"] < 0 else first
        play["fn"] = fn
    while True:
        time.sleep(max(1, play["speed"]) / 24)
        with LOCK:
            if PLAY_GEN[0] != gen:
                return  # a newer vplay took over
            step = play["step"] or 1
            if (fn >= last) if step > 0 else (fn <= first):
                return
            fn = min(last, max(first, fn + step))
            play["fn"] = fn


def handle(conn, peer):
    data = None
    f = conn.makefile("rb")
    for raw in f:
        cmd = raw.decode(errors="replace").strip()
        if not cmd:
            continue
        print(f"CMD {cmd}  @{time.time():.3f}", flush=True)
        reply = "Ok!"
        if cmd.startswith("get "):
            path = cmd[4:].strip()
            v = lookup(path)
            reply = f"{path.split('.')[-1]} : {fmt(v)}" if v is not None else f"ERR: unknown variable {path}"
        elif cmd.startswith("startdata") or cmd.startswith("attach"):
            port = int(re.search(r"port\s*:\s*(\d+)", cmd).group(1))
            data = socket.create_connection((peer, port))
        elif cmd.startswith("img"):
            args = dict(re.findall(r"(\w+)\s*:\s*(-?\w+)", cmd))
            cine, start, cnt = int(args["cine"]), int(args["start"]), int(args.get("cnt", 1))
            wide = "fmt" in args  # the app asks fmt:P16 for 16-bit; no fmt means 8-bit
            conn.sendall(f"Ok! {{ cine : {cine}, res : {W} x {H}, fmt : {'P16' if wide else 8} }}\r\n".encode())
            if data:
                data.sendall(b"".join(frame_bytes(cine, start + i, wide) for i in range(cnt)))
            continue
        elif cmd == "cstats":
            reply = ", ".join(f"c{i} : {STATE[f'c{i}']['state']}" for i in range(3)) + ", c3 : { INV }"
        elif cmd.startswith("vplay"):
            a = dict(re.findall(r"(\w+)\s*:\s*(-?\d+)", cmd))
            threading.Thread(target=vplay, args=(int(a["firstframe"]), int(a["lastframe"])), daemon=True).start()
        elif cmd.startswith("set video.play"):
            for k, v in re.findall(r"(speed|step)\s*:\s*(-?\d+)", cmd):
                STATE["video"]["play"][k] = int(v)
        elif cmd.startswith("fsave"):
            a = dict(re.findall(r"(\w+)\s*:\s*(-?\d+)", cmd))
            threading.Thread(target=save_later, args=(int(a["firstframe"]), int(a["lastframe"])), daemon=True).start()
        conn.sendall(reply.encode() + b"\r\n")
    print("client disconnected", flush=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=7115)
    port = ap.parse_args().port
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", port))
    srv.listen(8)
    print(f"fake camera on 127.0.0.1:{port}", flush=True)
    while True:
        c, (peer, _) = srv.accept()
        threading.Thread(target=handle, args=(c, peer), daemon=True).start()


if __name__ == "__main__":
    main()
