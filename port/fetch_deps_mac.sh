#!/usr/bin/env bash
# Fetch the third-party sources the macOS build needs.
# (Same set the Windows README lists, except SDL2 comes from Homebrew and ANGLE
#  is built separately by mac/build_angle.sh.)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p third_party
cd third_party

clone() { # url dir
    if [ -d "$2/.git" ]; then
        echo "  $2 already present"
    else
        git clone --depth 1 "$1" "$2"
    fi
}

clone https://github.com/azahar-emu/dynarmic.git dynarmic
clone https://github.com/azahar-emu/ext-boost.git boost
clone https://github.com/madler/zlib.git zlib
clone https://github.com/richgel999/rg-etc1.git rg-etc1
clone https://github.com/nothings/stb.git stb
clone https://github.com/google/angle.git angle

echo "Dynarmic submodules:"
(cd dynarmic && git submodule update --init --recursive --depth 1)

if ! command -v brew >/dev/null 2>&1; then
    echo "warning: Homebrew not found; install sdl2 and pkg-config manually" >&2
else
    brew list sdl2 >/dev/null 2>&1 || brew list sdl2-compat >/dev/null 2>&1 || brew install sdl2
    brew list pkg-config >/dev/null 2>&1 || brew install pkg-config
fi

echo
echo "Next: build ANGLE with mac/build_angle.sh (or drop prebuilt"
echo "libEGL.dylib + libGLESv2.dylib into third_party/angle-macos/lib)."
