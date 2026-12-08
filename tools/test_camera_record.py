#!/usr/bin/env python3
"""DESTRUCTIVE check of the Mac app's recording features on a REAL camera, through the
app's remote (port 8989), verifying each step on the camera. It ERASES the camera's RAM:
partitions, record, trigger, stop & store, delete, clear RAM, two-step erase, resolution,
white balance, auto-save, downloads. Leaves a short stored clip in C1 and restores the
resolution, post-trigger and white balance. Never touches black reference or a CineMag.
Usage: python3 tools/test_camera_record.py <camera-ip>"""
import glob, json, os, socket, sys, time, urllib.request

CAM, APP = sys.argv[1], "http://127.0.0.1:8989"
s = socket.create_connection((CAM, 7115), timeout=15)
fails, made = [], []

def cam(c):
    s.sendall((c + "\n").encode()); b = b""
    while not (b.endswith(b"\r\n") and b.count(b"{") == b.count(b"}")): b += s.recv(65536)
    return b.decode(errors="replace").split(":", 1)[-1].strip()
def num(c): return float(cam(c).split()[0])
def app(p): return urllib.request.urlopen(APP + p, timeout=10).read()
def st(): return json.load(urllib.request.urlopen(APP + "/status", timeout=10))
def check(ok, what):
    print("ok  " if ok else "FAIL", what, flush=True)
    if not ok: fails.append(what)
    return ok
def wait(cond, t=5):
    end = time.time() + t
    while time.time() < end:
        try:
            if cond(): return True
        except Exception: pass
        time.sleep(0.2)
    return False
def c1(): return cam("get c1.state")
def stored(): return "STR" in c1()
def new_cines(t0): return [f for f in glob.glob(os.path.expanduser("~/Desktop/**/*.cine"), recursive=True)
                           if os.path.getmtime(f) > t0]
def take(secs):
    """Record `secs` into C1 and trigger; returns the stored frame count."""
    app("/selectcine/1"); app("/capture")
    check(wait(lambda: not stored() and "RDY" not in c1(), 5), f"capture: C1 recording ({c1()})")
    time.sleep(secs); app("/trigger")
    check(wait(stored, 20), f"trigger: C1 stored ({c1()})")
    return int(num("get c1.frcount"))
def saved(t0, n, what, t=900):
    ok = wait(lambda: len(new_cines(t0)) >= n and not st()["queued"] and st()["downloadStatus"].startswith("Saved"), t)
    files = new_cines(t0); made.extend(f for f in files if f not in made)
    return check(ok, f"{what}: {[os.path.basename(f) for f in files]} {st()['downloadStatus']}")

orig = st()
pt0 = int(num("get defc.ptframes")); res0 = cam("get defc.res")
wb0 = {k: cam(f"get video.adj.{k}") for k in ("red", "green", "blue", "wbtemp", "wbcc", "wbred", "wbblue")}
check(orig["connected"], f"connected: {orig['title']}")

# partitions: 2, then back to 1 (both wipe RAM and re-arm)
app("/partitions/2")
check(wait(lambda: num("get cam.cines") == 2, 20) and wait(lambda: "INV" not in cam("get c2.state"), 10),
      f"2 partitions: c1 {c1()}, c2 {cam('get c2.state')}")
check(wait(lambda: len([c for c in st()["cines"] if c["id"] > 0]) == 2, 10), "app shows 2 partitions")
app("/partitions/1")
check(wait(lambda: num("get cam.cines") == 1, 20), "back to 1 partition")
check(wait(lambda: len([c for c in st()["cines"] if c["id"] > 0]) == 1, 10), "app shows 1 partition")

# resolution: 2K for the rest (faster downloads), 4K restored at the end
app("/res/2048/1152")
check(wait(lambda: cam("get defc.res") == "2048 x 1152", 10), f"resolution 2048x1152 ({cam('get defc.res')})")

# trigger position: end = keep everything before the trigger
app("/trigpos/end")
check(wait(lambda: num("get defc.ptframes") <= 1, 5), f"trigger at end: post-trigger ≤ 1, the camera's minimum ({cam('get defc.ptframes')})")

