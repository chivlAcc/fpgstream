#!/usr/bin/env bash
# usage: build-app.sh linux-x86_64|linux-aarch64|windows-x86_64   (run after build.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
T=$1; EXE=""; EMBED=ffmpeg_bin; EXTRA=()
case $T in
  linux-x86_64) TRIPLE=x86_64-unknown-linux-musl ;;
  linux-aarch64) TRIPLE=aarch64-unknown-linux-musl ;;
  windows-x86_64) TRIPLE=x86_64-pc-windows-gnu; EXE=.exe; EMBED=ffmpeg.exe
                  EXTRA=(-C linker=x86_64-w64-mingw32-gcc) ;;
  *) echo "unknown target: $T" >&2; exit 1 ;;
esac
cp "dist/fpgstream-$T$EXE" "app/$EMBED"
rustup target add "$TRIPLE"
rustc --edition 2021 --target "$TRIPLE" -C opt-level=s -C lto=fat -C codegen-units=1 -C strip=symbols \
  -C target-feature=+crt-static "${EXTRA[@]}" --cfg embed_ffmpeg app/main.rs -o "dist/youstream-$T$EXE"
[[ $T != linux-* ]] || "dist/youstream-$T" --help >/dev/null
(cd dist && sha256sum "youstream-$T$EXE" > "youstream-$T$EXE.sha256")
