#!/usr/bin/env bash
# Build the RR3 port for Apple Silicon (macOS arm64).
set -euo pipefail
cd "$(dirname "$0")"

BUILD_DIR="${BUILD_DIR:-build-mac}"

cmake -S . -B "$BUILD_DIR" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    "$@"

cmake --build "$BUILD_DIR" --parallel

echo
echo "Built:"
echo "  $BUILD_DIR/rr3_pc          (launcher; --play skips the launcher)"
echo "  $BUILD_DIR/test_smoke      (Dynarmic A64 smoke test)"
echo "  $BUILD_DIR/test_elf_cpu    (ELF loader + JIT)"
echo "  $BUILD_DIR/test_bionic_vfs (bionic libc + VFS)"
echo "  $BUILD_DIR/test_gles_jni   (ANGLE/Metal GLES + fake JNI + text)"
echo "  $BUILD_DIR/test_input_resize (input, resize, supersampling FBO)"
