#!/usr/bin/env bash
# Build fpgstream. Linux targets compile natively inside Alpine (musl);
# Windows is cross-compiled with MinGW-w64 from Debian/Ubuntu.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ALPINE_IMAGE=${ALPINE_IMAGE:-alpine:3.22}
JOBS=${JOBS:-$(nproc)}
TARGET=""
PRINT=0

usage() { echo "usage: $0 --target linux-x86_64|linux-aarch64|windows-x86_64|all | --print-versions"; exit 1; }
while [ $# -gt 0 ]; do
  case $1 in
    --target) TARGET=${2:-}; shift 2 ;;
    --print-versions) PRINT=1; shift ;;
    *) usage ;;
  esac
done

# ---------- version resolution (every value can be pinned through the environment) ----------
latest_tag() { # repo, regex
  git ls-remote --tags --refs "$1" | awk -F/ '{print $NF}' | grep -E "$2" \
    | sed -E 's/^[^0-9]*//; s/-/./g' | sort -V | tail -n1
}
resolve_versions() {
  : "${FFMPEG_VERSION:=$(curl -fsSL https://ffmpeg.org/releases/ \
      | grep -oE 'ffmpeg-[0-9]+(\.[0-9]+)+\.tar\.xz' | sed -E 's/^ffmpeg-//; s/\.tar\.xz$//' | sort -uV | tail -n1)}"
  : "${ZLIB_VERSION:=$(latest_tag https://github.com/madler/zlib '^v[0-9]+(\.[0-9]+)+$')}"
  # FFmpeg's TLS backend does not build against mbedTLS 4.x: stay on 3.6 LTS.
  : "${MBEDTLS_VERSION:=$(latest_tag https://github.com/Mbed-TLS/mbedtls '^mbedtls-3\.6\.[0-9]+$')}"
  : "${FREETYPE_VERSION:=$(latest_tag https://github.com/freetype/freetype '^VER-[0-9]+-[0-9]+-[0-9]+$')}"
  : "${HARFBUZZ_VERSION:=$(latest_tag https://github.com/harfbuzz/harfbuzz '^[0-9]+\.[0-9]+\.[0-9]+$')}"
  : "${X264_COMMIT:=$(git ls-remote https://code.videolan.org/videolan/x264.git refs/heads/stable | cut -f1)}"
  local v
  for v in FFMPEG_VERSION ZLIB_VERSION MBEDTLS_VERSION FREETYPE_VERSION HARFBUZZ_VERSION X264_COMMIT; do
    [ -n "${!v}" ] || { echo "could not resolve $v" >&2; exit 1; }
    export "${v?}"
  done
}
print_versions() {
  local v
  for v in FFMPEG_VERSION ZLIB_VERSION MBEDTLS_VERSION FREETYPE_VERSION HARFBUZZ_VERSION X264_COMMIT; do
    echo "$v=${!v}"
  done
}

if [ "$PRINT" = 1 ]; then resolve_versions; print_versions; exit 0; fi

case $TARGET in
  all)
    resolve_versions
    for t in linux-x86_64 linux-aarch64 windows-x86_64; do bash "$0" --target "$t"; done
    (cd "$ROOT/dist" && sha256sum fpgstream-* > SHA256SUMS.txt)
    exit 0 ;;
  linux-x86_64|linux-aarch64|windows-x86_64) ;;
  *) usage ;;
esac

# ---------- Linux: re-execute inside Alpine of the right architecture ----------
if [[ $TARGET == linux-* ]] && [ ! -f /etc/alpine-release ]; then
  platform=linux/amd64; [ "$TARGET" = linux-aarch64 ] && platform=linux/arm64
  resolve_versions
  exec docker run --rm --platform "$platform" -v "$ROOT:/src" -w /src \
    -e FFMPEG_VERSION -e ZLIB_VERSION -e MBEDTLS_VERSION -e FREETYPE_VERSION \
    -e HARFBUZZ_VERSION -e X264_COMMIT -e HOST_OWNER="$(id -u):$(id -g)" \
    "$ALPINE_IMAGE" sh -c "apk add --no-cache bash build-base curl git xz bzip2 tar cmake meson ninja \
      nasm pkgconf python3 perl linux-headers file binutils coreutils font-dejavu \
      && bash scripts/build.sh --target $TARGET"
fi
if [[ $TARGET == linux-* ]] && [ "$TARGET" != "linux-$(uname -m)" ]; then
  echo "container arch $(uname -m) does not match $TARGET" >&2; exit 1
fi

resolve_versions
B=$ROOT/build/$TARGET
PREFIX=$B/prefix
DIST=$ROOT/dist
rm -rf "$B"; mkdir -p "$B/src" "$PREFIX" "$DIST/sources"
cd "$B/src"

