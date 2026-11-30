#!/usr/bin/env bash
# Validate the two Real Racing 3 inputs this port needs before you extract or run
# anything: a matching arm64-v8a APK, and a COMPLETE com.ea.games.r3_row data pack
# (either the downloaded .zip or an already-extracted folder).
#
# Exit status: 0 = looks usable, 1 = a problem was found, 2 = bad usage.
set -uo pipefail

usage() {
    cat <<'EOF'
Usage:
  ./check_rr3_data.sh <apk> [data-pack.zip | com.ea.games.r3_row | .../files | .../.depot]

  <apk>          Real Racing 3 14.0.1 arm64-v8a APK (~105,189,283 bytes)
  [data-pack]    optional: the downloaded data zip, or an extracted folder

Checks the APK really contains the three arm64 libraries plus res/xR.zip; that a
zip has an intact central directory (i.e. the download finished) and the expected
.depot entries; and, for an extracted folder, every asset the pack's own
asset_list_base.txtCache.txt records, sized from the APK's res/xR.zip lists.

A folder/zip with an unusual number of files only produces a warning - the
cache-vs-disk comparison is the authority.
EOF
}

fail=0
ok()   { printf '  [ OK ] %s\n' "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; }
bad()  { printf '  [FAIL] %s\n' "$*"; fail=1; }

case "${1:-}" in
    ""|-h|--help) usage; [ -z "${1:-}" ] && exit 2; exit 0 ;;
esac

APK="$1"
DATA="${2:-}"

DEPOT_FILES="asset_list_base.txtCache.txt 0.dat 18.dat"
DEPOT_DIRS="vehicles Tracks gui_assets audio Shaders"
ZIP_PREFIX="com.ea.games.r3_row/files/.depot/"

printf '\n=== APK ===\n'
if [ ! -f "$APK" ]; then
    bad "not found: $APK"
else
    apk_size=$(wc -c < "$APK" | tr -d ' ')
    printf '  path   %s\n  size   %s bytes\n' "$APK" "$apk_size"
    if [ "$apk_size" -lt 50000000 ]; then
        bad "only ${apk_size} bytes - a full RR3 14.0.1 arm64 APK is about 105,189,283 bytes (.apkm/.xapk split bundles are not usable)"
    fi
    if command -v shasum >/dev/null 2>&1; then
        printf '  sha256 %s\n' "$(shasum -a 256 "$APK" | cut -d' ' -f1)"
    fi
    apk_names=$(mktemp "${TMPDIR:-/tmp}/rr3_apk_names.XXXXXX") || apk_names=""
    if [ -z "$apk_names" ] || ! unzip -Z1 "$APK" > "$apk_names" 2>/dev/null; then
        bad "not a readable zip/apk"
    else
        for need in \
            "lib/arm64-v8a/libRealRacing3.so" \
            "lib/arm64-v8a/libc++_shared.so" \
            "lib/arm64-v8a/libfmodex.so" \
            "res/xR.zip"
        do
            if grep -qxF "$need" "$apk_names"; then
                ok "contains $need"
            else
                bad "missing $need (armeabi-v7a-only APK, or an .apkm/.xapk split bundle)"
            fi
        done
    fi
    [ -n "$apk_names" ] && rm -f "$apk_names"
fi

depot=""
if [ -z "$DATA" ]; then
    warn "no data pack given - skipping the .depot checks"
