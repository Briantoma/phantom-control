#!/usr/bin/env python3
"""Self-check of the app's Tangent support with a fake Tangent Hub, no panel needed.

The real Hub owns port 64246, so the app is pointed at a side port first:
    defaults write PhantomApp tangentPort 64299     (debug build: domain PhantomApp)
Start the app, click Demo, then: python3 tools/test_tangent.py
Afterwards: defaults delete PhantomApp tangentPort
"""
import json
import socket
import struct
import time
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

PORT, APP = 64299, "http://127.0.0.1:8989"


def status():
    return json.load(urllib.request.urlopen(APP + "/status"))


def frame(*fields):
    p = b"".join(struct.pack(">f", f) if isinstance(f, float) else struct.pack(">i", f) for f in fields)
    return struct.pack(">I", len(p)) + p


def read_frame(c):
    n = struct.unpack(">I", c.recv(4, socket.MSG_WAITALL))[0]
    return c.recv(n, socket.MSG_WAITALL)


def strings(p, at, count):
    out = []
    for _ in range(count):
        n = struct.unpack_from(">I", p, at)[0]
        out.append(p[at + 4: at + 4 + n].decode())
        at += 4 + n
    return out


def main():
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", PORT))
    srv.listen(1)
    srv.settimeout(10)
    c, _ = srv.accept()  # the app retries every 3 s
    c.settimeout(5)
    c.sendall(frame(0x01, 5, 1, 0x000C, 0x000C0001))  # InitiateComms: rev 5, one Element Tk

    # ApplicationDefinition: name, folder with controls.xml, user folder
    p = read_frame(c)
    assert struct.unpack_from(">I", p)[0] == 0x81, p[:4]
    name, system, user = strings(p, 4, 3)
    assert name == "Phantom Control", name
    root = ET.parse(Path(system) / "controls.xml").getroot()
    names = {e.findtext("Name"): int(e.get("id"), 16) for e in root.iter() if e.tag in ("Action", "Parameter")}
    assert {"Mark In", "Add Range", "Frame Rate", "Shutter Angle", "Playhead"} <= set(names), names
    msgs = [read_frame(c) for _ in range(6)]  # ModeValue + 5 ParameterValues
    assert struct.unpack_from(">I", msgs[0])[0] == 0x85
    values = {struct.unpack_from(">I", m, 4)[0]: struct.unpack_from(">f", m, 8)[0] for m in msgs[1:]}
    assert values[names["Frame Rate"]] == status()["rate"], values

    def act(n):
        c.sendall(frame(0x08, names[n]))
        c.sendall(frame(0x0B, names[n]))
        time.sleep(0.4)

    # mark a range with panel controls only: jog, Mark In, jog, Mark Out, Add Range
    # needs a recorded clip in playback (the test ends by arming, which leaves none selected)
    if not any(x["state"] == "stored" for x in status()["cines"]):
        urllib.request.urlopen(APP + "/capture"); time.sleep(2.5)
        urllib.request.urlopen(APP + "/trigger"); time.sleep(4)
    urllib.request.urlopen(APP + "/selectcine/1"); time.sleep(2)
    before = len(status()["ranges"])
    c.sendall(frame(0x0A, 0, 0)); time.sleep(0.2)  # a stray empty transport message
    c.sendall(frame(0x0A, -30, 0)); time.sleep(0.5)
    act("Mark In")
    c.sendall(frame(0x02, names["Playhead"], 12.0)); time.sleep(0.5)  # playhead knob, 12 frames
    act("Mark Out")
    act("Add Range")
    s = status()
    assert len(s["ranges"]) == before + 1, s["ranges"]
    r = s["ranges"][-1]
    assert r["out"] - r["in"] == 12, r

    # play mode, shuttle, stop
    act("Play Mode All Ranges")
    assert status()["playMode"] == "All Ranges"
    c.sendall(frame(0x0A, 0, -2)); time.sleep(0.8)  # shuttle two notches back
    s = status()
    assert s["isPlaying"] and s["reverse"], s
    act("Stop (K)")
    assert not status()["isPlaying"]

    # frame rate knob: +50 counts of 1 fps, applied once it rests
    rate = status()["rate"]
    for _ in range(5):
        c.sendall(frame(0x02, names["Frame Rate"], 10.0))
    time.sleep(1.2)
    assert status()["rate"] == rate + 50, (rate, status()["rate"])
    c.sendall(frame(0x02, names["Frame Rate"], -50.0)); time.sleep(1.0)

    # Trigger fires on release (default); a press alone does nothing
    urllib.request.urlopen(APP + "/capture"); time.sleep(2.5)
    sel = status()["selected"]
    state = lambda: next(x["state"] for x in status()["cines"] if x["id"] == sel)
    c.sendall(frame(0x08, names["Trigger"])); time.sleep(0.4)
    assert state() != "stored", "Trigger fired on press"
    c.sendall(frame(0x0B, names["Trigger"])); time.sleep(3)
    assert state() == "stored", state()

    # erase: short press does nothing, a 1.5 s hold arms, Confirm erases
    act("Erase All RAM (hold, then Confirm)")
    assert status()["armed"] == "", "short press armed"
    c.sendall(frame(0x08, names["Erase All RAM (hold, then Confirm)"])); time.sleep(1.8)
    c.sendall(frame(0x0B, names["Erase All RAM (hold, then Confirm)"]))
    assert status()["armed"] == "clearram", status()["armed"]
    act("Confirm Erase"); time.sleep(1.5)
    s = status()
    assert s["armed"] == "" and not any(x["state"] == "stored" for x in s["cines"]), s["cines"]

    print("tangent ok:", r)


if __name__ == "__main__":
    main()