export CFLAGS="-O2 -ffunction-sections -fdata-sections"
export CXXFLAGS="$CFLAGS"
export PKG_CONFIG_LIBDIR=$PREFIX/lib/pkgconfig
unset PKG_CONFIG_PATH

HOST=""; CROSS=""; EXE=""
if [ "$TARGET" = windows-x86_64 ]; then
  HOST=x86_64-w64-mingw32; CROSS=$HOST-; EXE=.exe
  CMAKE_CROSS=(-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_C_COMPILER=${CROSS}gcc -DCMAKE_RC_COMPILER=${CROSS}windres)
  cat > "$B/meson-cross.ini" <<INI
[binaries]
c = '${CROSS}gcc'
cpp = '${CROSS}g++'
ar = '${CROSS}ar'
strip = '${CROSS}strip'
pkg-config = 'pkg-config'
[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
INI
  MESON_CROSS=(--cross-file "$B/meson-cross.ini")
else
  CMAKE_CROSS=(); MESON_CROSS=()
fi

fetch() { # url [fallback-url]; keeps the archive as GPL "corresponding source"
  local f=$DIST/sources/${1##*/}
  if [ ! -s "$f" ]; then
    curl -fL --retry 3 -o "$f.part" "$1" || curl -fL --retry 3 -o "$f.part" "${2:?download failed: $1}"
    mv "$f.part" "$f"
  fi
  tar -xf "$f"
}

echo "== zlib $ZLIB_VERSION"
fetch "https://github.com/madler/zlib/releases/download/v$ZLIB_VERSION/zlib-$ZLIB_VERSION.tar.gz"
( cd "zlib-$ZLIB_VERSION"
  if [ -n "$HOST" ]; then
    make -f win32/Makefile.gcc PREFIX="$CROSS" -j"$JOBS" libz.a
    make -f win32/Makefile.gcc PREFIX="$CROSS" install \
      INCLUDE_PATH="$PREFIX/include" LIBRARY_PATH="$PREFIX/lib" BINARY_PATH="$PREFIX/bin" prefix="$PREFIX"
  else
    ./configure --static --prefix="$PREFIX"; make -j"$JOBS"; make install
  fi )

if [ -z "$HOST" ]; then # Windows uses the built-in Schannel
echo "== mbedTLS $MBEDTLS_VERSION"
fetch "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBEDTLS_VERSION/mbedtls-$MBEDTLS_VERSION.tar.bz2"
( cd "mbedtls-$MBEDTLS_VERSION"
  if [ -z "$HOST" ]; then
    python3 scripts/config.py set MBEDTLS_THREADING_C
    python3 scripts/config.py set MBEDTLS_THREADING_PTHREAD
  fi
  cmake -S . -B out -G Ninja "${CMAKE_CROSS[@]}" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_INSTALL_LIBDIR=lib -DENABLE_TESTING=OFF \
    -DENABLE_PROGRAMS=OFF -DMBEDTLS_FATAL_WARNINGS=OFF -DUSE_SHARED_MBEDTLS_LIBRARY=OFF
  cmake --build out -j "$JOBS"; cmake --install out )
fi

echo "== FreeType $FREETYPE_VERSION"
fetch "https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VERSION.tar.xz" \
      "https://downloads.sourceforge.net/project/freetype/freetype2/$FREETYPE_VERSION/freetype-$FREETYPE_VERSION.tar.xz"
( cd "freetype-$FREETYPE_VERSION"
  ./configure --prefix="$PREFIX" --libdir="$PREFIX/lib" ${HOST:+--host=$HOST} \
    --enable-static --disable-shared --with-zlib=yes --with-png=no --with-bzip2=no \
    --with-harfbuzz=no --with-brotli=no
  make -j"$JOBS"; make install )

echo "== HarfBuzz $HARFBUZZ_VERSION"
fetch "https://github.com/harfbuzz/harfbuzz/releases/download/$HARFBUZZ_VERSION/harfbuzz-$HARFBUZZ_VERSION.tar.xz"
( cd "harfbuzz-$HARFBUZZ_VERSION"
  meson setup out "${MESON_CROSS[@]}" --prefix="$PREFIX" --libdir=lib --buildtype=minsize \
    --default-library=static --wrap-mode=nofallback --auto-features=disabled -Dfreetype=enabled
  ninja -C out -j "$JOBS"; ninja -C out install )

echo "== x264 $X264_COMMIT"
git init -q x264
( cd x264
  git fetch -q --depth 1 https://code.videolan.org/videolan/x264.git "$X264_COMMIT"
  git checkout -q FETCH_HEAD
  git archive --prefix=x264/ FETCH_HEAD | gzip -n > "$DIST/sources/x264-$X264_COMMIT.tar.gz"
  ./configure --prefix="$PREFIX" --libdir="$PREFIX/lib" --enable-static --disable-cli \
    --disable-opencl --bit-depth=8 --chroma-format=420 \
    ${HOST:+--host=$HOST --cross-prefix=$CROSS}
  make -j"$JOBS"; make install )

echo "== FFmpeg $FFMPEG_VERSION"
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz"
cd "ffmpeg-$FFMPEG_VERSION"

if [ -n "$HOST" ]; then
  PLATFORM=(--arch=x86_64 --target-os=mingw32 --cross-prefix="$CROSS" --enable-w32threads
            --enable-indev=dshow,lavfi --enable-schannel)
  LIBS="-lstdc++ -lws2_32 -lcrypt32 -lsecur32 -lbcrypt -lole32 -loleaut32 -lstrmiids -luuid"
else
  PLATFORM=(--enable-pthreads --enable-indev=v4l2,lavfi --enable-mbedtls)
  LIBS="-lstdc++ -lm -lpthread"
fi

# --disable-autodetect also disables threading, so it is re-enabled above.
# --enable-nonfree is deliberately absent: it would make the binary undistributable.
# testsrc2 and wrapped_avframe are required for lavfi video input and the smoke test.
./configure \
  --pkg-config=pkg-config --pkg-config-flags=--static \
  --extra-cflags="-I$PREFIX/include -ffunction-sections -fdata-sections" \
  --extra-ldflags="-L$PREFIX/lib -static -Wl,--gc-sections" \
  --extra-libs="$LIBS" \
  --disable-everything --disable-autodetect --enable-static --disable-shared --enable-small \
  --disable-doc --disable-debug --disable-ffplay --disable-ffprobe \
  --enable-gpl --enable-version3 \
  --enable-libx264 --enable-libfreetype --enable-libharfbuzz \
  --enable-encoder=libx264,aac,rawvideo,mjpeg,wrapped_avframe \
  --enable-decoder=mjpeg,rawvideo,pcm_u8,pcm_s16le,aac,wrapped_avframe \
  --enable-parser=mjpeg,h264,aac \
  --enable-demuxer=mjpeg,rawvideo \
  --enable-muxer=flv,mp4,null \
  --enable-protocol=file,pipe,tcp,udp,rtmp,rtmps,tls \
  --enable-filter=scale,pad,setsar,format,fps,drawtext,anullsrc,null,aformat,aresample,testsrc2 \
  "${PLATFORM[@]}" \
  || { tail -n 60 ffbuild/config.log; exit 1; }

# ---------- verification gate ----------
# Component flags live in config_components.h (not ffbuild/config.h).
if [ -n "$HOST" ]; then NEED="DSHOW_INDEV SCHANNEL"; else NEED="V4L2_INDEV MBEDTLS"; fi
for f in DRAWTEXT_FILTER LIBX264_ENCODER AAC_ENCODER RTMPS_PROTOCOL ANULLSRC_FILTER TESTSRC2_FILTER \
         LAVFI_INDEV FLV_MUXER MP4_MUXER TCP_PROTOCOL PIPE_PROTOCOL $NEED; do
  grep -qx "#define CONFIG_$f 1" config.h config_components.h 2>/dev/null \
    || { echo "GATE FAILED: CONFIG_$f" >&2; exit 1; }
done
grep -qx '#define CONFIG_NONFREE 0' config.h || { echo "GATE FAILED: nonfree" >&2; exit 1; }

make -j"$JOBS"
OUT=$DIST/fpgstream-$TARGET$EXE
cp "ffmpeg$EXE" "$OUT"
"${CROSS}strip" --strip-all "$OUT"

if [ -n "$HOST" ]; then
  dlls=$("${CROSS}objdump" -p "$OUT" | awk '/DLL Name/ {print $3}')
  echo "$dlls"
  if echo "$dlls" | grep -qiE '^(lib|zlib)'; then echo "GATE FAILED: non-system DLL" >&2; exit 1; fi
else
  file "$OUT"
  if readelf -l "$OUT" | grep -q INTERP; then echo "GATE FAILED: dynamic loader" >&2; exit 1; fi
  if readelf -d "$OUT" 2>/dev/null | grep -q NEEDED; then echo "GATE FAILED: shared libs" >&2; exit 1; fi
  if readelf -S "$OUT" | grep -q '\.symtab'; then echo "GATE FAILED: not stripped" >&2; exit 1; fi
  bash "$ROOT/scripts/smoke.sh" "$OUT" /usr/share/fonts/dejavu/DejaVuSans.ttf
fi

print_versions > "$DIST/versions-$TARGET.env"
( cd "$DIST" && sha256sum "fpgstream-$TARGET$EXE" > "fpgstream-$TARGET$EXE.sha256" )
[ -z "${HOST_OWNER:-}" ] || chown -R "$HOST_OWNER" "$ROOT/build" "$DIST"
ls -l "$OUT"
