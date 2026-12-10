<img src="port/assets/rr3_icon_mac.png" width="96" align="right" alt="Real Racing 3">

# Real Racing 3 — Apple Silicon

[![Release](https://img.shields.io/github/v/release/RegorTheDodger/Real-Racing-3-Mac)](https://github.com/RegorTheDodger/Real-Racing-3-Mac/releases)
[![Downloads](https://img.shields.io/github/downloads/RegorTheDodger/Real-Racing-3-Mac/total)](https://github.com/RegorTheDodger/Real-Racing-3-Mac/releases)
[![Listed on PlayPorted](https://playported.com/badge.svg)](https://playported.com/ports/2802-real-racing-3/)
[![License](https://img.shields.io/github/license/RegorTheDodger/Real-Racing-3-Mac)](LICENSE)
![Platform](https://img.shields.io/badge/platform-macOS%20arm64-000000)
![C++20](https://img.shields.io/badge/C%2B%2B-20-00599C)

Real Racing 3 running natively on Apple Silicon. Not a stream, not a VM, not an emulator
layer: the game's own ARM64 libraries are loaded and executed on your CPU, with the graphics
going out over Metal. It boots to the main menu in about 15 seconds and holds **~118 FPS** at
1820×1024, and yes — you can actually race.

> [!WARNING]
> **No game files are included.** You need your own Real Racing 3 `arm64-v8a` APK and your own
> `com.ea.games.r3_row` data folder. This project contains no EA or Firemonkeys code or assets.

The port is now listed on **[PlayPorted](https://playported.com/ports/2802-real-racing-3/)**,
a catalogue of source ports. You can add the badge to your own page with:

```
[![Listed on PlayPorted](https://playported.com/badge.svg)](https://playported.com/ports/2802-real-racing-3/)
```

## What's new in v1.5.2 — window fixes

Two window bugs are fixed. The launcher and the game are otherwise the same as v1.5.1.

* **Borderless** now fills the usable screen area, not the whole display. The menu bar and
  the Dock stay visible, and the game is no longer drawn underneath them.
* **Fullscreen** now reaches the display size at once. The old path used native fullscreen,
  which resized the window to **2408×1506 points on a 1637×1024 display** for about nine
  seconds; the game was drawn at that larger size, so the UI looked zoomed and clipped.
* **Tests** — the resize test now checks that the fullscreen window matches the display in
  pixels, and the window-mode rule lives in one helper that the game loop and the test both
  read. The old fullscreen path fails that check.

## What's new in v1.5.1 — launcher redesign

The launcher has been rebuilt around the dark, bordered card treatment: custom dropdown
fields with chevrons, icon action pills, a table-style **Controls** card, a split
**Gamepad & Mouse** card, five post-processing controls across one row with live values,
and blue sliders. Every card uses the same field, button and spacing metrics, so the
settings read as one interface instead of a stack of stock AppKit controls.

* **Game Data** — version actions are compact icon pills, the two paths share one field
  width and are vertically centred, and **Get game files…** now sits at the top-right of
  the card. The download-page note stays below the action row.
* **Display & graphics** — one even three-column grid: window mode, quality, V-Sync and
  verbose logs; window size, FPS cap and motion blur; scale, anisotropy and online mode.
  Each hint sits under the control it explains.
* **Controls** — a bordered, centred seven-row table with alternating rows and inline
  key dropdowns, instead of a floating list.
* **Gamepad & Mouse** — one split card with a divider, keeping the gamepad sliders left
  and mouse sensitivity/steering/wheel options right.
* **Post-processing** — AA, MSAA, tonemap, upscaler and texture upscale across the top
  row, with FOV, sharpening, gamma, contrast and vibrance sliders below and values that
  update as you drag.
* **Sizing** — the window opens **maximised inside the usable screen area** (menu bar and
  Dock stay visible; this is not fullscreen), the two columns widen and stay centred, and
  **Play / Quit Game / Quit** pin to the bottom-right. The blurred key art runs under the
  transparent titlebar, so there is no black strip above the header.
* **No scrolling** — content is sized to the window; Post-processing and About are no longer
  clipped. Displays shorter than the 794-point design scale the whole layout down to fit.

All v1.5 settings, save restore and upstream v1.5.1 hotfixes are unchanged.

## What's new in v1.5

### Display controls and save restore

The **Display & graphics** card now exposes the settings that previously required editing
`rr3_pc.ini`: **window size** (Auto or 1280×720 through 3840×2160), **render scale**
(50–200%), **FPS cap** (Unlimited through 240), **anisotropy** (1×–16×) and **online mode**.
All five are written to the config on Play, alongside the existing mode, quality and
post-processing controls.

**Backups…** in Game data lists the automatic and `pre_restore_*` save snapshots with their
file count and size, and restores one into `userdata/doc` after copying the current save to
a new `pre_restore_*` backup, so a restore is reversible.

### PythonnXD v1.5.1 hotfixes

* Career banners in Expert and other `gui_assets` menus no longer grab a half-resolution
  480×320 sprite sheet: the VFS keeps a tier's own atlas and texture format together.
* MP4 commercials now play in-window with audio, pause the game audio, and skip with
  Esc, Space, Enter, left click or gamepad A/B/Start. macOS uses AVFoundation instead of
  Windows Media Foundation.
* Discord Rich Presence stays on the race while driving (including chase camera and F9
  hidden HUD) and knows the newer v14.0.1 track slugs.

### v1.4 — Blue launcher and new icon

The macOS launcher now wears RR3's blue: the section markers, the header's “3”, the
**Play** button and the artwork frame use the blue sampled from the new app icon. **Quit**
is now the same 140×30 size as Play and is red, so stopping the port is as easy to hit as
starting it. The blue-tinted blurred backdrop keeps the key art readable behind the
landscape two-column layout.

The new **Mac Port** artwork is used for the launcher header, the macOS app icon, the
README, the Discord large image and the Windows `.ico`; the old icon is gone from this
tree. The app icon is generated from `port/assets/rr3_icon_mac.png`, with a small
`launcher_icon.png` for the in-window header.

### Motion blur (from v1.3)

A per-object **velocity-buffer motion blur** replaces the quarter-resolution radial
post-process that was withdrawn from v1.2. World-space scene draws (about nine in ten in
the test build; a draw with no tracked position buffer keeps its sharp pixels) are replayed
into a half-resolution target with the bridge's own shader, using the current and the
previous frame's model-view-projection matrix for the same mesh, so static geometry blurs
with the camera and moving cars blur relative to it. A depth-aware gather smears the scene
and composites it back before the HUD is drawn, so the HUD and cockpit stay sharp.

Off/Low/Medium/High are selectable in the launcher and via `motion_blur`/`--motion-blur`,
with 1.10/0.030, 2.00/0.060 and 3.20/0.095 shutter/UV-clamp and 32 per-pixel-jittered
gather taps. The window title carries `MB:<level>` whenever a level other than Off is
active, and `MB:<level> (failed)` if the pass could not be built, so the running game
always shows what it is really doing.

The engine simulates at ~60 Hz while the display can present faster, so roughly every other
presented frame carries no new transform; those frames reuse the previous frame's velocity,
which keeps the smear continuous instead of pulsing to sharp. A genuinely static scene
(garage, menus, paused) drops the cached velocity after two frames and then skips the pass
entirely. The velocity and scale targets are single-sample, so enabling motion blur also
disables MSAA.

Measured on the test machine (M-series, 1820x1024): High 113.8 average FPS / 60.0 1%-low
versus Off 117.3 / 63.6 in a moving race — about 3% average frame rate, with the
half-resolution gather dominating the difference — and within noise (117.4 vs 117.3) at the
120 FPS cap.

### Upstream: PythonnXD's v1.3.0 release

Everything in **[PythonnXD's v1.3.0 release](https://github.com/PythonnXD/Real-Racing-3-PC-Port/releases)**
is in this build — the commits came in with the last upstream sync, and this release makes
them part of the macOS release line:

* **Menu cards no longer shrink when the resolution changes** — the 3D scene stays at 1.0
  scale, so the cards keep their size.
* **The render resolution is gone from the title.**
* **Discord Rich Presence** shows the current mode and version. On macOS it uses the
  Discord IPC socket under `$TMPDIR`, so the desktop app must be running.
* **Higher draw distance on High and Ultra.**
* **White pixelated text and decal outlines.**
* **Web links open in your browser** — the game's links go through the host, which on macOS
  runs `/usr/bin/open` instead of the Windows shell call.
* **Real Racing 3 v7.6.0 support**, including the legacy `GlyphVector`/metrics path and the
  bionic shims it needs.
* **Project Resurrection APK detection** that no longer depends on the APK's version
  string.
* **Clear data…** in the launcher, which removes saves and extracted libraries without
  touching your APK or data pack.

### Upstream: PythonnXD's v1.5.0 Graphic Update

The shared runtime also carries **[PythonnXD's v1.5.0 release](https://github.com/PythonnXD/Real-Racing-3-PC-Port/releases/tag/v1.5.0)** (6 Dec):

* **Post-processing** — hardware MSAA (2×/4×/8×), FXAA/SMAA, scaling filters (Bilinear,
  Bicubic, Lanczos, FSR 1.0, Nearest), CAS/RCAS sharpening, gamma, contrast, vibrance, and
  ACES/Filmic tonemapping.
* **GPU texture upscaler** — Sharpen 1×, 2× Crisp, 2× Smooth and 2× xBR, skipping normal maps
  and avoiding halos on transparent edges.
* **Graphics resource estimate** and a race camera FOV slider (70–150).
* **Hotkeys** — F3 FPS overlay, F4 input bar, F9 race HUD, F12 screenshot.
* **Controls** — steering-wheel axis mapping (deadzone, linearity, pedal invert, combined
  pedals), remappable gamepad buttons, secondary keyboard bindings, smooth pedals and
  steering ramp/return tuning.
* **Faster startup and track loading** from quicker ATC texture decoding, shader caching and
  indexed VFS lookups.
* **Saves and diagnostics** — automatic save backups with restore, track/race status in
  Discord Rich Presence, and crash reports with minidumps. Online mode stays off until you
  turn it on.
* Bug fixes across GLES, JNI, OpenSL audio, online HTTP, Dynarmic/bionic, UTF-8 paths,
  keybinds, the updater, version profiles and save tools.

> [!NOTE]
> Upstream exposes the new options in a Windows Post-processing tab. The macOS AppKit
> launcher now has a matching **Post-processing** section (anti-aliasing, MSAA, upscaler,
> texture upscale, tonemap, FOV, sharpening, gamma, contrast, vibrance), and every key is
> also editable in `rr3_pc.ini` or on the command line. Steering-wheel axis indices remain
> config/CLI-only on macOS. The Windows-only minidump writer is replaced by the text crash
> report on macOS, and MSAA is force-disabled while motion blur is active.

None of this would exist without PythonnXD's work: the ELF loader, Dynarmic guest runtime
and the JNI/GLES/bionic/input shims are his. Star the
[original project](https://github.com/PythonnXD/Real-Racing-3-PC-Port) and consider
[supporting him](https://buymeacoffee.com/paithon_xd).

> [!NOTE]
> Upstream v1.4.0 added **ARMv7 (armeabi-v7a)** game support. That path is present in the
> shared code, but **macOS cannot run it**: Darwin reserves the low 4 GB address space that
> 32-bit guest code must be identity-mapped into. The macOS build detects an ARMv7 APK and
> stops with a clear message instead of crashing; use an **arm64-v8a** APK (RR3 7.6.0 or
> Project Resurrection), or the Windows/Linux build for ARMv7.

## See it running

[![Demo: an F1 race on Apple Silicon](docs/demo-poster.jpg)](https://www.youtube.com/watch?v=bxmezeI0ghA)

**[▶ Watch the demo on YouTube](https://www.youtube.com/watch?v=bxmezeI0ghA)** — the macOS build
racing an **F1 Grand Prix**: green lights, cockpit view, live HUD (lap, timer, position, speed), the
car accelerating and shifting under throttle, through to `RACE COMPLETE`. Click the frame or the
link to play it.

## Install

1. Download the latest `RealRacing3-macOS-v1.5.2.dmg` from [Releases](https://github.com/RegorTheDodger/Real-Racing-3-Mac/releases/latest).
2. Open it and drag **Real Racing 3** into *Applications*.
3. Launch it once. The launcher asks for:
   * your **APK** — the **Get game files…** button has both download links, and the port
     accepts stock 7.6.0 or Project Resurrection builds (`arm64-v8a` only). **Extract
     libraries** unpacks `libRealRacing3.so`, `libc++_shared.so` and `libfmodex.so` into the
     active version profile,
   * your **`com.ea.games.r3_row`** folder (the one containing `files/.depot`).
4. Optionally press **New…** first to give this build its own profile (saves + libraries), then
   pick your display, graphics and control settings and hit **Play**.

Your APK and data folder are only read. Saves, extracted libraries and settings all live in
`~/Library/Application Support/Real Racing 3`, so nothing writes inside the app bundle.

The build is ad-hoc signed, not notarized: if macOS asks you to confirm the first launch of a
downloaded copy, that is expected — open it from Finder and allow it once.

## Roadmap

What we plan to do next, newest release first. This is a plan, not a promise: the order can
change, and a finished item ships in the release it belongs to.

| Change | Why | Status |
| --- | --- | --- |
| **Install updates from the launcher** | The launcher already finds a newer release. Next it downloads the `.dmg` and replaces the app, instead of opening the release page. | Planned |
| **Signed and notarized build** | Sign with an Apple Developer ID and notarize the `.dmg`, so macOS stops asking you to confirm the first launch. | Planned |
| **Free-space check before extracting** | The launcher reads the free space on the target volume and stops before unpacking when the data pack and its extracted folder will not both fit (~13 GB). | Planned |
| **Motion blur with MSAA** | Give the velocity pass its own target, so a blur level no longer turns MSAA off. | Planned |
| **Parity with upstream** | Sync each [PythonnXD release](https://github.com/PythonnXD/Real-Racing-3-PC-Port/releases) and port its new settings to the macOS launcher. | Ongoing |
| **ARMv7 (`armeabi-v7a`) APKs** | The shared code supports them, but Darwin reserves the low 4 GB that 32-bit guest code must map into. macOS still needs an `arm64-v8a` APK. | Blocked, looking for a way |
| **Intel Macs** | There is no x86-64 build of this port. | Not planned |

## Requirements

| | |
| --- | --- |
| Mac | Apple Silicon (M1 or newer), arm64 |
| OS | macOS 13 Ventura or newer |
| Disk | ~13 GB free while the data zip and its extracted folder both exist |
| Input | Keyboard, mouse or any SDL-supported gamepad |
| You supply | Project Resurrection APK + `com.ea.games.r3_row` data pack |

Intel Macs are not supported; there is no x86-64 build of this port.

## Controls

| Action | Keyboard | Gamepad |
| --- | --- | --- |
| Throttle | `W` or `Up` | `A` / `RT` |
| Brake | `S` or `Space` | `X` / `LT` |
| Steer | `A` / `D` or arrows | Left stick / D-pad |
| Camera | `C` | `LB` / `Y` |
| Look back | `V` | `RB` / `B` |
| Pause | `Esc` | `Start` |
| Window mode | `F10` cycles, `F11` / `Alt+Enter` fullscreen | — |

Xbox, DualShock 4, DualSense and Switch Pro pads are picked up automatically. Every action
can be rebound to two keys in the launcher's **Controls** section; gamepad deadzone,
sensitivity and rumble, and mouse steering sensitivity, are there too.

## What's inside

The game ships as `libRealRacing3.so`, a stripped 33 MB ARM64 binary — that is the only copy
of the game's code that exists, so the port keeps it untouched and replaces the *operating
system* around it instead:

* **CPU** — a custom ELF64 loader plus Dynarmic's native **AArch64 host backend**, so guest
  ARM64 runs essentially 1:1 on the Apple cores.
* **Android runtime** — a bionic libc/libm/pthread/TLS layer, the JNI environment, the
  Firemint Java shim (`Activity`, `Bitmap`, `Canvas`, `GlyphVector`, `SharedPreferences`, …)
  and the asset/VFS layer that unpacks the APK's resources.
* **Graphics** — ANGLE's **Metal** backend behind EGL 1.5 / GLES 2–3, with dynamic resize,
  supersampled FBOs, render scale, MSAA and anisotropic filtering.
* **Text** — **CoreText** behind a DirectWrite-shaped API. Menu labels, HUD numbers and
  multi-line paragraph text all lay out and blit correctly.
* **Audio** — OpenSL ES implemented on **CoreAudio** through SDL2 (24 kHz stereo).
* **Network** — libcurl behind a WinHTTP-shaped API; the game runs offline by design.
* **Launcher** — one **AppKit** window that opens maximised to the usable screen area (not
  fullscreen) and fits its controls without scrolling (v1.5.1), for game profiles, files,
  display/graphics options, dual key bindings, mouse/gamepad tuning, save import/export,
  Discord and credits.
  Its **Get game files…** button opens the APK and data-pack download pages in your browser,
  and it checks GitHub at startup and offers the new `.dmg` when a release is newer.

Dynarmic and the shims all come from the original Windows port (see *Credits*); the Metal,
CoreText, CoreAudio, AppKit and POSIX layers are what this repository adds. `port/README_MAC.md`
has the full technical write-up, including the layer-by-layer mapping, the test status and
every known difference.

## Verified on

* Apple Silicon, macOS 27.3, ANGLE Metal renderer, complete 14.0.1 data pack.
* The demo is a real capture: 1820×1024 render at ~115 FPS (`[windowed][1820x1024][115.7 FPS]` in
  the title bar), uploaded to YouTube as recorded.
* Boot from a stock APK: all guest libraries resolve (`unresolved=0`), asset check passes,
  main menu with correct text at 118 FPS average / 65.6 FPS 1% low.
* A full race: MOTORSPORTS → Formula 1 → F1 Exhibition → Cup → F1 Debut Car → RACE at Circuit
  of The Americas — cockpit view, live HUD (lap, timer, position, speed, gear), opponents on
  track, car accelerating and shifting up under throttle, steering and collisions responding.
  111.6 FPS average / 62.8 FPS 1% low in-race, zero GL errors, OpenSL audio playing.
* Recorded on video: [the demo above](https://www.youtube.com/watch?v=bxmezeI0ghA) is an F1 race played on this build
  (`115.7 FPS` in the title bar of the full-resolution capture it was trimmed from).
* Project Resurrection's **b62** APK with its matching Adreno pack: `gpu=Adreno (ATC)`,
  `gui=960x640`, `apk_res=OK`, `unresolved=0`, 109 FPS average in the menu.

## Your game files

The port needs two things, and they must come from the **same game build**:

1. **APK** — Project Resurrection's current **b62** build, `arm64-v8a` (107,558,708 bytes).
   An `.apkm`/`.xapk` split bundle will not work.
2. **Data** — `com.ea.games.r3_row/files/.depot`: tracks, cars, audio, GUI. Several GB
   compressed; the extracted folder is ~8.5 GB.

### Everything unlocked, or a career from 0%

Project Resurrection's data pack **ships an unlocked save**: `files/doc/character.2.dat`
(4,447,697 bytes) already has every series, car and upgrade, and the game copies it into your
profile on first launch — that is why the demo above is an F1 race on a first boot. Deleting your
profile save does **not** start a new career: the next launch just restores the pack's copy
(verified here — an empty profile boots and lands with that exact 4.4 MB save).

The pack also ships two "no progress" variants next to it:

* `character.2.dat_vip_no upgrade_no progress` — nothing unlocked, which is what a career from 0%
  looks like. Verified here: copy it over your `character.2.dat`, launch, and it is kept as-is
  instead of being replaced by the unlocked save.
* `character.2.dat_vip_max_upgrades_no progress` — same, with every car fully upgraded.

To use one, open the game's save folder — **Open saves folder** in the launcher
(`~/Library/Application Support/Real Racing 3/userdata/doc` for the app, `port/run/userdata/doc` for a
source build) — quit the game, then copy the variant over `character.2.dat` (keep a copy of the
original first if you want the unlocked career back).

### Where to get them — Project Resurrection

Both files come from **[Project Resurrection](https://prr3.devel60.net/)**, the community project
that keeps RR3 installable and playable after EA shut the game down.

**You do not need to download these by hand.** The launcher's **Get game files…** button opens
these same pages in your browser for you; the app fetches nothing itself and bundles nothing, it
just saves you from hunting for the links:

| What | Link |
| --- | --- |
| **APK** (b62) | [rr3-apk.devel60.net/rr3-b62.apk](https://rr3-apk.devel60.net/rr3-b62.apk) |
| **Data pack — Adreno** (the one tested here) | [com.ea.games.r3_row_adreno.zip](https://rr3-upload.devel60.net/asset_zips/com.ea.games.r3_row_adreno.zip) |
| All data packs, if you want another GPU flavour | [rr3-upload.devel60.net/asset_zips/](https://rr3-upload.devel60.net/asset_zips/) |
| Project site · FAQ · troubleshooting · Discord | [prr3.devel60.net](https://prr3.devel60.net/) · [FAQ](https://prr3.devel60.net/faq/) · [troubleshooting](https://prr3.devel60.net/troubleshoot/) · [Discord](https://discord.gg/project-resurrection-official-server-1482888689854971997) |

Use the APK and the data pack from the **same build**, otherwise the game decides its assets are
out of date and asks to re-download them.

Judge a pack by the checker, not its size:

```bash
cd port
./check_rr3_data.sh ~/Downloads/rr3-b62.apk ~/Downloads/com.ea.games.r3_row_adreno.zip
./check_rr3_data.sh ~/Downloads/rr3-b62.apk ~/Downloads/com.ea.games.r3_row   # after extracting
```

It verifies the APK really contains the three arm64 libraries and `res/xR.zip`, that the zip
has an intact central directory, the expected `.depot` entries, and every asset the pack's own
`asset_list_base.txtCache.txt` lists.

> [!IMPORTANT]
> A browser that stops mid-transfer leaves `<name>.zip.crdownload` or `.crswap`. Those are not
> archives; extracting them silently produces a half-empty `.depot`, and the game then sits on
> "Downloading assets" forever. Let the download finish and rename it to `.zip` first.

All GPU texture flavours work — Adreno (`.atc.dds.z`), Mali (`.etc.dds.z`),
Xclipse/Tegra (`.dxt.dds.z`), PowerVR (`.ptc.pvr.z`). The flavour is detected at startup;
Adreno is the most tested.

## Build from source

Requirements: Xcode Command Line Tools, CMake ≥ 3.20, Ninja, SDL2 (`brew install cmake ninja sdl2`).

```bash
cd port
./fetch_deps_mac.sh    # dynarmic, boost, zlib, rg-etc1, stb, ANGLE headers
./mac/build_angle.sh   # ANGLE with the Metal backend (~long; needs depot_tools)
./build_mac.sh         # six binaries in build-mac/
```

If you already have `libEGL.dylib` and `libGLESv2.dylib` with ANGLE's Metal backend, drop them
into `third_party/angle-macos/lib` and skip the ANGLE step.

Then either run the binaries directly:

```bash
./build-mac/rr3_pc            # AppKit launcher
./build-mac/rr3_pc --play     # straight into the game
```

…or make a real app bundle:

```bash
./mac/make_app.sh                    # dev copy in /Applications, reuses run/rr3_pc.ini
./mac/make_app.sh --portable ./out   # redistributable Real Racing 3.app (used for the DMG)
```

## Tests

All five suites are built by `build_mac.sh` and restore nothing from the network:

| Binary | Covers |
| --- | --- |
| `test_smoke` | SDL, zlib, Dynarmic boot |
| `test_elf_cpu` | ELF loader, SVC trampolines, JIT (real-library load skips without game data) |
| `test_bionic_vfs` | bionic libc, VFS and asset unpacking (4 tests skip without game data) |
| `test_gles_jni` | ANGLE/Metal GLES, guest GL calls, JNI round-trip, texture decoders, glyph-texturing |
| `test_input_resize` | input mapping, dynamic resize, supersampling FBO, window modes |

Point the fixture-dependent tests at a real install with
`RR3_TEST_GAME_DIR="$HOME/Library/Application Support/Real Racing 3" ./test_elf_cpu`.

Useful runtime flags for debugging: `--verbose`, `--dump-at-sec <n> <png>` (also writes
`<name>_present.png` with what the window actually shows, and `--dump-backbuffer` dumps the
window instead of the render target), `--tap-at-sec` / `--hold-at-sec` / `--key-at-sec`
(scripted guest input; the hold variant keeps a touch down for N seconds, which is what
actually drives the car in the race), `--max-seconds`,
`RR3_LAUNCHER_LAYOUT_CHECK=1` (prints every launcher control and a layout problem count).

## FAQ

**Is this an emulator?**
No. There is no Android OS, Linux kernel or VM. The game's ARM64 code is translated by
Dynarmic straight to native ARM64 and macOS APIs are called directly.

**Can you send me the game?**
No. Tracks, cars, audio, UI assets and the engine binaries belong to EA and Firemonkeys. Bring
your own APK and data folder.

**Why is an APK needed at all?**
`com.ea.games.r3_row` only holds assets inside `.depot`. The compiled engine libraries live in
the APK, so the launcher extracts them once.

**Which version works?**
Project Resurrection's b62 build is the supported one, and it is what the launcher's
game-files button links to. Vanilla 14.0.1 also runs here, but other `arm64-v8a` builds are
untested and `armeabi-v7a` APKs will not work.

**Stuck on "Downloading assets"?**
Almost always a truncated or mismatched data pack. Run `check_rr3_data.sh`, make sure the APK
and pack are the same build, and enable verbose logs for the `[RR3] Depot profile:` line.

**Why do online cards say "CONNECT TO THE INTERNET"?**
The port runs offline: EA's Cloudcell service no longer resolves, so online-only events show
the game's own dialog. Single-player racing, championships and F1 Exhibition all work.

**Can I move the app?**
Yes, anywhere. Settings and extracted libraries stay in
`~/Library/Application Support/Real Racing 3`.

**Where does the Windows port live?**
This macOS build is a fork of it — see *Credits* below. That project is unchanged by this one.

## Credits

* **Original port (runtime and Windows build): [PythonnXD](https://github.com/PythonnXD/Real-Racing-3-PC-Port).**
  This macOS version reuses its ELF loader, Dynarmic guest runtime, JNI/GLES/bionic/input
  shims and tooling, and replaces the Windows host layers. Without that work there would be
  nothing here to build on.
* **Real Racing 3** © Electronic Arts / Firemonkeys Studios. All trademarks, binaries and game
  assets remain theirs; nothing of it is redistributed here.
* [Project Resurrection](https://prr3.devel60.net/) — community APK and data-pack distribution for Real Racing 3
* [azahar-emu/dynarmic](https://github.com/azahar-emu/dynarmic) — ARM64 JIT
* [google/angle](https://github.com/google/angle) — GLES over Metal
* [libsdl-org/SDL](https://github.com/libsdl-org/SDL) — windowing, CoreAudio, input
* [madler/zlib](https://github.com/madler/zlib), [richgel999/rg-etc1](https://github.com/richgel999/rg-etc1),
  [nothings/stb](https://github.com/nothings/stb), [azahar-emu/ext-boost](https://github.com/azahar-emu/ext-boost)

## License

The port's source is [GPL-3.0](LICENSE): use it, modify it, redistribute it under the same
terms. Real Racing 3 and everything shipped inside the APK or `.depot` is not covered by that
license and is not distributed here.
