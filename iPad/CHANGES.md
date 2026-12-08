# Phantom Control for iPad: changes

All iPad work so far, grouped by area. The iPad app is `iPad/PhantomPad`
(`PadModel.swift` = camera + Mac logic, `PhantomPadApp.swift` = the screen).
The test tool is `tools/PadTest`. Nothing here is committed yet.

## What the app is

- A controller with no picture: the camera's SDI out is the monitor.
- It talks to the camera directly over PH16 (TCP 7115).
- When a Mac link is set, it talks to Phantom Control on the Mac over its HTTP remote (8989).
- It runs in the iPad simulator against the Mac app's demo camera (127.0.0.1:7115).

## Camera connection

- **Connecting:** it tries the last camera first, then the IP list in Settings, since iPadOS blocks the broadcast search.
- **Demo camera:** it shares the Mac app's demo camera, or starts its own.
- **Camera picker:** tap the camera name in the header. It lists the cameras on the IP list that answer (as model #serial), plus the demo.
- **Polling:** every second it reads cstats, the settings (defc) and the playback frame, then syncs with the Mac.
- **Temperatures:** it reads `info.snstemp` and `info.camtemp` every 5 s.

## Main screen

### Settings tiles

- **Five tiles:** Frame rate, Shutter, Resolution, EI and White balance. The Trigger tile is gone.
- **Same layout on every tile:** title line, value and sub-line all have the same heights.
- **Frame rate:** opens a keypad with a **MAX** key, which reads `info.maxrate` and sets it.
- **Shutter:** an angle menu, or typed as an angle or as 1/x s. The angle is kept when the fps changes.
- **Resolution:** a menu split into 4K mode (4096 wide), 2K mode (2048 wide) and Other. The sub-line shows the mode or the aspect.
- **EI:** a ladder starting at `info.baseei`, written as `video.adj.gain` (1024 = 1×).
- **White balance:** shows Kelvin and CC, and opens the white balance pop-up.

### Number entry

- A keypad pop-up opens next to the field and replaces the system keyboard for every number.
- Keys: 0–9 . : ⌫ Set, plus ± or MAX where they apply.
- `m:ss.ss` is accepted wherever a value is in seconds.

### White balance pop-up

- **Spot:** a frame in the recording's aspect, with a square you drag to the grey card. Double-tap the frame to re-centre the square.
- **Auto white balance:** sends `wbal {x:<px>, y:<px>}`, in pixels of the current resolution.
- **Fallback:** a body that refuses coordinates (Flex) is told so, and the iPad sends a plain centre `wbal`.
- **Waiting:** a "black reference in progress" reply is waited out.
- **Kelvin:** slider in 10 K steps (`video.adj.wbtemp`).
- **CC:** `video.adj.wbcc`. The −1…1 range is a guess: check it against the camera's menu.
- **Red / blue gains:** shown when the camera reports them.
- **Defaults:** double-tap any value for its default.

### Timeline

- **Fixed heights,** so switching Live ↔ Playback moves nothing on screen.
- **Live view:**
  - The recording buffer fills before and after the trigger.
  - The fill stays shown while a take is stored.
  - Drag the **red trigger line** to move the trigger.
  - The before/after times sit in a button that opens the trigger window.
- **Playback view:**
  - The whole clip.
  - Ranges drawn on it (selected brighter, **saved ones green**).
  - The IN→OUT bar and the playhead.
  - Drag to scrub.
  - Tap another range to go to its start.
- **Green start marker:**
  - Where playback starts, stored as a **fraction of the clip**, so it keeps its place whatever the clip length or trigger position.
  - Drag it in either view.
  - What the finger grabs is decided at touch-down. Before, the marker was dropped once it moved 30 pt from where the drag began.
- **Times:** shown as "2.90 s" under a minute and m:ss.ss above. The footer shows the total RAM duration.

### Trigger and Black Ref row

- **Trigger:** 190 pt. Tap to trigger.
  - Hold 1.5 s to erase RAM and record again.
  - The first fifth of the hold shows nothing, then a quarter of the ring lights every 0.3 s, then it asks to confirm.
- **Under the trigger:** big ◀ ‖ ▶ buttons. Pressing a play button again doubles its speed.
- **Live / Playback:** one button that switches between the two.
- **Black Ref:**
  - Hold 1 s. Four steps of 0.25 s, the first lit at once. Then it asks, then sends `bref`.
  - It records the sensor and camera temperatures, fps and resolution at that moment.
  - Under the button: those values against now, in red when the fps or resolution changed or the sensor moved more than 5 °C.
- **Clips:** RAM takes and CineMag takes (see Clips below).
- **IN / OUT:** see Ranges.

### Playback card

- **Jumps:** −x s / +x s. Hold either one to type the jump size.
- **Steps:** one frame back or forward.
- **Shuttle:** a spring bar. Push left or right for faster playback that way; let go and it stops.
- **Play mode:** one button cycling In→Out → All Ranges → Whole Clip. Loop is a separate button.
- **Ranges row:** Clear, then the range chips. Tap a chip to go to it; hold a chip to delete it. Saved chips are green with a ✓.
- **Saving:** Save to CineMag (`fsave`, one take per range, waiting for each to land) and Save to Mac. With several ranges, it asks which.

## Ranges = IN / OUT

- **One thing:** IN and OUT edit the current range.
- **Starting a range:**
  - IN with no current range starts one, running to the clip's end.
  - IN past the current range's OUT starts a new range automatically.
  - OUT closes the range.
- **Clearing points:** hold IN or OUT to clear that point (IN back to the clip start, OUT to the clip end).
- **Clear button:** with one range or none, it clears that range at once. Otherwise it asks: current range or all ranges.
- **Lifetime:** ranges are kept per partition until the partition records again or is deleted.
- **Switching ranges** keeps the play state: playing goes on playing.
- **Shared with the Mac:**
  - Uses `/putrange` and `/delrange`.
  - These calls are now sent **one after the other**, so an edit's delete and add can't cross.
  - The Mac's list isn't adopted for 2 s after a local edit.
  - Ranges marked offline are pushed when the link comes back.
- **Saved ranges:**
  - The iPad remembers the ranges it saved: on the CineMag once each take lands, on the Mac once the download is asked for.
  - These show green.
  - A range that is edited, or a partition that records again, loses the mark.

## Clips

- **The list:** RAM partitions holding a clip, and the CineMag takes (`mag.takes`, `fc<i>`). Picking one plays it.
- **Renaming:** swipe or hold a take. Names stay **on the iPad only**; nothing is written to the camera, since the camera didn't keep `fc<i>.meta.name`.
- **Name keys:** each name is keyed `<trigtime secs>-<frcount>`, so the same take keeps its name in another reader.
- **Sent to the Mac:** names go to `/takename/<key>/<name>` when a take is renamed, when the mag is re-read and when the Mac link comes up.

## Settings

- **Cameras:** the IP list, Connect, Demo and Disconnect.
- **Mac:** the remote address, and the link state.
- **Playback:**
  - "Switch to playback after trigger" (renamed).
  - Playback frame rate.
  - Jump size (keypad).
  - Shuttle speeds.
- **RAM partitions:** stepper, then "Split RAM…", which erases RAM after you confirm.
  - Fixed to match the Mac: only partitions holding footage are deleted, it waits 3 s for the camera to free the memory, and `partition N` / `alloc {…}` get an 8 s timeout. Before, a late reply was read as the next command's answer.
  - VEO uses `partition N`. The Flex uses `alloc` plus the c0/cN states.
  - Not yet tried on a real camera.
- **Production area:** one area, in pixels, read from the camera on connect.
  - Camera keys: `video.pax` / `pay` (size), `paox` / `paoy` (offset from centre) and `pamode` (on/off).
  - Written back to the camera's SDI.
  - Presets: 16:9 and 9:16 (largest centred box), Custom ratio, Full frame. Width, height and offsets can be typed.
  - It refits when the resolution changes.
  - It also drives the Mac's production-area guide via `/prodarea`.
  - A camera without `video.pax` (the demo) gets a full-frame box for the Mac only.
  - **To check on a camera:** whether paox/paoy are offsets from the centre (as assumed) or from the top-left.
- **Video (SDI picture):** gamma, toe, offset, flare, saturation and hue as `video.adj` sliders.
- **Double-tap a value** for its default: video values, jump size, shuttle speeds and production-area values.
- **Removed:** "Delete one clip".
- **Moved:** white balance now lives in the pop-up on the main screen.

## Mac endpoints the iPad uses

| Call | Purpose |
|---|---|
| `/status` | allRanges, prodarea, takeNames |
| `/putrange/<cine>/<lo>/<hi>`, `/delrange/…` | shared ranges |
| `/selectcine/<n>`, `/setin/<f>`, `/setout/<f>`, `/rangesmac`, `/saverange/<cine>/<lo>/<hi>` | Save to Mac |
| `/prodarea/<left>/<top>/<w>/<h>/<on>` | production area: pixels of the recorded picture, left/top of the box |
| `/takename/<secs>-<frcount>/<name>` | take name (percent-encoded) |

- The Mac setting "name downloads after the iPad's take names" is off by default.
- The iPad no longer uses the `/guide/*` frame-guide calls. Its earlier guide-list UI was replaced by the single production area.

## Round 3 (after the 37 items)

- **Saved ranges are green:** the chip gets a ✓ and its block on the timeline is green.
- **One transport row:** −jump · frame back · ◀ · ‖ · ▶ · frame forward · +jump, in the playback card. Nothing sits under the trigger any more, and the record row is shorter.
- **Trigger flag:** a white flag with a red dot sits on top of the trigger line.
- **Trigger-position button:** grey.
- **Green start marker:** shown only while live, not in playback.
- **Start point:** once an IN is set (a range, or a moved IN on a mag take), Playback starts at the IN, not at the green marker.
- **Shuttle:** letting go returns to the speed and direction it had before you grabbed it; if it was paused, it stays paused.
- **CC:** the WB pop-up says so when the camera doesn't report `video.adj.wbcc`.

## Round 4

- **Typed WB and CC:** in the WB pop-up, each value is a large blue box with a pencil; tap it to open a keypad under it. Kelvin is rounded to 10 K.
- **Trigger flag:** now a black tag with a red outline and a red dot, instead of the white flag.
- **Live / Playback button:** blue when it says Playback, green when it says Live.
- **Trigger in playback:** a short tap goes back to live (it no longer triggers). Hold still erases RAM. The hint under TRIGGER says so.
- **Clip list:** the newest CineMag take comes first.
- **Transport row:** −jump, +jump on the left, then ◀ ‖ ▶, then frame back and frame forward on the right.
- **Start marker:** the green flag shows its percentage ("51%") instead of a triangle. The footer reads "Playback starts at 51%".
- **Deleting a range asks first:** holding a range chip, or Clear with any range, opens a Delete / Cancel confirmation.
- **Trigger window button:** reads "Trigger: before … · after …", in red.

## Matching the Mac overhaul

- **Playback rate = SDI video system:** the Settings picker lists only the systems the camera reports (`info.videosystems`), rate first ("23.98 — 1080p"). If the camera reports none, it falls back to the Mac's progressive list. Choosing one sends `set video.system <code>`, and that rate becomes the playback clock (jumps, durations). The 3G modes are listed too: 1080p50 (1073741893), 1080p59.94 (1073741900), 1080p60 (1073741892), taken from Phantom's own VIDEOSYS_* codes. A code the camera reports that isn't in the table shows as "code N"; picking it leaves the playback rate as it was.
- **Never overrides:** the iPad only reads `video.system`, on connect and every 5 s, so a change made on the Mac shows here. It writes it only when you pick one.
- **Erase:** the iPad keeps its hold-then-confirm. The Mac's `/arm`, `/confirm` and `/disarm` are not used.
- **Saved ranges from the Mac:** the iPad reads `/status` "rangesSaved" (`{"<cine>": [{lo, hi, mac, mag}]}`). Any range the Mac marks as saved turns green on the iPad too, on top of the iPad's own marks (so a save to the iPad's CineMag still shows at once). Checked by PadTest's parser checks.
- **Frameline:** the Mac now writes the camera's production area itself. The iPad still writes it and sends `/prodarea`; whoever writes last wins.

## Fixes along the way

- **Trigger window cut off:** fixed height 600.
- **Hold rings:** the first and second quarters lit together; now one step at a time.
- **Post-trigger fill:** never showed; now it does.
- **Pause:** a separate button between ◀ and ▶. Pressing ▶ again plays faster.
- **Log:** "video.adj keys" printed "adj" instead of the keys.

## Tests

- **Parser checks:** `cd tools/PadTest && swift run PadTest` with no argument (ratio parser). They pass.
- **Full Mac + demo run:** `swift run PadTest <Mac save folder>`. Updated for IN/OUT ranges (no Add Range), but **not run this round**.
- **Checked in the iPad mini simulator against the demo:**
  - IN/OUT make a range.
  - Clear works.
  - Save to Mac turns the range green.
  - The keypad, the WB pop-up and spot, the green marker drag and the 9:16 production area all work, and the area reaches the Mac.
- **Not checkable on the demo (it lacks the keys):** MAX (`info.maxrate`), the temperatures and the camera-side production area.

## Later

- The Mac's video feed on the iPad.
- Thumbnails.
