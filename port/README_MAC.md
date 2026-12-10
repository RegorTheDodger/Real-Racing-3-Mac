# Real Racing 3 PC Port — Apple Silicon (macOS arm64)

This is the same port as the Windows build, rebuilt to compile and run natively on
Apple Silicon Macs. The guest runtime is unchanged: the game's `arm64-v8a` Android
libraries are still loaded by the custom ELF64 loader and executed by Dynarmic —
on macOS the JIT simply uses Dynarmic's **native AArch64 host backend** instead of
the x86-64 one.

Nothing under `src/` was rewritten. The Windows-only layers the game talks to were
replaced by a small compatibility layer in `port/compat/` plus a few `#ifdef __APPLE__`
branches, so the Windows build keeps building exactly as before.

| Windows layer | macOS replacement |
| --- | --- |
| Win32 API (memory, time, files, paths, locks) | `port/compat/win32_shim.cpp` (mmap, mach time, CommonCrypto SHA-256) |
| ANGLE over Direct3D 11 | ANGLE over **Metal** (`gles_bridge.cpp`, EGL display type `METAL_ANGLE`) |
| DirectWrite text | **CoreText** behind a DirectWrite-shaped API (`port/compat/dwrite_coretext.cpp`) |
| WASAPI audio | SDL2 → **CoreAudio** (`audio_opensl.cpp`) |
| WinHTTP | **libcurl** behind a WinHTTP-shaped API (`port/compat/winhttp_shim.cpp`) |
| Win32 launcher window | **AppKit** launcher (`src/configurator_mac.mm`) |
| Winsock2 | BSD sockets via `port/compat/winsock2.h` |
| VEH, console, DPI, `.ico` icon | guarded out on macOS |

The port also carries one real portability fix in shared code: the JNI layer
(`src/jni_env.cpp`) converted `jstring` UTF-16 with `MultiByteToWideChar`, which
assumes Windows' 16-bit `wchar_t`. On macOS `wchar_t` is 32-bit, so those buffers
were overrun by 2× and corrupted the heap. Non-Windows builds now use an explicit
UTF-8 ⇄ UTF-16 codec.

## Credits

