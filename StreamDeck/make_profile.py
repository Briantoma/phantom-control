#!/usr/bin/env python3
"""Builds the plugin's ready-made profile for the 15-key Stream Deck:
fr.oz-color.phantomcontrol.sdPlugin/profiles/Phantom Control.streamDeckProfile
(same layout as the profiles Stream Deck itself writes: a zip of <uuid>.sdProfile/).
Trigger and Confirm sit at opposite ends of the bottom row. Run again after edits."""
import json, re, uuid, zipfile
from pathlib import Path

# (column, row) -> command, 5 x 3 keys
KEYS = {
    (0, 0): "shuttlej", (1, 0): "shuttlek", (2, 0): "shuttlel", (3, 0): "markin", (4, 0): "markout",
    (0, 1): "back1", (1, 1): "playpause", (2, 1): "fwd1", (3, 1): "addrange", (4, 1): "live",
    (0, 2): "trigger", (1, 2): "moderange", (2, 2): "modeall", (3, 2): "rangesmac", (4, 2): "confirm",
}
NS = uuid.UUID("6f1d0c6e-3c55-4c1e-9a43-5d1e2b7a9f10")  # fixed ids, so rebuilding gives the same file
pid, page, empty = (uuid.uuid5(NS, n) for n in ("profile", "page", "default"))

state = {"FontFamily": "", "FontSize": 13, "FontStyle": "", "FontUnderline": False, "OutlineThickness": 2,
         "ShowTitle": True, "TitleAlignment": "middle", "TitleColor": "#ffffff"}
actions = {f"{c},{r}": {"ActionID": str(uuid.uuid5(NS, cmd)), "LinkedTitle": True, "Name": "Phantom Command",
                         "Settings": {"cmd": cmd}, "State": 0, "States": [dict(state), dict(state)],
                         "UUID": "fr.oz-color.phantomcontrol.command"}
           for (c, r), cmd in KEYS.items()}
root = f"{str(pid).upper()}.sdProfile"
files = {
    f"{root}/manifest.json": {"Device": {"Model": "20GAA9901", "UUID": ""}, "Name": "Phantom Control",
                              "Pages": {"Current": str(page), "Default": str(empty), "Pages": [str(page)]},
                              "Version": "3.0"},
    f"{root}/Profiles/{str(page).upper()}/manifest.json": {"Controllers": [{"Actions": actions, "Type": "Keypad"}],
                                                          "Icon": "", "Name": ""},
    f"{root}/Profiles/{str(empty).upper()}/manifest.json": {"Controllers": [{"Actions": None, "Type": "Keypad"}],
                                                           "Icon": "", "Name": ""},
}
out = Path(__file__).parent / "fr.oz-color.phantomcontrol.sdPlugin/profiles/Phantom Control.streamDeckProfile"
out.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
    for name, data in files.items():
        z.writestr(name, json.dumps(data, ensure_ascii=False))
known = set(re.findall(r"^  (\w+): \[", (out.parent / "../bin/plugin.js").resolve().read_text(), re.M))
assert set(KEYS.values()) <= known, f"not in plugin.js COMMANDS: {set(KEYS.values()) - known}"
print("wrote", out)
