#!/bin/bash

set -euo pipefail

# Versions
VPX_VERSION=1.13.0
DAV1D_VERSION=1.5.4
MBEDTLS_VERSION=3.6.7
FFMPEG_VERSION=9.0.1
LIBASS_VERSION=0.17.5
FREETYPE_VERSION=2.14.1
FRIBIDI_VERSION=1.0.16
HARFBUZZ_VERSION=14.4.0
FONTCONFIG_VERSION=2.16.0
EXPAT_VERSION=2.8.4
UNIBREAK_VERSION=7.0

# Directories
BASE_DIR=$(cd "$(dirname "$0")" && pwd)
BUILD_DIR=$BASE_DIR/build
OUTPUT_DIR=$BASE_DIR/output
SOURCES_DIR=$BASE_DIR/sources
FFMPEG_DIR=$SOURCES_DIR/ffmpeg-$FFMPEG_VERSION
VPX_DIR=$SOURCES_DIR/libvpx-$VPX_VERSION
DAV1D_DIR=$SOURCES_DIR/dav1d-$DAV1D_VERSION
MBEDTLS_DIR=$SOURCES_DIR/mbedtls-$MBEDTLS_VERSION

# Configuration
ANDROID_ABIS="${ANDROID_ABIS:-x86 x86_64 armeabi-v7a arm64-v8a}"
ANDROID_PLATFORM=21
ENABLED_DECODERS="vorbis opus flac alac pcm_mulaw pcm_alaw pcm_dvd wmav2 mp2 mp3 amrnb amrwb aac ac3 eac3 dca mlp truehd h264 hevc mpeg1video mpeg2video mpegvideo mpeg4 wmv2 wmv3 vc1 vp8 vp9 libvpx_vp8 libvpx_vp9 libdav1d rv10 rv20 rv30 rv40 cook sipr ra_144 ra_288 atrac3 pgssub dvdsub dvbsub"
JOBS=${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || echo 8)}

# Gradle supplies ANDROID_SDK_HOME / ANDROID_NDK_HOME / ANDROID_CMAKE_VERSION; standalone callers may use ANDROID_HOME.
CATALOG="$BASE_DIR/../gradle/libs.versions.toml"
ANDROID_HOME=${ANDROID_HOME:-${ANDROID_SDK_HOME:-${ANDROID_SDK_ROOT:-}}}
if [[ -z "$ANDROID_HOME" && -f "$BASE_DIR/../local.properties" ]]; then
  ANDROID_HOME=$(sed -n 's/^sdk\.dir=\(.*\)/\1/p' "$BASE_DIR/../local.properties")
fi
: "${ANDROID_HOME:?Set ANDROID_HOME or ANDROID_SDK_HOME to your Android SDK directory}"
ANDROID_NDK_VERSION=${ANDROID_NDK_VERSION:-$(sed -n 's/^ndk = "\(.*\)"/\1/p' "$CATALOG")}
ANDROID_CMAKE_VERSION=${ANDROID_CMAKE_VERSION:-$(sed -n 's/^cmake = "\(.*\)"/\1/p' "$CATALOG")}
ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-"$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION"}
CMAKE_EXECUTABLE="$ANDROID_HOME/cmake/$ANDROID_CMAKE_VERSION/bin/cmake"

# Set up host platform variables
HOST_PLATFORM="linux-x86_64"
case "$OSTYPE" in
darwin*) HOST_PLATFORM="darwin-x86_64" ;;
linux*) HOST_PLATFORM="linux-x86_64" ;;
msys)
  case "$(uname -m)" in
  x86_64) HOST_PLATFORM="windows-x86_64" ;;
  i686) HOST_PLATFORM="windows" ;;
  esac
  ;;
esac

TOOLCHAIN_PREFIX="${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/${HOST_PLATFORM}"

# Check if sdkmanager is needed for CMake
if [[ -x "$CMAKE_EXECUTABLE" ]]; then
  :
elif command -v sdkmanager &> /dev/null; then
  echo "Using sdkmanager from PATH"
  echo y | sdkmanager --sdk_root="${ANDROID_HOME}" "cmake;${ANDROID_CMAKE_VERSION}"
else
  SDKMANAGER_EXECUTABLE="${ANDROID_HOME}/cmdline-tools/latest/bin/sdkmanager"
  if [[ -x "$SDKMANAGER_EXECUTABLE" ]]; then
    echo "Using sdkmanager from Android SDK"
    echo y | "$SDKMANAGER_EXECUTABLE" --sdk_root="${ANDROID_HOME}" "cmake;${ANDROID_CMAKE_VERSION}"
  else
    echo "Error: CMake $ANDROID_CMAKE_VERSION not found and sdkmanager unavailable" >&2
    exit 1
  fi