# record + trigger, then delete the take
n = take(3)
check(0 < n < 200, f"3 s at 20 fps stored {n} frames")
check(wait(lambda: any(c["id"] == 1 and c["state"] == "stored" for c in st()["cines"]), 5), "app shows C1 stored")
app("/delcine/1")
check(wait(lambda: not stored(), 10), f"delete C1 ({c1()})")

# two-step erase: armed + disarm keeps the take, armed + confirm erases it
take(2)
app("/arm/clearram")
check(st()["armed"] == "clearram", "erase armed")
app("/disarm"); time.sleep(1)
check(st()["armed"] == "" and stored(), "disarm keeps the take")
app("/arm/clearram"); app("/confirm")
check(wait(lambda: not stored(), 10), f"armed + confirm erases RAM ({c1()})")
take(2)
app("/arm/clearram"); time.sleep(5.5)
check(st()["armed"] == "" and stored(), "armed erase times out after 5 s, take kept")

# stop & store while recording, then clear RAM
app("/delcine/1"); wait(lambda: not stored(), 10)
app("/capture"); time.sleep(3); app("/stopstore")
check(wait(stored, 20) and num("get c1.frcount") > 40, f"stop & save before the trigger keeps the pre-roll ({int(num('get c1.frcount'))} frames)")
app("/delcine/1"); wait(lambda: not stored(), 10)
cam("set defc.ptframes 2000"); cam("set c1.ptframes 2000")   # a long post-trigger to cut short
app("/capture"); time.sleep(2); app("/trigger"); time.sleep(2)
check("TRG" in c1() and not stored(), f"rolling post-trigger ({c1()})")
app("/stopstore")
check(wait(stored, 20) and num("get c1.frcount") < 200, f"stop & save after the trigger keeps what rolled ({int(num('get c1.frcount'))} frames)")
app("/trigpos/end"); wait(lambda: num("get defc.ptframes") <= 1)
app("/clearram")
check(wait(lambda: not stored(), 10), f"clear RAM ({c1()})")

# auto-save after trigger: the take lands on the Mac by itself
app("/autosave/on"); t0 = time.time()
take(2)
saved(t0, 1, "auto-save downloaded the take")
app("/autosave/off")
check(not st()["autosave"], "auto-save off")

# final take, kept for the playback tests; whole-clip download and in/out save
n = take(5)
app("/selectcine/1"); time.sleep(2)
lo, hi = int(st()["firstFrame"]), int(st()["lastFrame"])
check(hi - lo + 1 == n, f"app sees the take {lo}…{hi}")
t0 = time.time(); app("/download")
saved(t0, 1, "download whole clip")
app(f"/seek/{lo + 10}"); app(f"/setout/{lo + 20}"); app(f"/setin/{lo + 10}")
check(wait(lambda: num("get auto.firstframe") == lo + 10 and num("get auto.lastframe") == lo + 20), "in/out = save range")
t0 = time.time(); app("/savesmart")
if saved(t0, 1, "save in/out (no mag, so to the Mac)"):
    f = new_cines(t0)[0]
    # the .cine header's ImageCount (uint32 at offset 20) is the saved frame count
    with open(f, "rb") as h: h.seek(20); cnt = int.from_bytes(h.read(4), "little")
    check(cnt == 11, f"saved file holds the 11 in/out frames ({cnt})")

# camera white balance, then restore the previous one
app("/wb"); time.sleep(3)
after = {k: cam(f"get video.adj.{k}") for k in ("wbred", "wbblue")}
print("note" if after == {k: wb0[k] for k in after} else "ok  ", f"camera WB gains after wbal: {after} (unchanged = the centre was too dark or coloured to balance)")
for k, v in wb0.items(): cam(f"set video.adj.{k} {v}")
check(all(cam(f"get video.adj.{k}") == v for k, v in wb0.items()), "WB restored")

# restore
app(f"/res/{res0.replace(' x ', '/')}")
check(wait(lambda: cam("get defc.res") == res0, 10), f"resolution restored {res0}")
cam(f"set defc.ptframes {pt0}")
check(wait(lambda: st()["postTrigger"] == pt0, 10), f"post-trigger restored {pt0} (app follows)")
print("\nall good" if not fails else f"\n{len(fails)} failed: {fails}")
print("files made:", made)
