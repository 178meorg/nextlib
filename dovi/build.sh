#!/usr/bin/env bash
# Builds the libdovi wrapper (dolby_vision crate) as a static library per Android ABI.
# Output: dovi/output/lib/<abi>/liblzc_dovi.a, linked into libmedia3ext.so by CMake.
set -euo pipefail

BASE_DIR=$(cd "$(dirname "$0")" && pwd)
OUTPUT_DIR=$BASE_DIR/output
ANDROID_ABIS="${ANDROID_ABIS:-x86 x86_64 armeabi-v7a arm64-v8a}"

command -v cargo >/dev/null || { echo "Install Rust (rustup) to build libdovi; see dovi/rust-toolchain.toml" >&2; exit 1; }

FINGERPRINT="$( { cd "$BASE_DIR" && sha256sum build.sh Cargo.toml Cargo.lock rust-toolchain.toml src/*.rs; echo "$ANDROID_ABIS"; } | sha256sum | cut -d' ' -f1)"
if [[ -f "$OUTPUT_DIR/fingerprint" && "$(cat "$OUTPUT_DIR/fingerprint")" == "$FINGERPRINT" ]]; then
  exit 0
fi

rust_target() {
  case "$1" in
    arm64-v8a) echo aarch64-linux-android ;;
    armeabi-v7a) echo armv7-linux-androideabi ;;
    x86) echo i686-linux-android ;;
    x86_64) echo x86_64-linux-android ;;
    *) echo "Unsupported ABI: $1" >&2; exit 1 ;;
  esac
}

cd "$BASE_DIR"
rm -rf "$OUTPUT_DIR"
for abi in $ANDROID_ABIS; do
  target=$(rust_target "$abi")
  # A static library needs no Android linker; the NDK links it into libmedia3ext.so.
  cargo build --release --locked --target "$target"
  mkdir -p "$OUTPUT_DIR/lib/$abi"
  cp "target/$target/release/liblzc_dovi.a" "$OUTPUT_DIR/lib/$abi/"
done
mkdir -p "$OUTPUT_DIR/licenses"
cp -r licenses/. "$OUTPUT_DIR/licenses/"
echo "$FINGERPRINT" > "$OUTPUT_DIR/fingerprint"