fi

[[ -x "$TOOLCHAIN_PREFIX/bin/clang" && -x "$CMAKE_EXECUTABLE" ]] || {
  echo "Android NDK or CMake installation is incomplete." >&2
  exit 1
}

for tool in curl tar make pkg-config meson ninja nasm python3 gperf; do
  command -v "$tool" >/dev/null || { echo "Missing build tool: $tool" >&2; exit 1; }
done

# Include script changes, selected ABIs, and toolchain paths in the cache key; a failed build is never cached.
function hashConfig() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi
}
BUILD_KEY=$( (cat "$BASE_DIR/setup.sh"; echo "$ANDROID_ABIS"; echo "$ANDROID_NDK_HOME"; echo "$ANDROID_CMAKE_VERSION") | hashConfig | cut -d ' ' -f 1)
if [[ -f "$OUTPUT_DIR/.build-key" ]] && [[ "$(cat "$OUTPUT_DIR/.build-key")" == "$BUILD_KEY" ]]; then
  exit 0
fi

# Clean stale build and output artifacts whenever version, ABI, or toolchain changes.
rm -rf "$OUTPUT_DIR" "$BUILD_DIR"
mkdir -p "$SOURCES_DIR" "$OUTPUT_DIR"

# Publish a source directory only after a complete download and extraction.
downloadSource() (
  destination=$2
  [[ ! -d "$destination" ]] || exit 0
  staging=$(mktemp -d "$SOURCES_DIR/.download.XXXXXX")
  trap 'rm -rf "$staging"' EXIT
  curl --fail --location --retry 3 --retry-all-errors "$1" -o "$staging/source.tar"
  tar -xf "$staging/source.tar" -C "$staging"
  mv "$staging/$(basename "$destination")" "$destination"
)

function setAbiToolchain() {
  case $ABI in
    armeabi-v7a) NATIVE_CPU=arm; NATIVE_TARGET=armv7a-linux-androideabi ;;
    arm64-v8a) NATIVE_CPU=aarch64; NATIVE_TARGET=aarch64-linux-android ;;
    x86) NATIVE_CPU=x86; NATIVE_TARGET=i686-linux-android ;;
    x86_64) NATIVE_CPU=x86_64; NATIVE_TARGET=x86_64-linux-android ;;
    *) echo "Unsupported architecture: $ABI" >&2; exit 1 ;;
  esac
}

function buildMeson() {
  local name=$1 source=$2
  shift 2
  for ABI in $ANDROID_ABIS; do
    setAbiToolchain
    local prefix="$BUILD_DIR/external/$ABI" build="$BUILD_DIR/$name/$ABI"
    local cross="$BUILD_DIR/$name/$ABI.meson"
    mkdir -p "$BUILD_DIR/$name"
    cat > "$cross" <<EOF
[binaries]
c = '$TOOLCHAIN_PREFIX/bin/$NATIVE_TARGET$ANDROID_PLATFORM-clang'
cpp = '$TOOLCHAIN_PREFIX/bin/$NATIVE_TARGET$ANDROID_PLATFORM-clang++'
ar = '$TOOLCHAIN_PREFIX/bin/llvm-ar'
strip = '$TOOLCHAIN_PREFIX/bin/llvm-strip'
pkg-config = '$(command -v pkg-config)'
nasm = '$(command -v nasm)'

[properties]
needs_exe_wrapper = true
pkg_config_libdir = '$prefix/lib/pkgconfig'

[host_machine]
system = 'android'
cpu_family = '$NATIVE_CPU'
cpu = '$NATIVE_CPU'
endian = 'little'
EOF
    rm -rf "$build"
    PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig" meson setup "$build" "$source" \
      --cross-file="$cross" --prefix="$prefix" --libdir=lib \
      --buildtype=release --default-library=static --wrap-mode=nodownload \
      -Db_staticpic=true -Dprefer_static=true -Dauto_features=disabled "$@"
    ninja -C "$build" -j"$JOBS"
    ninja -C "$build" install
  done
}

