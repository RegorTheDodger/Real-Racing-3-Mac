Real Racing 3 — Apple Silicon macOS port (v@VERSION@)
=====================================================

WHAT'S NEW IN v@VERSION@
-----------------------
v1.5.2 fixes two window bugs. Borderless now fills the usable screen area, so the menu bar
and the Dock stay visible and the game is not drawn underneath them. Fullscreen now reaches
the display size at once: the old native fullscreen path resized the window to 2408x1506
points on a 1637x1024 display for several seconds, which drew the game zoomed and clipped.

The launcher and the game are otherwise the v1.5.1 redesign: every settings card uses the
dark bordered field and
pill-button treatment, with custom dropdown chevrons, a table-style Controls card, a split
Gamepad & Mouse card, five post-processing controls across one row with live values, and
blue sliders. The launcher opens maximised inside the usable screen area (menu bar and Dock
stay visible; this is not fullscreen) and fits all of its controls without scrolling. It
includes everything from v1.5: display/performance controls, save restore, and PythonnXD's
upstream v1.5.1 hotfixes.

* Launcher redesign: consistent dark fields, icon action pills, a centred seven-row
  Controls table, a split Gamepad & Mouse card, an even three-column Display & graphics
  grid, and one row of post-processing controls with inline values.
* Game Data: both paths share one field width with vertically centred text, and Get game
  files… now sits at the top-right of the card; its download-page note stays below.
* Launcher sizing: the two columns widen and stay centred, the header art follows the
  right edge of that centred layout, and Play / Quit Game / Quit pin to the bottom-right.
  The bottom of Post-processing and About are no longer clipped, and no setting needs a
  scrollbar; displays shorter than the 794-point design scale the layout down to fit. The
  blurred backdrop runs under the transparent titlebar, so there is no black strip above
  the header.
* Display & graphics: window size (Auto, 1280×720 … 3840×2160), render scale
  (50–200%), FPS cap (Unlimited … 240), anisotropy (1×–16×) and online mode are all in
  the launcher and are saved with the rest of the config on Play.
* Save restore: Backups… lists automatic and pre_restore_* snapshots with file count and
  size, and restores one after copying the current save to a fresh pre_restore_* backup,
  so a restore is reversible.
* Synced with PythonnXD v1.5.1: career/Expert banners keep their matching sprite atlas;
  MP4 commercials play in-window with audio (AVFoundation on macOS), pause the game audio
  and skip from the keyboard, mouse or gamepad; Discord Rich Presence follows the race
  through chase camera and F9 hidden HUD with the newer v14.0.1 track slugs.
* Everything from v1.4 remains: blue launcher accent and Play button, red Quit, the new
  Mac Port icon in the header/Dock/README, game version profiles, dual key bindings,
  mouse steering, gamepad tuning, Discord Rich Presence and the v1.5.0 Graphic Update
  post-processing stack.
* ARMv7 note: upstream v1.4.0 added armeabi-v7a support, but macOS cannot run it
  (Darwin reserves the low 4 GB that 32-bit guest code must map into). Use an
  arm64-v8a APK here; ARMv7 works in the Windows/Linux port.

1. Drag "Real Racing 3" into the Applications folder (the shortcut in this window).

2. Launch it. On first run the launcher asks for two things you must supply yourself.

   Not sure where to get them? Click "Get game files…" in the launcher: it opens the
   Project Resurrection pages in your browser. Direct links:

     APK       https://rr3-apk.devel60.net/rr3-b62.apk
     Data pack https://rr3-upload.devel60.net/asset_zips/com.ea.games.r3_row_adreno.zip

   * APK — the game's arm64-v8a libraries (international build, ~105 MB; the current
     Project Resurrection build works). An .apkm / .xapk split bundle will not work.
     Pick it with "APK (arm64-v8a)" -> Browse..., then click "Extract libraries".

   * Data pack — the com.ea.games.r3_row asset folder containing files/.depot (~4.7 GB
     for the Adreno pack). Unzip it and pick its files folder with "Data folder" -> Browse....
     The pack must be COMPLETELY downloaded: a truncated zip silently extracts to a
     half-empty .depot and the game will sit on "Downloading assets" forever.

   Check both before you extract, with the checker shipped next to this file:

     ./check_rr3_data.sh <your.apk> <your data .zip or com.ea.games.r3_row folder>

3. Press Play. The launcher stays open while the game runs; use **Quit Game** in
   the footer to stop it, and the launcher comes back when the game exits.

   The launcher also handles game version profiles, dual key bindings, mouse and
   gamepad tuning, Discord Rich Presence and save import/export. Motion blur is
   available in the launcher (Off / Low / Medium / High). It checks GitHub for a
   newer DMG at startup and offers a download link; set auto_check_updates=false
   in the config to silence that.

Project Resurrection's data pack ships an UNLOCKED save that the game copies in on
first launch, so every series, car and upgrade is there from the start. Deleting
your save does not create a fresh career (it comes back next launch). For a 0%
career, quit the game and copy the pack's
"character.2.dat_vip_no upgrade_no progress" over your character.2.dat in the saves
folder ("Open saves folder" in the launcher); "..._vip_max_upgrades_no progress"
gives the same with fully upgraded cars.

No game files are bundled here. Real Racing 3 is (c) Electronic Arts / Firemonkeys
Studios. This port is a fork of PythonnXD's Windows PC port:
https://github.com/PythonnXD/Real-Racing-3-PC-Port
Source for this macOS build:
https://github.com/RegorTheDodger/Real-Racing-3-Mac

Requirements: Apple Silicon Mac, macOS 13 or newer.
Settings and extracted libraries live in ~/Library/Application Support/Real Racing 3.
