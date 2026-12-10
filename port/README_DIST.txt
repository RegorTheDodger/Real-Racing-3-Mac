Real Racing 3 — Apple Silicon macOS port, v1.5.2
===============================================

Shared runtime synced with PythonnXD's Real Racing 3 PC Port v1.5.1.

This macOS port is built on PythonnXD's Real Racing 3 PC port:
  https://github.com/PythonnXD/Real-Racing-3-PC-Port

v1.5.2 fixes two window bugs. Borderless filled the whole display, so the menu bar and the
Dock covered the game; it now fills the usable area and leaves both visible. Fullscreen used
the native fullscreen path, which resized the window to 2408x1506 points on a 1637x1024
display for several seconds and drew the game zoomed and clipped; it now uses desktop
fullscreen and reaches the display size at once.

v1.5.1 is a launcher redesign on top of v1.5. Every settings card now uses the dark
bordered field and pill-button treatment, with custom dropdown chevrons, a table-style
Controls card, a split Gamepad & Mouse card, five post-processing controls across one row
with live values, and blue sliders. The Game Data paths are vertically centred and the Get
game files button sits at the top-right of that card.

The window opens maximised inside the usable screen area (menu bar and Dock stay visible,
not fullscreen), centres and widens its two columns, pins Play / Quit Game / Quit to the
bottom-right, and drops the scrollbar at normal sizes, so the bottom of Post-processing and
the About card are no longer clipped. Short displays scale the whole layout down to fit
instead of scrolling, and the blurred backdrop runs under the transparent titlebar instead
of leaving a black strip above the header.

v1.5 exposes the display/performance settings and save restore in the launcher, and adds
the upstream v1.5.1 hotfixes (banner atlases, in-window MP4 playback, Discord race state).
It carries every upstream release through v1.5.1 (the Graphic Update plus hotfixes), plus
the macOS motion-blur pass.

WHAT'S NEW IN 1.5.2
-------------------
* Borderless mode fills the usable screen area, so the menu bar and the Dock stay visible
  and the game is not drawn underneath them.
* Fullscreen reaches the display size at once instead of animating through a window larger
  than the display (2408x1506 points on a 1637x1024 screen), which drew the game zoomed and
  clipped for several seconds.

WHAT'S NEW IN 1.5.1
-------------------
* Launcher redesign: custom dark bordered dropdowns with chevrons, icon action pills, a
table-style Controls card with bordered key cells, a split Gamepad & Mouse card, five
post-processing controls across one row with live values and blue sliders, and a centred
even grid for Display & graphics.
* Game Data: both paths use one field width with vertically centred text; Get game files…
moves to the top-right of the card and its download-page note stays under the action row.
* Launcher sizing: the window fills the usable screen area (not fullscreen), the two columns
widen and stay centred, and the footer buttons pin to the bottom-right. Content is sized to
the window, so Post-processing and About are no longer cut off and no setting needs a
scrollbar; short displays scale the layout to fit. The blurred backdrop runs under the
transparent titlebar, so there is no black strip above the header.

WHAT'S NEW IN 1.5
-----------------
* Display & graphics: window size (Auto, 1280×720 … 3840×2160), render scale (50–200%),
  FPS cap (Unlimited … 240), anisotropy (1×–16×) and online mode are all in the
  launcher and are saved with the rest of the config on Play.
* Save restore: Backups… lists automatic and pre_restore_* snapshots with file count and
  size, and restores one after copying the current save to a fresh pre_restore_* backup.
* Synced with PythonnXD v1.5.1:
  - Career/Expert banners keep their matching 960×640 (or 2048×1536) sprite atlas instead
    of falling back to a half-resolution 480×320 sheet.
  - MP4 commercials play in-window with audio (AVFoundation on macOS), pause the game
    audio, and skip with Esc, Space, Enter, left click or gamepad A/B/Start.
  - Discord Rich Presence follows the race through chase camera and F9 hidden HUD, and
    knows the newer v14.0.1 track slugs.
* (1.4) Blue launcher accent sampled from the new icon: section markers, the header “3”,
  the Play button and the artwork frame. Play is blue; Quit is the same 140×30 size
  and red. The landscape two-column layout and blue-tinted backdrop are unchanged
  in structure, so every existing control stays where it was.
* New Mac Port icon in the launcher header and Dock/app bundle, and in the README,
  Discord large image and Windows .ico. The old icon is gone from this tree.
* The launcher stays open while you play. Play starts the game in its own process
  and the footer's Quit Game button stops it; the launcher returns when the game
  exits, ready to play again or change settings.
* (1.2) Fixed the blank launcher window; the content now renders under the fixed footer
  (1.5.1 sizes it to the window, so the normal case no longer scrolls).
* Motion blur: per-object velocity-buffer blur with Off / Low / Medium / High in
  the launcher; the window title shows MB:<level> while it runs.
* Game version profiles: keep several RR3 builds side by side. Each profile has its
  own extracted libraries, APK path, data folder and saves. New… / Open / Delete are
  in the launcher, and the profile dropdown switches between them.
* Two key bindings per action and a "Clear data…" button (saves + extracted
  libraries only; your APK and data pack are never touched).
* Mouse steering with sensitivity and wheel scrolling; gamepad deadzone,
  sensitivity, rumble toggle and strength.
* Discord Rich Presence (the Discord desktop app must be running).
* Draw distance, text outlines, APK autodetection including Project Resurrection,
  stock 7.6.0 support, and GPU-pack detection (Adreno / Mali / Xclipse / PowerVR).
* About/credits panel linking the original port, its releases and the author's
  donation page.