else
    printf '\n=== Data pack ===\n'
    case "$DATA" in
        *.crdownload|*.crswap|*.part|*.download|*.tmp)
            bad "$DATA is an unfinished browser download (suffix '${DATA##*.}'). Wait until it is renamed to *.zip and re-run - never extract a .crdownload/.crswap."
            ;;
        *.zip)
            if [ ! -f "$DATA" ]; then
                bad "not found: $DATA"
            else
                data_size=$(wc -c < "$DATA" | tr -d ' ')
                printf '  path   %s\n  size   %s bytes (%.2f GB)\n' \
                    "$DATA" "$data_size" "$(awk -v s="$data_size" 'BEGIN { printf "%.2f", s / 1e9 }')"
                names=$(mktemp "${TMPDIR:-/tmp}/rr3_names.XXXXXX") || names=""
                if [ -n "$names" ] && unzip -l "$DATA" >/dev/null 2>&1 && unzip -Z1 "$DATA" > "$names" 2>/dev/null; then
                    ok "zip directory intact - the archive finished downloading"
                    entries=$(grep -c "com\.ea\.games\.r3_row/" "$names" 2>/dev/null)
                    entries=${entries:-0}
                    printf '  entries under com.ea.games.r3_row/: %s\n' "$entries"
                    [ "$entries" -lt 10000 ] && warn "fewer than 10,000 entries - unusual for a full pack, but the extracted-folder check is the authoritative one"
                    for f in $DEPOT_FILES; do
                        if grep -qxF "$ZIP_PREFIX$f" "$names"; then
                            ok "contains $f"
                        else
                            bad "missing $f"
                        fi
                    done
                    for d in $DEPOT_DIRS; do
                        if grep -qF "$ZIP_PREFIX$d/" "$names"; then
                            ok "contains $d/"
                        else
                            bad "missing $d/"
                        fi
                    done
                else
                    bad "zip is INCOMPLETE - no central directory, so the download did not finish (truncated transfer). Re-download it in one go."
                fi
                [ -n "$names" ] && rm -f "$names"
            fi
            ;;
        *)
            if [ ! -d "$DATA" ]; then
                bad "not a .zip file or directory: $DATA"
            else
                printf '  path   %s\n' "$DATA"
                for cand in "$DATA/files/.depot" "$DATA/.depot" "$DATA"; do
                    if [ -d "$cand" ] && [ -f "$cand/asset_list_base.txtCache.txt" ]; then
                        depot="$cand"
                        break
                    fi
                done
                if [ -z "$depot" ]; then
                    bad "no .depot/asset_list_base.txtCache.txt under $DATA - point this at com.ea.games.r3_row, its files/ folder, or .depot itself"
                else
                    ok "found depot: $depot"
                    files=$(find "$depot" -type f 2>/dev/null | wc -l | tr -d ' ')
                    printf '  files  %s\n' "$files"
                    [ "$files" -lt 10000 ] && warn "fewer than 10,000 files - unusual for a full pack, but the completeness check below is the authoritative one"
                    for f in $DEPOT_FILES; do
                        if [ -f "$depot/$f" ]; then ok "has $f"; else bad "missing $f"; fi
                    done
                    for d in $DEPOT_DIRS; do
                        if [ -d "$depot/$d" ]; then ok "has $d/"; else bad "missing $d/"; fi
                    done
                fi
            fi
            ;;
    esac
fi

# Deep check: compare the pack's own cache file with what is on disk, using sizes
# from the APK's res/xR.zip asset lists. This is what decides "complete".
if [ -n "$depot" ] && command -v python3 >/dev/null 2>&1; then
    xr=""
    for cand in "$(dirname "$depot")/apk/res/xR.zip" "$(dirname "$(dirname "$depot")")/apk/res/xR.zip"; do
        if [ -f "$cand" ]; then xr="$cand"; break; fi
    done
    if [ -z "$xr" ] && [ -f "$APK" ]; then
        xr="${TMPDIR:-/tmp}/rr3_check_xr.$$.zip"
        if ! unzip -p "$APK" res/xR.zip >"$xr" 2>/dev/null; then
            rm -f "$xr"
            xr=""
        fi
    fi
    if [ -z "$xr" ]; then
        warn "res/xR.zip not available (extract the APK's res/ once, or pass a data folder next to apk/res) - skipping the per-file completeness check"
    else
        printf '\n=== Depot completeness (cache vs disk) ===\n'
        python3 - "$depot" "$xr" <<'PY'
