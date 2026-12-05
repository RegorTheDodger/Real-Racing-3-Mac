Real Racing 3 — Apple Silicon macOS port, v1.2.0
===============================================

WHAT'S NEW IN 1.2.0
-------------------
* Motion blur in the launcher: Off / Low / Medium / High. It applies while the
  camera is moving; static menus and fades stay sharp.
* The launcher checks GitHub at startup and offers a Download / Later / Skip This
  Version prompt when a newer DMG exists. Set auto_check_updates=false in the
  config to turn that check off.


GAME FILES REQUIRED
-------------------
This download contains only the macOS runtime and launcher. No EA or Firemonkeys
game files are bundled. You need two items from Android, from the SAME game build:

The launcher's "Get game files…" button opens both download pages in your browser.

  APK        https://rr3-apk.devel60.net/rr3-b62.apk
  Data pack  https://rr3-upload.devel60.net/asset_zips/com.ea.games.r3_row_adreno.zip
  All packs  https://rr3-upload.devel60.net/asset_zips/

1. Real Racing 3 APK — Project Resurrection's current arm64-v8a build (b62,
   107,558,708 bytes). An .apkm or .xapk split bundle will not work.
   The APK holds the compiled engine: libRealRacing3.so, libc++_shared.so and
   libfmodex.so. Without those there is no game code to run.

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
3. Press Extract for the APK once, pick the data folder, wait for
   "Ready to launch".
4. Optional: Import save to bring in an Android character.2.dat or .zip backup.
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
~/Library/Application Support/Real Racing 3 — nothing is written inside the app.

CONTROLS
--------
Keyboard:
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
Saves live in ~/Library/Application Support/Real Racing 3/userdata. Use the
launcher to export backups or import saves; importing always copies your existing
saves to a timestamped backup folder first.
