Real Racing 3 — Apple Silicon macOS port (v@VERSION@)
=====================================================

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

3. Press LAUNCH. No account, no online services required.

   The launcher's Motion blur row (Off / Low / Medium / High) is off by default. The
   launcher also checks GitHub for a newer DMG at startup and offers a download link;
   set auto_check_updates=false in the config if you would rather it did not.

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