* The startup update check from v1.2.
* ARMv7 (armeabi-v7a) support is in the shared runtime, but it cannot work on
  macOS: Darwin reserves the low 4 GB that 32-bit guest code must map into. Use an
  arm64-v8a APK on macOS; the Windows/Linux port supports ARMv7.
* Also in this build — PythonnXD's v1.5.0 Graphic Update:
  - Post-processing: hardware MSAA (2x / 4x / 8x), FXAA / SMAA, scaling filters
    (Bilinear / Bicubic / Lanczos / FSR 1.0 / Nearest), CAS/RCAS sharpening,
    gamma, contrast, vibrance, and ACES / Filmic tonemapping. The macOS launcher
    has a Post-processing section for these; wheel axis indices stay in the
    config file / command line.
  - GPU texture upscaler (Sharpen 1x, 2x Crisp, 2x Smooth, 2x xBR).
  - Graphics resource usage estimate and a race camera FOV slider (70-150).
  - F3 FPS overlay, F4 input bar, F9 race HUD, F12 screenshot.
  - Steering wheel support, remappable gamepad, secondary keyboard bindings,
    smooth pedals and steering ramp/return tuning.
  - Faster startup and track loading (ATC decode, shader cache, indexed VFS).
  - Automatic save backups with restore; Discord Rich Presence track/race
    status; crash reports (text report on macOS; the Windows-only .dmp minidump
    sidecar is not produced).
  - Fixes across GLES, JNI, OpenSL audio, online HTTP, Dynarmic/bionic, UTF-8
    paths, keybinds, updater, version profiles and save tools.

GAME FILES REQUIRED
-------------------
This download contains only the macOS runtime and launcher. No EA or Firemonkeys
game files are bundled. You need two items from Android, from the SAME game build:

The launcher's "Get game files…" button opens both download pages in your browser.

  APK        https://rr3-apk.devel60.net/rr3-b62.apk
  Data pack  https://rr3-upload.devel60.net/asset_zips/com.ea.games.r3_row_adreno.zip
  All packs  https://rr3-upload.devel60.net/asset_zips/

1. Real Racing 3 APK — Project Resurrection's current arm64-v8a build (b62,
   107,558,708 bytes) or a stock 7.6.0 arm64-v8a APK. An .apkm or .xapk split
   bundle will not work. The APK holds the compiled engine: libRealRacing3.so,
   libc++_shared.so and libfmodex.so. Without those there is no game code to run.

2. Android game data folder — com.ea.games.r3_row, the one containing files/.depot
   It holds tracks, cars, audio, shaders and UI assets. It must be completely
   downloaded and extracted; a truncated zip produces a half-empty .depot and the
   game waits on "Downloading assets" forever.

Verify both before you start:

    ./check_rr3_data.sh <your.apk> <your data .zip or com.ea.games.r3_row folder>

QUICK START
-----------
1. Drag "Real Racing 3" from the disk image into Applications.
2. Launch it. The launcher asks for your APK and your com.ea.games.r3_row folder.
3. Press Extract libraries once, pick the data folder, wait for "Ready to launch".
4. Optional: New… creates a profile with its own saves and libraries; Import save
   brings in an Android character.2.dat or .zip backup.
5. Adjust Display, Graphics or Controls if you like, then press LAUNCH.

UNLOCKED SAVE VS A CAREER FROM 0%
---------------------------------
Project Resurrection's data pack ships an unlocked save (files/doc/character.2.dat)
that the game copies in on first launch, so everything is available from the
start. Deleting your save does not give a fresh career: the next launch restores
the pack's copy. For a 0% career, quit the game and copy the pack's
"character.2.dat_vip_no upgrade_no progress" over your character.2.dat in the
saves folder (the launcher's "Open saves folder" button); use
"..._vip_max_upgrades_no progress" for the same with fully upgraded cars.

Settings, extracted libraries and saves live in
~/Library/Application Support/Real Racing 3 (or under versions/<name>/ when a
profile is active) — nothing is written inside the app.

CONTROLS
--------
Keyboard (defaults; every action can be rebound to two keys in the launcher):
  W / Up Arrow          Throttle (manual acceleration)
  S / Space             Brake
  A / D / Left / Right  Steer
  C                     Camera
  V                     Look back
  Escape                Pause / Back
  F3                    Toggle FPS overlay
  F4                    Toggle input telemetry bar
  F9                    Toggle race HUD
  F10                   Cycle windowed / borderless / fullscreen
  F11 / Option+Enter    Toggle fullscreen
  F12                   Save screenshot

Gamepad (Xbox, DualShock 4 / DualSense, Switch Pro):
  A / Cross or RT / R2     Throttle
  X / Square or LT / L2    Brake
  Left Stick or D-pad      Steer
  LB / L1 or Y / Triangle  Camera
  RB / R1 or B / Circle    Look back
  Menu / Options           Pause

SAVES
-----
Saves live in the active profile's userdata folder (default:
~/Library/Application Support/Real Racing 3/userdata). Use the launcher to export
backups or import saves; importing always copies your existing saves to a
timestamped backup folder first.

NOTES
-----
Motion blur shipped in v1.3 as a per-object velocity-buffer pass. Enabling it
turns MSAA off, because the velocity and scale targets are single-sample. The
v1.5.0 post-processing options are available in the launcher's Post-processing
section; wheel axis indices remain config/command-line-only on macOS.

CREDITS
-------
Original Windows port and runtime: PythonnXD
  https://github.com/PythonnXD/Real-Racing-3-PC-Port
Real Racing 3 is (c) Electronic Arts / Firemonkeys Studios. No game files are
included or redistributed. macOS port source:
  https://github.com/RegorTheDodger/Real-Racing-3-Mac
