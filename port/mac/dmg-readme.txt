Real Racing 3 — Apple Silicon macOS port (v@VERSION@)
=====================================================

WHAT'S NEW IN v@VERSION@
-----------------------
This build adds the blue RR3 launcher treatment and the new Mac Port icon, and
syncs with PythonnXD's PC port through upstream v1.5.0.

* The launcher now uses RR3 blue for its section markers, header “3”, Play button
  and artwork frame. Play is blue; Quit is the same 140×30 size and red; the
  landscape two-column layout and blue-tinted backdrop stay readable over the
  key art.
* The new Mac Port icon is the launcher header, the Dock/app icon, the README
  image, the Discord large image and the Windows .ico. The old icon is gone.

* Game version profiles (New... / Open / Delete): each profile keeps its own
  extracted libraries, APK, data folder and saves, so several RR3 builds can live
  side by side.
* Two key bindings per action, plus mouse steering (sensitivity + wheel scroll)
  and gamepad deadzone / sensitivity / rumble.
* Clear data... removes saves and extracted libraries only - never your APK or
  your com.ea.games.r3_row folder.
* Discord Rich Presence, draw distance, text outlines, stock 7.6.0 and Project
  Resurrection APK detection, and automatic GPU-pack detection.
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
