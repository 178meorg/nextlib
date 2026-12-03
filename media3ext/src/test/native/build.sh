#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../.." && pwd)
out="$root/build/host"
mkdir -p "$out"
jdk=${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")}
# Test against the same FFmpeg release as Android, not the host's potentially incompatible version.
version=$(sed -n 's/^FFMPEG_VERSION=//p' "$root/ffmpeg/setup.sh")
: "${version:?Missing Android FFmpeg version}"
prefix="$out/install-$version"
if [[ ! -f "$prefix/.complete" ]]; then
  if [[ ! -d "$out/ffmpeg-$version" ]]; then
    curl -fL --retry 3 "https://ffmpeg.org/releases/ffmpeg-$version.tar.gz" -o "$out/ffmpeg.tar.gz"
    tar -xzf "$out/ffmpeg.tar.gz" -C "$out"
  fi
  (
    cd "$out/ffmpeg-$version"
    ./configure --prefix="$prefix" --disable-everything --disable-autodetect \
      --disable-asm --enable-shared --disable-static --disable-programs --disable-doc \
      --disable-avdevice --disable-avfilter --disable-network \
      --enable-demuxer=rm --enable-protocol=file --enable-parsers \
      --enable-decoder=rv10,rv20,rv30,rv40,cook,sipr,ra_144,ra_288,atrac3,aac,ac3,mp3 \
      --extra-ldflags="-Wl,-rpath,$prefix/lib"
    make -j8
    make install
    touch "$prefix/.complete"
  )
fi
c++ -std=c++17 -fPIC -shared -Wall -Wextra -Wno-unused-parameter \
  -I"$jdk/include" -I"$jdk/include/linux" -I"$prefix/include" \
  -I"$root/media3ext/src/test/native" \
  "$root/media3ext/src/main/cpp/ffextractor.cpp" \
  "$root/media3ext/src/main/cpp/ffmain.cpp" \
  "$root/media3ext/src/main/cpp/ffcommon.cpp" \
  "$root/media3ext/src/main/cpp/ffaudio.cpp" \
  "$root/media3ext/src/main/cpp/ffvideo.cpp" \
  -L"$prefix/lib" -Wl,-rpath,"$prefix/lib" \
  -lavformat -lavcodec -lavutil -lswscale -lswresample \
  -o "$out/libnextlib_demux_test.so"