function buildCmake() {
  local name=$1 source=$2
  shift 2
  for ABI in $ANDROID_ABIS; do
    local build="$BUILD_DIR/$name/$ABI"
    rm -rf "$build"
    "$CMAKE_EXECUTABLE" -S "$source" -B "$build" \
      -DANDROID_PLATFORM="$ANDROID_PLATFORM" -DANDROID_ABI="$ABI" \
      -DCMAKE_TOOLCHAIN_FILE="$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" \
      -DCMAKE_INSTALL_PREFIX="$BUILD_DIR/external/$ABI" -DCMAKE_INSTALL_LIBDIR=lib \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-z,max-page-size=16384" "$@"
    "$CMAKE_EXECUTABLE" --build "$build" -j "$JOBS"
    "$CMAKE_EXECUTABLE" --install "$build"
  done
}

function buildAutotools() (
  name=$1 source=$2
  shift 2
  for ABI in $ANDROID_ABIS; do
    setAbiToolchain
    build="$BUILD_DIR/$name/$ABI"
    rm -rf "$build"
    mkdir -p "$build"
    cd "$build"
    CC="$TOOLCHAIN_PREFIX/bin/$NATIVE_TARGET$ANDROID_PLATFORM-clang" \
      AR="$TOOLCHAIN_PREFIX/bin/llvm-ar" RANLIB="$TOOLCHAIN_PREFIX/bin/llvm-ranlib" \
      NM="$TOOLCHAIN_PREFIX/bin/llvm-nm" STRIP="$TOOLCHAIN_PREFIX/bin/llvm-strip" \
      CFLAGS="-O3 -fPIC" LDFLAGS="-Wl,-z,max-page-size=16384" \
      PKG_CONFIG="$(command -v pkg-config) --static" PKG_CONFIG_PATH= \
      PKG_CONFIG_LIBDIR="$BUILD_DIR/external/$ABI/lib/pkgconfig" \
      "$source/configure" --host="$NATIVE_TARGET" --prefix="$BUILD_DIR/external/$ABI" "$@"
    make -j"$JOBS"
    make install
  done
)

function buildLibVpx() {
  pushd "$VPX_DIR"

  for ABI in $ANDROID_ABIS; do
    local VPX_AS=${TOOLCHAIN_PREFIX}/bin/llvm-as
    case $ABI in
    armeabi-v7a)
      EXTRA_BUILD_FLAGS="--force-target=armv7-android-gcc --disable-neon"
      TOOLCHAIN=armv7a-linux-androideabi21-
      ;;
    arm64-v8a)
      EXTRA_BUILD_FLAGS="--force-target=armv8-android-gcc"
      TOOLCHAIN=aarch64-linux-android21-
      ;;
    x86)
      EXTRA_BUILD_FLAGS="--force-target=x86-android-gcc --disable-sse2 --disable-sse3 --disable-ssse3 --disable-sse4_1 --disable-avx --disable-avx2 --enable-pic"
      VPX_AS=$(command -v nasm)
      TOOLCHAIN=i686-linux-android21-
      ;;
    x86_64)
      EXTRA_BUILD_FLAGS="--force-target=x86_64-android-gcc --disable-sse2 --disable-sse3 --disable-ssse3 --disable-sse4_1 --disable-avx --disable-avx2 --enable-pic --disable-neon --disable-neon-asm"
      VPX_AS=$(command -v nasm)
      TOOLCHAIN=x86_64-linux-android21-
      ;;
    *)
      echo "Unsupported architecture: $ABI"
      exit 1
      ;;
    esac

    CC=${TOOLCHAIN_PREFIX}/bin/${TOOLCHAIN}clang \
      CXX=${TOOLCHAIN_PREFIX}/bin/${TOOLCHAIN}clang++ \
      LD=${TOOLCHAIN_PREFIX}/bin/${TOOLCHAIN}clang \
      AR=${TOOLCHAIN_PREFIX}/bin/llvm-ar \
      AS=${VPX_AS} \
      STRIP=${TOOLCHAIN_PREFIX}/bin/llvm-strip \
      NM=${TOOLCHAIN_PREFIX}/bin/llvm-nm \
      LDFLAGS="-Wl,-z,max-page-size=16384" \
      ./configure \
      --prefix="$BUILD_DIR/external/$ABI" \
      --libc="${TOOLCHAIN_PREFIX}/sysroot" \
      --enable-vp8 \
      --enable-vp9 \
      --enable-static \
      --disable-shared \
      --disable-examples \
      --disable-docs \
      --enable-realtime-only \
      --enable-install-libs \
      --enable-multithread \
      --disable-webm-io \
      --disable-libyuv \
      --enable-better-hw-compatibility \
      --disable-runtime-cpu-detect \
      ${EXTRA_BUILD_FLAGS}

    make clean || true
    make -j"$JOBS"
    make install
  done
  popd
}

