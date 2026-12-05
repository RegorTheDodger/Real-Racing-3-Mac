Real Racing 3 — Apple Silicon macOS port, v1.2.1
===============================================

This macOS port is built on PythonnXD's Real Racing 3 PC port:
  https://github.com/PythonnXD/Real-Racing-3-PC-Port

v1.4.1 brings the macOS build up to date with every upstream release through v1.4.0.

WHAT'S NEW IN 1.2.1
-------------------
* The launcher stays open while you play. Play starts the game in its own process
  and the footer's Quit Game button stops it; the launcher returns when the game
  exits, ready to play again or change settings.
* (1.2) Fixed the blank launcher window; the content now renders and scrolls under
  the fixed footer.
* (1.2) Motion blur is temporarily disabled (roadmap; see below).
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
  F10                   Cycle windowed / borderless / fullscreen
  F11 / Option+Enter    Toggle fullscreen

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

ROADMAP
-------
Motion blur is temporarily disabled: the post-process does not render correctly
yet, so there is no launcher control and motion_blur is forced off. It will
return in a later release.

CREDITS
-------
Original Windows port and runtime: PythonnXD
  https://github.com/PythonnXD/Real-Racing-3-PC-Port
Real Racing 3 is (c) Electronic Arts / Firemonkeys Studios. No game files are
included or redistributed. macOS port source:
  https://github.com/RegorTheDodger/Real-Racing-3-Mac
