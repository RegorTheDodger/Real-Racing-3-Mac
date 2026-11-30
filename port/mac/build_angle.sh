#!/usr/bin/env bash
# Build ANGLE (Metal backend) for macOS arm64 and install the two dylibs the
# port links against into third_party/angle-macos/lib.
#
# ANGLE has no Homebrew formula and no official macOS binaries, so it must be
# built from source. This needs: Xcode command line tools, python3, and network
# access (depot_tools + ANGLE's DEPS, several hundred MB).
set -euo pipefail
PORT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ANGLE_SRC="${ANGLE_SRC:-$PORT_DIR/third_party/angle}"
OUT_DIR="${OUT_DIR:-$PORT_DIR/third_party/angle-macos}"
DEPOT_TOOLS="${DEPOT_TOOLS:-$PORT_DIR/third_party/depot_tools}"

if [ ! -d "$ANGLE_SRC/.git" ]; then
    echo "error: ANGLE source not found at $ANGLE_SRC (run fetch_deps_mac.sh first)" >&2
    exit 1
fi

if [ ! -d "$DEPOT_TOOLS" ]; then
    git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git "$DEPOT_TOOLS"
fi
export PATH="$DEPOT_TOOLS:$PATH"

pushd "$ANGLE_SRC" >/dev/null
# Fetch ANGLE's build dependencies (buildtools/gn, vulkan-deps, etc).
gclient sync --no-history -D 2>/dev/null || python3 scripts/bootstrap.py

gn gen out/macos --args='
    is_debug=false
    is_component_build=true
    target_cpu="arm64"
    angle_enable_metal=true
    angle_enable_gl=false
    angle_enable_vulkan=false
    angle_build_all=false
    treat_warnings_as_errors=false
'
ninja -C out/macos libEGL libGLESv2
popd >/dev/null

mkdir -p "$OUT_DIR/lib"
cp "$ANGLE_SRC/out/macos/libEGL.dylib" "$OUT_DIR/lib/"
cp "$ANGLE_SRC/out/macos/libGLESv2.dylib" "$OUT_DIR/lib/"

echo
echo "ANGLE installed into $OUT_DIR/lib"
echo "You can now run port/build_mac.sh"
