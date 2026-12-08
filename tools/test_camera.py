#!/usr/bin/env python3
"""Checks the Mac app's features on a REAL camera, through the app's remote (port 8989),
verifying each step by reading the camera directly. Non-destructive: it never records,
triggers, deletes or touches the CineMag, and restores rate / shutter / in-out at the end.
Needs a stored clip in C1. Usage: python3 tools/test_camera.py <camera-ip>"""
import glob, json, os, socket, sys, time, urllib.request

CAM, APP = sys.argv[1], "http://127.0.0.1:8989"
s = socket.create_connection((CAM, 7115), timeout=15)
fails = []

def cam(c):
    s.sendall((c + "\n").encode()); b = b""
    while not (b.endswith(b"\r\n") and b.count(b"{") == b.count(b"}")): b += s.recv(65536)
    return b.decode(errors="replace").split(":", 1)[-1].strip()
def num(c): return float(cam(c).split()[0])
def app(p): return urllib.request.urlopen(APP + p, timeout=10).read()
def st(): return json.load(urllib.request.urlopen(APP + "/status", timeout=10))
def check(ok, what):
    print("ok  " if ok else "FAIL", what)
    if not ok: fails.append(what)
def wait(cond, t=5):
    end = time.time() + t
    while time.time() < end:
        if cond(): return True
        time.sleep(0.1)
    return False

def clear_ranges():
    for lo_, hi_ in st().get("allRanges", {}).get("1", []):
        app(f"/delrange/1/{lo_}/{hi_}")

clear_ranges()
orig = st()
rate0, shutter0, in0, out0 = orig["rate"], orig["shutter"], orig["inPoint"], orig["outPoint"]
check(orig["connected"], f"connected: {orig['title']}")
app("/selectcine/1"); time.sleep(2)
lo, hi = int(st()["firstFrame"]), int(st()["lastFrame"])
check(hi > lo, f"C1 stored clip {lo}…{hi}")

# settings: frame rate keeps the shutter angle, shutter angle sets the exposure
app("/rate/24")
check(wait(lambda: num("get defc.rate") == 24), "frame rate 24 reaches the camera")
check(wait(lambda: abs(num("get defc.exp") - shutter0 / 360 / 24 * 1e9) < 2e5), f"exposure follows at {shutter0}° ({num('get defc.exp')/1e6:.2f} ms)")
app("/shutter/90")
check(wait(lambda: abs(num("get defc.exp") - 90 / 360 / 24 * 1e9) < 2e5), f"shutter 90° = {num('get defc.exp')/1e6:.2f} ms at 24 fps")

# in/out reach the camera's save range
a, b = lo + 100, lo + 160
app(f"/seek/{a}"); app(f"/setout/{b}"); app(f"/setin/{a}")
check(wait(lambda: num("get auto.firstframe") == a and num("get auto.lastframe") == b),
      f"in/out {a}…{b} = camera save range")

# In→Out playback on the SDI
app("/playmode/range"); app("/play"); time.sleep(0.8)
check(num("get video.play.in") == a and num("get video.play.out") == b, "play In→Out: camera plays the in/out range")
f1 = num("get video.play.fn"); time.sleep(0.5); f2 = num("get video.play.fn")
check(st()["isPlaying"] and a <= f2 <= b and f2 != f1, f"playing on camera ({f1:.0f} → {f2:.0f})")
app("/pause"); time.sleep(0.5)
check(not st()["isPlaying"], "pause")

# reverse and speed
app("/shuttle/j"); time.sleep(0.8)
f1 = num("get video.play.fn"); time.sleep(0.5); f2 = num("get video.play.fn")
check(num("get video.play.step") == -1 and st()["reverse"], f"J: camera plays backwards (step -1, {f1:.0f} → {f2:.0f})")
app("/shuttle/j"); time.sleep(0.6)
check(num("get video.play.step") == -2, "J again: 2× backwards")
app("/shuttle/l"); time.sleep(0.6)
check(num("get video.play.step") == 1 and not st()["reverse"], "L: forwards")
app("/shuttle/l"); time.sleep(0.6)
check(num("get video.play.step") == 2, "L again: 2× forwards")
app("/shuttle/k"); time.sleep(0.6)
check(not st()["isPlaying"] and num("get video.play.step") == 1, "K: stops, camera back to step 1")

# frame steps and seeking
app(f"/seek/{lo + 50}"); time.sleep(0.4)
check(num("get video.play.fn") == lo + 50, "seek lands on the frame")
app("/step/1"); time.sleep(0.4)
check(num("get video.play.fn") == lo + 51, "step +1")
app("/step/-10"); time.sleep(0.4)
check(num("get video.play.fn") == lo + 41, "step -10")

# ranges and All Ranges playback
before = len(st()["ranges"])
app("/addrange")                               # range 1 = a…b
c, d = lo + 300, lo + 330
app(f"/seek/{c}"); app(f"/setout/{d}"); app(f"/setin/{c}"); app("/addrange")
check(len(st()["ranges"]) == before + 2, f"two ranges marked: {st()['ranges'][-2:]}")
app("/playmode/all"); app(f"/seek/{a}"); app("/play")
seen = set()
for _ in range(60):
    seen.add(int(num("get video.play.fn"))); time.sleep(0.1)
app("/pause")
check(any(a <= f <= b for f in seen) and any(c <= f <= d for f in seen), "All Ranges plays both ranges on the camera")
check(all(a <= f <= b or c <= f <= d for f in seen), "All Ranges stays inside the ranges")
app("/playmode/clip")

# save the two ranges to the Mac (one .cine each)
t0 = time.time()
app("/rangesmac")
done = wait(lambda: not st()["queued"] and "…" not in st()["downloadStatus"] and time.time() - t0 > 3, 600)
new = [f for f in glob.glob(os.path.expanduser("~/Desktop/**/*.cine"), recursive=True) if os.path.getmtime(f) > t0]
check(done and len(new) >= 2, f"ranges saved to the Mac: {[os.path.basename(f) for f in new]} {st()['downloadStatus']}")

# go live and back
app("/live"); time.sleep(1)
check(num("get video.play.live") == 1 and st()["mode"] == "Live", "Go Live")
app("/selectcine/1"); time.sleep(1.5)
check(num("get video.play.live") == 0, "back to the stored clip")

# restore
clear_ranges()
app(f"/rate/{rate0}"); time.sleep(0.5); app(f"/shutter/{shutter0}")
app(f"/setout/{int(out0)}"); app(f"/setin/{int(in0)}")
check(wait(lambda: num("get defc.rate") == rate0), f"restored {rate0} fps / {shutter0}°")
print("\nall good" if not fails else f"\n{len(fails)} failed: {fails}")
print("new files:", new)
