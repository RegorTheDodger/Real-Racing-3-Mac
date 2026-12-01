#!/bin/sh
# Build the redistributable DMG from tracked sources:
#   Real Racing 3.app        (portable bundle, config in ~/Library/Application Support)
#   READ ME - how to install.txt  (mac/dmg-readme.txt, version substituted)
#   check_rr3_data.sh        (the APK + data-pack checker the readme refers to)
#   Applications -> /Applications
#
# Usage: ./mac/make_dmg.sh [output.dmg]
#   default: dist/RealRacing3-macOS-v<kPortVersion>.dmg
set -eu

HERE=$(cd "$(dirname "$0")/.." && pwd)

VERSION=$(sed -n 's/^inline constexpr const char\* kPortVersion = "\([^"]*\)";.*/\1/p' \
    "$HERE/src/config.h" | head -1)
[ -n "$VERSION" ] || { echo "could not read kPortVersion from src/config.h" >&2; exit 1; }

OUT=${1:-$HERE/dist/RealRacing3-macOS-v$VERSION.dmg}
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
PAYLOAD="$STAGE/payload"
mkdir -p "$PAYLOAD"

"$HERE/mac/make_app.sh" --portable "$PAYLOAD" >/dev/null

sed "s/@VERSION@/$VERSION/g" "$HERE/mac/dmg-readme.txt" > "$PAYLOAD/READ ME - how to install.txt"
cp "$HERE/check_rr3_data.sh" "$PAYLOAD/check_rr3_data.sh"
chmod +x "$PAYLOAD/check_rr3_data.sh"
ln -sfn /Applications "$PAYLOAD/Applications"

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil create -volname "Real Racing 3" -srcfolder "$PAYLOAD" -ov -format UDZO "$OUT" >/dev/null

echo "built: $OUT"
ls -lh "$OUT"