function buildFfmpeg() {
  pushd "$FFMPEG_DIR"
  EXTRA_BUILD_CONFIGURATION_FLAGS=""
  COMMON_OPTIONS=""

  for decoder in $ENABLED_DECODERS; do
    COMMON_OPTIONS="${COMMON_OPTIONS} --enable-decoder=${decoder}"
  done

  for ABI in $ANDROID_ABIS; do
    EXTRA_BUILD_CONFIGURATION_FLAGS=""

    case $ABI in
    armeabi-v7a)
      TOOLCHAIN=armv7a-linux-androideabi21-
      CPU=armv7-a
      ARCH=arm
      ;;
    arm64-v8a)
      TOOLCHAIN=aarch64-linux-android21-
      CPU=armv8-a
      ARCH=aarch64
      ;;
    x86)
      TOOLCHAIN=i686-linux-android21-
      CPU=i686
      ARCH=i686
      EXTRA_BUILD_CONFIGURATION_FLAGS=--disable-asm
      ;;
    x86_64)
      TOOLCHAIN=x86_64-linux-android21-
      CPU=x86-64
      ARCH=x86_64
      ;;
    *)
      echo "Unsupported architecture: $ABI"
      exit 1
      ;;
    esac

    DEP_CFLAGS="-I$BUILD_DIR/external/$ABI/include"
    DEP_LD_FLAGS="-L$BUILD_DIR/external/$ABI/lib"

    PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$BUILD_DIR/external/$ABI/lib/pkgconfig" ./configure \
      --prefix="$BUILD_DIR/$ABI" \
      --enable-cross-compile \
      --x86asmexe="$(command -v nasm)" \
      --arch=$ARCH \
      --cpu=$CPU \
      --cross-prefix="${TOOLCHAIN_PREFIX}/bin/$TOOLCHAIN" \
      --nm="${TOOLCHAIN_PREFIX}/bin/llvm-nm" \
      --ar="${TOOLCHAIN_PREFIX}/bin/llvm-ar" \
      --ranlib="${TOOLCHAIN_PREFIX}/bin/llvm-ranlib" \
      --strip="${TOOLCHAIN_PREFIX}/bin/llvm-strip" \
      --extra-cflags="-O3 -fPIC $DEP_CFLAGS" \
      --extra-ldflags="$DEP_LD_FLAGS -Wl,-z,max-page-size=16384" \
      --pkg-config="$(command -v pkg-config)" \
      --pkg-config-flags=--static \
      --target-os=android \
      --enable-shared \
      --disable-static \
      --disable-doc \
      --disable-programs \
      --disable-everything \
      --disable-vulkan \
      --disable-avdevice \
      --disable-avformat \
      --disable-avfilter \
      --disable-symver \
      --enable-parsers \
      --enable-demuxers \
      --enable-swresample \
      --enable-avformat \
      --enable-libvpx \
      --enable-libdav1d \
      --enable-protocol=file,http,https,mmsh,mmst,pipe,rtmp,rtmps,rtmpt,rtmpts,rtp,tls \
      --enable-version3 \
      --enable-mbedtls \
      --extra-ldexeflags=-pie \
      --disable-debug \
      ${EXTRA_BUILD_CONFIGURATION_FLAGS} \
      ${COMMON_OPTIONS}

    echo "Building FFmpeg for $ARCH..."
    make clean || true
    make -j"$JOBS"
    make install

    OUTPUT_LIB=${OUTPUT_DIR}/lib/${ABI}
    mkdir -p "${OUTPUT_LIB}"
    cp "${BUILD_DIR}"/"${ABI}"/lib/*.so "${OUTPUT_LIB}"

    OUTPUT_HEADERS=${OUTPUT_DIR}/include/${ABI}
    mkdir -p "${OUTPUT_HEADERS}"
    cp -r "${BUILD_DIR}"/"${ABI}"/include/* "${OUTPUT_HEADERS}"
  done
  popd
}

downloadSource "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-${MBEDTLS_VERSION}/mbedtls-${MBEDTLS_VERSION}.tar.bz2" "$MBEDTLS_DIR"
downloadSource "https://github.com/webmproject/libvpx/archive/refs/tags/v${VPX_VERSION}.tar.gz" "$VPX_DIR"
downloadSource "https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.gz" "$FFMPEG_DIR"
downloadSource "https://github.com/videolan/dav1d/archive/refs/tags/${DAV1D_VERSION}.tar.gz" "$DAV1D_DIR"
downloadSource "https://github.com/libass/libass/releases/download/$LIBASS_VERSION/libass-$LIBASS_VERSION.tar.xz" "$SOURCES_DIR/libass-$LIBASS_VERSION"
downloadSource "https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VERSION.tar.xz" "$SOURCES_DIR/freetype-$FREETYPE_VERSION"
downloadSource "https://github.com/fribidi/fribidi/releases/download/v$FRIBIDI_VERSION/fribidi-$FRIBIDI_VERSION.tar.xz" "$SOURCES_DIR/fribidi-$FRIBIDI_VERSION"
downloadSource "https://github.com/harfbuzz/harfbuzz/releases/download/$HARFBUZZ_VERSION/harfbuzz-$HARFBUZZ_VERSION.tar.xz" "$SOURCES_DIR/harfbuzz-$HARFBUZZ_VERSION"
downloadSource "https://www.freedesktop.org/software/fontconfig/release/fontconfig-$FONTCONFIG_VERSION.tar.xz" "$SOURCES_DIR/fontconfig-$FONTCONFIG_VERSION"
downloadSource "https://github.com/libexpat/libexpat/releases/download/R_${EXPAT_VERSION//./_}/expat-$EXPAT_VERSION.tar.xz" "$SOURCES_DIR/expat-$EXPAT_VERSION"
downloadSource "https://github.com/adah1972/libunibreak/releases/download/libunibreak_${UNIBREAK_VERSION//./_}/libunibreak-$UNIBREAK_VERSION.tar.gz" "$SOURCES_DIR/libunibreak-$UNIBREAK_VERSION"

buildCmake mbedtls "$MBEDTLS_DIR" -DUSE_STATIC_MBEDTLS_LIBRARY=ON -DUSE_SHARED_MBEDTLS_LIBRARY=OFF -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF
buildLibVpx
buildMeson dav1d "$DAV1D_DIR" -Denable_tools=false -Denable_tests=false
buildMeson freetype "$SOURCES_DIR/freetype-$FREETYPE_VERSION" -Dharfbuzz=disabled -Dzlib=system -Dmmap=enabled
buildMeson fribidi "$SOURCES_DIR/fribidi-$FRIBIDI_VERSION" -Ddocs=false -Dbin=false -Dtests=false
buildMeson harfbuzz "$SOURCES_DIR/harfbuzz-$HARFBUZZ_VERSION" -Dtests=disabled -Dutilities=disabled -Dsubset=disabled -Draster=disabled -Dvector=disabled -Dgpu=disabled
buildCmake expat "$SOURCES_DIR/expat-$EXPAT_VERSION" -DEXPAT_SHARED_LIBS=OFF -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF -DEXPAT_BUILD_DOCS=OFF
buildMeson fontconfig "$SOURCES_DIR/fontconfig-$FONTCONFIG_VERSION" -Dxml-backend=expat -Dcache-build=disabled -Ddefault-fonts-dirs=/system/fonts -Dadditional-fonts-dirs=/product/fonts,/system_ext/fonts
buildAutotools unibreak "$SOURCES_DIR/libunibreak-$UNIBREAK_VERSION" --disable-shared --enable-static
# Upstream Autotools supplies the public symbol export list for the shared library.
# Its font dependencies are static, so consumers only need libass.so.
buildAutotools libass "$SOURCES_DIR/libass-$LIBASS_VERSION" --enable-shared --disable-static --enable-fontconfig --enable-libunibreak --disable-test --disable-profile

for ABI in $ANDROID_ABIS; do
  mkdir -p "$OUTPUT_DIR/lib/$ABI" "$OUTPUT_DIR/include/$ABI"
  cp "$BUILD_DIR/external/$ABI/lib/libass.so" "$OUTPUT_DIR/lib/$ABI/"
  cp -R "$BUILD_DIR/external/$ABI/include/ass" "$OUTPUT_DIR/include/$ABI/"
done

for entry in "libass-$LIBASS_VERSION/COPYING" "freetype-$FREETYPE_VERSION/docs/FTL.TXT" "fribidi-$FRIBIDI_VERSION/COPYING" "harfbuzz-$HARFBUZZ_VERSION/COPYING" "fontconfig-$FONTCONFIG_VERSION/COPYING" "expat-$EXPAT_VERSION/COPYING" "libunibreak-$UNIBREAK_VERSION/LICENCE"; do
  mkdir -p "$OUTPUT_DIR/licenses/native-dependencies/$(dirname "$entry")"
  cp "$SOURCES_DIR/$entry" "$OUTPUT_DIR/licenses/native-dependencies/$entry"
done

buildFfmpeg
printf '%s\n' "$BUILD_KEY" > "$OUTPUT_DIR/.build-key"