* **Original Windows PC port — [PythonnXD](https://github.com/PythonnXD/Real-Racing-3-PC-Port)**
  (`Real-Racing-3-PC-Port`): the ELF64 loader, the Dynarmic-based guest runtime, the JNI,
  GLES, bionic and input shims, and the entire Windows host layer that this build replaces
  piece by piece. This macOS port is a fork of that tree; the Windows build is unchanged.
* **Real Racing 3** © Electronic Arts / Firemonkeys Studios. This project ships no game
  code, APK, or data pack — you supply your own.
* **ANGLE**, **Dynarmic**, **SDL2**, **libcurl**, **zlib**, **boost**, **rg-etc1** and
  **stb** are used under their own licenses (see `third_party/` and `fetch_deps_mac.sh`).
* The macOS work in this tree is GPL-3.0, matching the upstream port's `LICENSE`.

## Why a compatibility layer rather than a rewrite?

Because the game is not source code you can rewrite. All of Real Racing 3's logic ships
as `libRealRacing3.so`, a 33 MB stripped ARM64 binary. "Native" here therefore means
*build the host side natively*, not *rewrite the game*:

* Rewriting the game would mean reimplementing a 2013-era AAA racer from scratch — the
  binary is the only copy of that code that exists.
* Emulating Android/Win32 wholesale (QEMU, Wine, an Android VM) is the opposite trade:
  slow and still wrong, since the game calls a lot of things directly.
* So the only surface that can be *replaced* is the operating system the binary talks to:
  memory, threads, files, sockets, GLES, text, audio, input. That is ~2.7 k lines of
  macOS glue (`port/compat/` + `configurator_mac.mm`) against 18.4 k lines of existing
  port source, and **not one line of the game's code is touched**.

Everything in that glue is a real native API, not emulation: ANGLE's Metal backend for
GLES, CoreText for text, libcurl for HTTP, CoreAudio via SDL2, AppKit for the launcher.
Dynarmic is a JIT, so on Apple Silicon the guest's ARM64 runs through Dynarmic's native
AArch64 host backend — effectively 1:1, which is why the engine runs at ~118 FPS in the
numbers below rather than at emulator speeds.

## Requirements

* Apple Silicon Mac (arm64), macOS 13 or newer
* Xcode Command Line Tools (`xcode-select --install`)
* CMake ≥ 3.20 and Ninja (`brew install cmake ninja`)
* SDL2 (`brew install sdl2` — `sdl2-compat` works too)
* ANGLE with the Metal backend: `libEGL.dylib` + `libGLESv2.dylib` in
  `third_party/angle-macos/lib`
* Your own Real Racing 3 APK (`arm64-v8a`) and `com.ea.games.r3_row` data folder —
  as on Windows, no game files are included

## Build

```bash
cd port

# 1. third-party sources (dynarmic + submodules, boost, zlib, rg-etc1, stb, angle headers)
./fetch_deps_mac.sh

# 2. ANGLE with the Metal backend, installed into third_party/angle-macos/lib
./mac/build_angle.sh

# 3. the port itself (all six binaries land in build-mac/)
./build_mac.sh
```

ANGLE has no Homebrew formula, so `mac/build_angle.sh` builds it from source with
GN/ninja (it fetches depot_tools and ANGLE's DEPS, which takes a while). If you
already have `libEGL.dylib` and `libGLESv2.dylib` with the Metal backend, drop them
into `third_party/angle-macos/lib` and skip step 2. The build sets an
`@executable_path/angle` rpath and copies the dylibs next to the binaries.

Equivalent manual build:

```bash
cmake -S . -B build-mac -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64
ninja -C build-mac
```

## Run

```bash
./build-mac/rr3_pc          # launcher (AppKit window)
./build-mac/rr3_pc --play   # skip the launcher
```

The launcher saves draw distance, the profile name, secondary keys, mouse and gamepad
settings, and the motion blur level. Motion blur defaults to Off and can be set to Low,
Medium or High in the launcher, with `motion_blur=` in the config or `--motion-blur
low|medium|high` on the command line.

It is a per-object velocity-buffer blur. World-space scene draws (opaque and blended alike,
about nine in ten in the test build) are replayed into a half-resolution velocity target
with the bridge's own shader,
using the current and the previous frame's model-view-projection matrix for the same mesh,
so static geometry blurs with the camera and moving cars blur relative to it. A depth-aware
gather then smears the scene and composites it back before the HUD is drawn, which keeps
the HUD sharp. The whole batch is bounded by one GL state save/restore per frame.

The engine simulates at ~60 Hz while the display can present faster, so a presented frame
often carries no new transform; those frames reuse the previous velocity and re-run only
the gather and composite, which keeps the smear continuous instead of pulsing. A static
scene drops the cached velocity after two frames and costs nothing. The window title
carries `MB:<level>` whenever a level other than Off is active — and `MB:<level> (failed)`
if the pass could not be built — so the running game always shows what it is really doing. On the test machine (M-series, 1820x1024) a moving race
measured about 3% average frame rate (High 113.8 vs Off 117.3 FPS) with a few percent on
1%-low frame times; at the 120 FPS cap the pass is within noise (117.4 vs 117.3).
`RR3_MB_SHUTTER_MULT=<n>` is a diagnostic that multiplies the shutter to exaggerate the
effect.

Because the velocity target and the scale target are single-sample, enabling motion blur
turns MSAA off; `msaa_samples` has no effect while a blur level is selected.

On first run the launcher asks for your APK and the `com.ea.games.r3_row` folder;
it extracts `libRealRacing3.so`, `libc++_shared.so` and `libfmodex.so` into
`work_bins/`. Until that is done the game exits with:

```
[RR3] Setup required: select your Real Racing 3 APK to extract libraries and select com.ea.games.r3_row data folder.
```

The launcher is laid out with explicit frames (not Auto Layout, which collapsed
into a pile of overlapping controls here). To check it without staring at the
window:

```bash
RR3_LAUNCHER_LAYOUT_CHECK=1 ./build-mac/rr3_pc   # prints every control + overlap/out-of-bounds count
RR3_LAUNCHER_LAYOUT_CHECK=1 RR3_LAUNCHER_SNAPSHOT=/tmp/launcher.png ./build-mac/rr3_pc  # also renders it
RR3_LAUNCHER_LAYOUT_CHECK=1 RR3_LAUNCHER_WINDOW_SIZE=1280x800 ./build-mac/rr3_pc  # fit-test a laptop screen
```

The window is parked far off-screen while rendering, so nothing appears on your
display. Note that macOS 26 draws some glass controls only on screen, so the
snapshot can be partial; the frame dump is the authoritative check.

In-game keys are unchanged: `F10` cycles window modes, `F11` / `Alt+Enter` toggles
fullscreen, `W`/`S` throttle and brake, `A`/`D` steer, `C` camera, `V` look back,
`Esc` pause. Gamepads (Xbox / DualShock 4 / DualSense / Switch Pro) work through SDL.

## Tests

Every test binary builds from `build_mac.sh`. From `build-mac/`:

| Binary | Status on macOS |
| --- | --- |
| `test_smoke` | passes (SDL, zlib, Dynarmic) |
| `test_gles_jni` | passes — ANGLE/Metal GLES, guest GL through SVC stubs, fake JVM JNI round-trip, texture decoders, text input, glyph-texture placement |
| `test_input_resize` | passes — input, dynamic resize, supersampling FBO, window modes |
| `test_elf_cpu` | JIT/SVC parts pass; the real-library load skips without game data |
| `test_bionic_vfs` | passes; the four tests that read the game's assets skip without game data |

The fixture-dependent tests skip unless the data is present. Point them at your
install (the old `d:\Real Racing 3` layout is still the default):

```bash
RR3_TEST_GAME_DIR="$HOME/RR3" ./test_elf_cpu
RR3_TEST_GAME_DIR="$HOME/RR3" ./test_bionic_vfs
```

`test_input_resize` treats macOS fullscreen specially on purpose: display bounds
are reported in points while a fullscreen window is sized in native framebuffer
pixels, so it checks full coverage plus the display aspect ratio instead of exact
point equality.

## Getting the game files (and verifying them)

The port needs exactly two things, and they must belong to the **same game build**:

1. **`libRealRacing3.so` / `libc++_shared.so` / `libfmodex.so`** — inside a Real Racing 3
   **14.0.1 `arm64-v8a`** APK (the international build is 105,189,283 bytes; an
   `.apkm`/`.xapk` split bundle will not work).
2. **`com.ea.games.r3_row/files/.depot`** — the game data pack (tracks, cars, audio, GUI).
   It is several GB compressed and expands to tens of thousands of files, so budget
   ~13 GB free while the zip and its extracted folder both exist. Judge a pack with the
   checker below, not by its size: the truncated 5.36 GB copy examined here still had
   ~4,900 assets missing.

Where to get them (the repo's own FAQ recommends the first):

* **Project Resurrection** — <https://prr3.devel60.net/> — the distributor the Windows
  port is tested against; their packages ship a matching APK + data pack.
* **Project_RR3 preservation archive** — <https://viduxsh.github.io/Project_RR3> — APK
  v14.0.1 mirrored on archive.org plus Adreno/Mali data downloads.
* **Vanilla APK** — APKMirror / APKPure / Uptodown, “Real Racing 3 (International) 14.0.1”,
  100.32 MB (105,189,283 bytes), arm64-v8a + armeabi-v7a, nodpi.

The port accepts any GPU pack — Adreno (`.atc.dds.z`), Mali (`.etc.dds.z`), Xclipse/Tegra
(`.dxt.dds.z`) or PowerVR (`.ptc.pvr.z`) — it detects the flavour at startup. Adreno is the
most tested.

### Verify before you extract

```bash
cd port
./check_rr3_data.sh ~/Downloads/RR3.apk ~/Downloads/com.ea.games.r3_row_ADRENO.zip
# later, after extracting, check the folder too (it cross-checks against the APK's lists):
./check_rr3_data.sh ~/Downloads/RR3.apk ~/Downloads/com.ea.games.r3_row
```

It checks the APK really contains the three arm64 libraries plus `res/xR.zip`, that the
zip has an intact central directory (i.e. the download finished), the expected `.depot`
entries, and — for an extracted folder — every asset the pack's own `asset_list_base.txtCache.txt`
records, using sizes from the APK's `res/xR.zip` asset lists.

> [!IMPORTANT]
> A browser that stops mid-transfer leaves `<name>.zip.crdownload` (Chrome) or
> `<name>.zip.crswap` (Safari). Those are **not** archives: they have no central
> directory and extracting them silently produces a half-empty `.depot`. That is the
> most common cause of the endless “Downloading assets” screen, and `unzip` will report
> `End-of-central-directory signature not found`. Let the browser finish and rename the
> file to `.zip` first, then run the checker.

A measured example from this machine: a truncated 5.36 GB pack (no central directory)
extracted to 34,303 files, but its own cache listed 36,744 — 4,902 assets / 772.8 MB
missing. The game then reported `nBytesToDownload = 1151350253` and sat on its loading
screen, because it tries to fetch exactly that missing content from EA's Cloudcell
service, whose host no longer resolves.

## First boot with only the APK

The APK is enough to start the engine but not to race. Extract `lib/arm64-v8a/*` into
`work_bins/lib/arm64-v8a/` (the launcher does this for you) and you get a real boot —
the port unpacks the APK's `res/xR.zip` into `userdata/apk/res/` itself:

```
[GLES] ANGLE EGL 1.5 ready: ... ANGLE (Apple, ANGLE Metal Renderer: Apple A18 Pro ...)
[RR3] Loaded libRealRacing3.so (bias=0x11e004000, sha256=57edb631..., build=stock-14.0.1, unresolved=0, quality=High, online=OFF)
[RR3] t=19.7s frame=2036 fps=120.1 drawCalls=18
[RR3] Audio summary: OpenSL framesPlayed=676352 enqueues=1321 (24000Hz 2ch)
```

The engine renders its splash/loading screen (the port's `--dump-at-sec` can save it),
plays audio, and reports `nBytesToDownload = 763181002` — Real Racing 3 keeps cars and
tracks in a separate `com.ea.games.r3_row/files/.depot` download (≈727 MB) that is not
inside the APK. Without an empty `.depot` directory the port exits at startup with
`Libraries OK, but .depot folder was not found`; with one, the game boots and then waits
for that download.

Those assets came from EA's Cloudcell service, which is why `--online` cannot fetch them
any more: `0037-connect.cloudcell.com` no longer resolves, so the AssetManager's sync
fails, and the CDN manifest (`firemonkeys.akamaized.net`) answers **403** without that
session. To get past the loading screen you need a `.depot` matching your APK build
(e.g. from a preserved install, or a private server such as Project Resurrection, which
the port's online mode supports).

The `port/run/` directory used for this experiment is gitignored scratch space: it holds
an `rr3_pc.ini` with absolute paths, the extracted libs/res, `userdata/` and the
`boot_splash.png` frame dump.

## Limitations and port notes

* Motion blur is a per-object velocity-buffer pass. It is skipped automatically when the
  half-resolution targets cannot be created, and it only covers world-space geometry drawn
  with a model-view-projection uniform: 2D/HUD draws are excluded, and blended draws are
  replayed (the engine keeps GL_BLEND enabled for much of the opaque scene) with blending
  forced off in the velocity pass, so the depth test still sorts them correctly. Instanced
  draws are not replayed. A hard camera cut carries one frame of exaggerated velocity
  before the transform pair settles. It also disables MSAA (see above).
* The self-updater is Windows-only. On macOS the launcher checks GitHub at startup and
  offers the new `.dmg` (Download / Later / Skip This Version); `--check-update` does the
  same from the terminal. Installation is still manual. Set `auto_check_updates=false`
  in the config to silence the startup check.
* Upstream v1.4.0 added ARMv7 (`armeabi-v7a`) guest support. The shared CPU and VFS code
  carries it (and its tests are compiled), but macOS cannot run it: `Low4GbArena` needs an
  identity-mapped region in the low 4 GB, and Darwin reserves that range. The runtime
  detects an ARMv7 APK and exits with a clear message before the arena is created; the
  Windows and Linux builds keep full ARMv7 support. Use an `arm64-v8a` APK on macOS.
* The launcher stays open while the game runs. Play spawns the game as a child
  process (`--play --config …`) and the footer exposes **Quit Game**; when the child
  exits, the launcher is brought back. Closing the launcher stops the game too.
* Window modes: **Windowed** is a resizable window, **Borderless** is the same window with no
  titlebar, sized to the usable area so the menu bar and the Dock stay visible and the game
  is not drawn underneath them, and **Fullscreen** covers the whole display. On macOS
  fullscreen uses desktop fullscreen (`SDL_WINDOW_FULLSCREEN_DESKTOP`): the native
  fullscreen path resized the window to 2408x1506 points on a 1637x1024 display for several
  seconds, so the game was drawn zoomed and clipped until the window reached the display
  size.
* The launcher follows upstream v1.5.0's feature set in a single AppKit window with a
  redesigned dark card UI: bordered dropdowns, icon action pills, a table-style Controls
  card, split Gamepad & Mouse card, five post-processing controls per row with live
  values, and a centred three-column Display & graphics grid. It opens maximised to the
  usable screen area (not fullscreen) and fits its controls without scrolling; short
  displays scale the layout down instead, and the blurred backdrop runs under the
  transparent titlebar. It carries version profiles (`versions/<name>/` with per-profile
  userdata, libraries, APK and data folder), dual key bindings, mouse steering, gamepad
  deadzone/sensitivity/rumble, clear-data, post-processing, Discord Rich Presence and the
  About/credits panel. On macOS Discord IPC is a UNIX socket under `$TMPDIR` instead
  of a named pipe. Version profiles sit next to the config file (`--config` parent,
  or `RR3_PORT_BASE_DIR`).
* The binary is a plain executable. `./mac/make_app.sh --portable <dir>` wraps it in a
  `Real Racing 3.app` (icon, ANGLE dylibs, launcher script) suitable for shipping in the
  v1.5.2 `.dmg`; the bundled launcher keeps its config in
  `~/Library/Application Support/Real Racing 3`. `./mac/make_app.sh` with no arguments
  installs a dev-tuned copy into `/Applications` that reuses `run/rr3_pc.ini`. The bundle
  is ad-hoc signed, not notarized.
* Verified here on an Apple Silicon Mac (macOS 27.3, A18 Pro) with ANGLE's Metal
  backend and a complete `com.ea.games.r3_row` data pack: the engine boots from a stock
  14.0.1 APK, loads all guest libraries with `unresolved=0`, passes its asset check,
  reaches the main menu with correct UI text at ~118 FPS and runs OpenSL audio, and
  **races**: the F1 Exhibition at Circuit of The Americas runs in cockpit view with a
  live HUD, the car accelerates and shifts up under throttle, and the field races —
  ~112 FPS average, 63 FPS 1% low at 1820x1024. Nothing in that session needs desktop
  input: the port's own `--tap-at-sec` fires guest touches and `--key-at-sec w 30` holds
  throttle, e.g.

  ```bash
  ./build-mac/rr3_pc --config run/rr3_pc.ini --play --max-seconds 82 \
    --tap-at-sec 18 0.75 0.5 --tap-at-sec 23 0.2 0.45 --tap-at-sec 28 0.32 0.5 \
    --tap-at-sec 33 0.72 0.55 --tap-at-sec 39 0.87 0.955 --key-at-sec 45 w 30 \
    --dump-at-sec 78 run/drive.png run/com.ea.games.r3_row --verbose
  ```

  (MOTORSPORTS -> Formula 1 -> F1 Exhibition -> Cup -> F1 Debut Car -> RACE, then hold
  W.) Keyboard defaults: W/S throttle/brake, A/D steer. Online-only cards such as the
  limited-series `CONTINUE` on the round hub show the game's own "CONNECT TO THE
  INTERNET" dialog because the port runs `online=OFF`; that is the offline path, not a
  port failure.
* Game UI text is rasterised by the Java shim (`GlyphVector` -> CoreText) and blitted
  baseline-relative; `port/src/java_firemint.cpp` must add the baseline row when
  copying DirectWrite's baseline-relative alpha bounds, or glyphs collapse to the few
  rows that survive the clip (the "text renders as dashes" bug fixed in this tree).
  `test_gles_jni`'s `test_glyphvector_text_blit` renders through the real
  `createTexture` / `initWithParagraph` / `renderToTexture` paths and asserts the ink
  lands where the reported bounds say it does, so that regression cannot come back
  silently.
* `renderToTexture` reads the target texture's row layout by attempting an RGBA upload
  and falling back to single-channel coverage, because `createTexture` allocates RGBA
  while a texture the engine owns may be luminance-only.
