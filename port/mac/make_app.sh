#!/bin/sh
# Build "Real Racing 3.app".
#
# Usage:
#   ./mac/make_app.sh                  # install a dev-tuned bundle into /Applications
#                                      # (uses run/rr3_pc.ini with this machine's absolute paths)
#   ./mac/make_app.sh --portable DIR   # build a clean, redistributable bundle into DIR
#                                      # (first run asks for the APK and data folder; config is
#                                      #  stored in ~/Library/Application Support/Real Racing 3)
set -eu

HERE=$(cd "$(dirname "$0")/.." && pwd)
BUILD="$HERE/build-mac"
APP_NAME="Real Racing 3"
MODE=local
DEST_DIR=/Applications
while [ $# -gt 0 ]; do
    case "$1" in
        --portable) MODE=portable; shift ;;
        *) DEST_DIR=$1; shift ;;
    esac
done

VERSION=$(sed -n 's/.*kPortVersion = "\([^"]*\)".*/\1/p' "$HERE/src/config.h")
[ -n "$VERSION" ] || VERSION=0.0.0

[ -x "$BUILD/rr3_pc" ] || { echo "missing $BUILD/rr3_pc (run build_mac.sh first)" >&2; exit 1; }
ICON_SRC="$HERE/assets/rr3_icon_mac.png"
[ -f "$ICON_SRC" ] || { echo "missing icon: assets/rr3_icon_mac.png" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/AppIcon.iconset"
# iconutil's naming convention: <size>x<size>[@2x]
for spec in 16:icon_16x16 32:icon_16x16@2x 32:icon_32x32 64:icon_32x32@2x \
            128:icon_128x128 256:icon_128x128@2x 256:icon_256x256 \
            512:icon_256x256@2x 512:icon_512x512 1024:icon_512x512@2x; do
    sips -z "${spec%%:*}" "${spec%%:*}" "$ICON_SRC" \
        --out "$STAGE/AppIcon.iconset/${spec#*:}.png" >/dev/null
done
iconutil -c icns "$STAGE/AppIcon.iconset" -o "$STAGE/AppIcon.icns"

BUNDLE="$STAGE/$APP_NAME.app"
mkdir -p "$BUNDLE/Contents/MacOS/angle" "$BUNDLE/Contents/Resources"

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Real Racing 3</string>
    <key>CFBundleDisplayName</key><string>Real Racing 3</string>
    <key>CFBundleIdentifier</key><string>local.rr3.pcport</string>
    <key>CFBundleExecutable</key><string>rr3_pc</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.racing-games</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

cp "$BUILD/rr3_pc" "$BUNDLE/Contents/MacOS/rr3_pc.real"
cp "$HERE/third_party/angle-macos/lib/libEGL.dylib" "$BUNDLE/Contents/MacOS/angle/"
cp "$HERE/third_party/angle-macos/lib/libGLESv2.dylib" "$BUNDLE/Contents/MacOS/angle/"
cp "$STAGE/AppIcon.icns" "$BUNDLE/Contents/Resources/AppIcon.icns"
cp "$HERE/assets/launcher_bg.jpg" "$BUNDLE/Contents/Resources/launcher_bg.jpg"
cp "$HERE/assets/launcher_bg_blur.jpg" "$BUNDLE/Contents/Resources/launcher_bg_blur.jpg"
cp "$HERE/assets/launcher_hero.jpg" "$BUNDLE/Contents/Resources/launcher_hero.jpg"
cp "$HERE/assets/launcher_icon.png" "$BUNDLE/Contents/Resources/launcher_icon.png"

if [ "$MODE" = portable ]; then
    cp "$HERE/mac/rr3_pc_portable.ini" "$BUNDLE/Contents/Resources/rr3_pc_portable.ini"
    cat > "$BUNDLE/Contents/MacOS/rr3_pc" <<'LAUNCH'
#!/bin/sh
DIR=$(cd "$(dirname "$0")" && pwd)
SUPPORT="$HOME/Library/Application Support/Real Racing 3"
mkdir -p "$SUPPORT/userdata" "$SUPPORT/work_bins/lib/arm64-v8a" "$SUPPORT/versions"
INI="$SUPPORT/rr3_pc.ini"
if [ ! -f "$INI" ]; then
    sed "s|@SUPPORT@|$SUPPORT|g" "$DIR/../Resources/rr3_pc_portable.ini" > "$INI"
fi
cd "$HOME" 2>/dev/null || cd "$DIR"
exec "$DIR/rr3_pc.real" --config "$INI" "$@"
LAUNCH
else
    cp "$HERE/run/rr3_pc.ini" "$BUNDLE/Contents/MacOS/rr3_pc.ini"
    # Run from the port directory so relative lookups behave like the dev build.
    cat > "$BUNDLE/Contents/MacOS/rr3_pc" <<LAUNCH
#!/bin/sh
DIR=\$(cd "\$(dirname "\$0")" && pwd)
cd "$HERE" 2>/dev/null || cd "\$DIR"
exec "\$DIR/rr3_pc.real" --config "\$DIR/rr3_pc.ini" "\$@"
LAUNCH
fi
chmod +x "$BUNDLE/Contents/MacOS/rr3_pc"

codesign --force --deep --sign - "$BUNDLE" >/dev/null 2>&1 || true

APP="$DEST_DIR/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$DEST_DIR"
cp -R "$BUNDLE" "$APP"
echo "built ($MODE): $APP"