import os, sys, zipfile

depot, xr = sys.argv[1], sys.argv[2]
cache = os.path.join(depot, 'asset_list_base.txtCache.txt')
raw = open(cache, 'rb').read()
head, _, body = raw.partition(b'\n')
build = head[8:].decode('utf-8', 'replace').strip() if len(head) > 8 else '?'
print(f"  asset cache build id: {build}")

entries = []
for line in body.decode('utf-8', 'replace').splitlines():
    if line.startswith('/'):
        entries.append(line.split('\t', 1)[0])
print(f"  assets recorded in the cache: {len(entries)}")

sizes = {}
try:
    with zipfile.ZipFile(xr) as z:
        for name in z.namelist():
            if not (name.startswith('res/asset_list') and name.endswith('.txt')):
                continue
            for line in z.read(name).decode('utf-8', 'replace').splitlines():
                if not line.startswith('/'):
                    continue
                parts = line.split('\t')
                if len(parts) >= 3:
                    try:
                        sizes[parts[0]] = int(parts[2])
                    except ValueError:
                        pass
except Exception as exc:  # noqa: BLE001 - report, do not fail the whole check
    print(f"  could not read {xr}: {exc}")
    sys.exit(0)

# The game merges two roots: the depot, plus the APK's unpacked res/ (shaders,
# feats, eds/*.plist and a few .bin/.cfg files ship only there).
res_root = os.path.join(os.path.dirname(depot), 'apk', 'res')

def root_of(path):
    rel = path.lstrip('/')
    if os.path.exists(os.path.join(depot, rel)):
        return 'depot'
    if os.path.exists(os.path.join(res_root, rel)):
        return 'apk/res'
    return None

# Written by the game itself on first run; never shipped in a pack.
RUNTIME_GENERATED = {'/mgrRacerSettings.bin'}
generated = [p for p in entries if p in RUNTIME_GENERATED]
missing = [p for p in entries if p not in RUNTIME_GENERATED and root_of(p) is None]
missing_bytes = sum(sizes.get(p, 0) for p in missing)
from_depot = sum(1 for p in entries if root_of(p) == 'depot')
print(f"  resolved: {from_depot:,} from .depot, {len(entries) - from_depot - len(missing) - len(generated):,} from apk/res")
if generated:
    print(f"  runtime-generated (ignored): {len(generated)} ({', '.join(generated)})")
print(f"  missing from this copy: {len(missing)} files, {missing_bytes:,} bytes known size")
if missing:
    print("  example missing asset:", missing[0])
    print("  RESULT: the pack is incomplete - the game will ask to re-download these.")
    print("  Re-download the data pack and extract it in one pass; do not top up a partial folder.")
    sys.exit(3)
print("  RESULT: every asset this pack records is present.")
PY
        deep_rc=$?
        if [ "$deep_rc" -eq 3 ]; then
            fail=1
        elif [ "$deep_rc" -ne 0 ]; then
            warn "completeness check could not run (python3 exit $deep_rc)"
        fi
        case "$xr" in "${TMPDIR:-/tmp}"/rr3_check_xr.*) rm -f "$xr" ;; esac
    fi
fi

printf '\n=== Summary ===\n'
if [ "$fail" -ne 0 ]; then
    printf '  NOT READY: fix the [FAIL] lines above before extracting or launching.\n'
    printf '  Sources and step-by-step instructions: port/README_MAC.md ("Getting the game files").\n\n'
    exit 1
fi
printf '  Looks good. Next:\n'
printf '    1. extract the data pack so you have .../files/.depot/\n'
printf '    2. point rr3_pc at it (launcher, or apk_path/readonly_files_dir/work_bins_dir in rr3_pc.ini)\n'
printf '    3. start the game with --verbose and confirm the line:\n'
printf '       [RR3] Depot profile: gpu=... | apk_res=OK | cache_build=<id>\n\n'
exit 0
