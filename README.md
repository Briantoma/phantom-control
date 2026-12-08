# Phantom Control

A native macOS app for controlling **Vision Research Phantom high-speed cameras** over
Ethernet — built by a working filmmaker as a modern, Mac-first alternative to the
Windows-only tooling. Universal binary (Apple Silicon + Intel), macOS 14+.

> ⚠️ **Unofficial.** This project is not affiliated with, endorsed by, or supported by
> Vision Research / AMETEK. *Phantom* is their trademark. The app speaks the camera's
> standard Ethernet control protocol — it never touches firmware.

![Phantom Control on the Mac: live view](docs/screenshots/mac-live.png)

![Playback with two in/out ranges](docs/screenshots/mac-playback.png)

## What it does

- **Full camera control** — resolution (incl. custom), frame rate, shutter angle,
  ISO/EI (native clean-EI tone-curve ladder + gain push), white balance (Kelvin + spot),
  partitions, black reference, speed ramps, trigger & capture, master reset.
- **Live monitoring** — SDI capture-box viewer with scopes (waveform, vectorscope,
  histogram, false color, zebra, focus peaking), frame guides, LUTs, anamorphic
  desqueeze, flips/vertical mode, punch-in — plus an Ethernet raw preview when no SDI
  box is attached.
- **Image Tools** — live develop panel for the camera's video pipeline (gamma, toe,
  offset, flare, saturation, chroma, hue, R/G/B pedestal), auto-adapting to what each
  body supports.
- **Playback & offload** — RAM-cine deck, CineMag browser with thumbnails, verified
  downloads (MD5 + sidecars + DIT report PDFs), selectable pixel packing (Auto /
  10-bit P10 / 12-bit), 10 GbE `ximg` fast path with TCP fallback, continuous
  record → mag.
- **Timecode** — time-of-day sync, IRIG/SMPTE, time-zone handling.
- **Phone/iPad web remote** — low-latency H.264 feed + controls in any browser on
  the local network.
- **Camera Console** — raw protocol terminal for advanced users.

Also in this package:

| Product | What it is |
|---|---|
| `PhantomApp` | the main app (Phantom Control) |
| `PhantomTranscode` | GPU batch converter: `.cine` → ProRes / H.264 / HEVC |
| `phantomctl` | CLI for protocol probing, downloads, and `.cine` inspection |
| `PhantomCore` | the camera-protocol + `.cine` read/write/debayer library |
| `LANVideoStream` | app-agnostic SDI → H.264 → WebCodecs LAN streamer |

## No camera at hand?

Click **Demo** next to Connect. The app starts a built-in demo camera on this Mac (127.0.0.1)
with a recorded 300-frame clip in C1, an empty C2 to record into (Record, then Trigger), and a
CineMag, so ranges, playback, downloads and saves can all be tried.

## Tangent panels

The app connects by itself to Tangent Hub (Element, Wave, Ripple) or to
[Panel Hub](https://github.com/Oz-Color/PanelHub) (Blackmagic Micro Color Panel) on this Mac.
It publishes its controls as "Phantom Control": transport, J/K/L, jog/shuttle, marks, ranges,
play modes, saving, trigger, Go Live, and knobs for frame rate, shutter angle, EI, playback
speed and playhead. Lay them out in Tangent Mapper (Element) or Panel Hub's Mapping (Micro;
Panel Hub ships a ready-made preset). Test without a panel: `python3 tools/test_tangent.py`
(see the file for the port setup).

## Stream Deck plugin

`StreamDeck/fr.oz-color.phantomcontrol.sdPlugin` drives the app through its local remote
(127.0.0.1:8989, no token needed on the same Mac):

- **Phantom Command** key: Play/Pause, Mark In/Out, Add Range, Save Ranges → Mac / CineMag,
  step ±1 / ±10 frames, J/K/L shuttle, play mode (In→Out / All Ranges / Whole Clip),
  Clear In/Out, Trigger, Go Live. Pick one in the key's settings.
- **Phantom Jog** (Stream Deck +): turn to step frames, push to play or pause.

Install: `cd StreamDeck && ditto -c -k --keepParent fr.oz-color.phantomcontrol.sdPlugin "../build/Phantom Control.streamDeckPlugin"`,
then open the `.streamDeckPlugin` file. Test without hardware: click **Demo** in the app,
then `node StreamDeck/test_plugin.js`.

## Phantom Control for iPad

`iPad/` is Phantom Control for iPad, a native controller with no picture: watch the camera's SDI output. It sets frame rate, shutter angle, resolution and EI; records and triggers; plays on the SDI output with the three play modes, J/K/L, reverse and loop; marks in/out ranges; and saves them to the CineMag or as `.cine` files on the iPad (Files app, On My iPad › Phantom Control). Type the camera's IP; "Demo camera" works without one.

<img src="docs/screenshots/ipad-live.png" width="49%" alt="iPad: live, ready to trigger"> <img src="docs/screenshots/ipad-playback.png" width="49%" alt="iPad: playback with a range">

Used with the Mac at the same time, paste the Mac's remote address (`http://<mac-ip>:8989/<token>`) into Mac link: the Mac then holds the ranges and both sides see the same list. Ranges marked while the Mac is out of reach are added to the Mac's when the link comes back.

Build: `cd iPad && xcodegen && open PhantomControl.xcodeproj` (needs [XcodeGen](https://github.com/yonaskolb/XcodeGen)). `tools/PadTest` checks the iPad model against the Mac app's demo camera without a simulator.

## Cameras it's been used with

Phantom **Flex** (2K), **Flex 4K**, **VEO 4K PL RLS**, and **CineStation IV**.
Per-model protocol differences are documented in [`CAMERA_MATRIX.md`](CAMERA_MATRIX.md);
the 10 GbE raw-Ethernet image protocol in [`XIMG_PROTOCOL.md`](XIMG_PROTOCOL.md).

## Building

```bash
./build_app.sh                 # fast native build → "Phantom Control.app"
UNIVERSAL=1 ./build_app.sh     # Apple Silicon + Intel universal (needs Xcode)
./build_transcode.sh           # Phantom Transcode.app
swift build -c release --product phantomctl
```

Requires macOS 14+ and Swift 5.9+ (Xcode or Command Line Tools; universal builds
need full Xcode).

## Safety

This is beta-quality software used on real jobs — but test everything yourself before
trusting it with paid work. It cannot harm a camera (control commands only, no
firmware), but **data-destructive actions are real**: erasing a CineMag, clearing RAM,
or overwriting files removes footage for good. Those actions always ask first — read
the prompt.

## License

GPL-3.0 — see [LICENSE](LICENSE). © Buddy Bleckley · LA Cinema Robotics.
If you distribute a modified version, you must share your changes under the same terms.
