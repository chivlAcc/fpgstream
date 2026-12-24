# fpgstream

A minimal, statically linked FFmpeg build for 24/7 headless camera streaming: YouTube Live over RTMPS
and fragmented MP4, with libx264 and per-frame text overlays.

Targets: `linux-x86_64`, `linux-aarch64` (64-bit Raspberry Pi 3/4/5), `windows-x86_64`.

## Size

Each release lists the exact size and SHA-256 of every binary. Stock full-featured static FFmpeg builds
are typically far larger, because they include hundreds of codecs, formats and filters.

## Enabled components

| Kind | Components |
|---|---|
| Libraries | libx264 (8-bit 4:2:0), FreeType, HarfBuzz, mbedTLS 3.6 (Linux) / Schannel (Windows), zlib |
| Encoders | libx264, aac, rawvideo, mjpeg, wrapped_avframe |
| Decoders | mjpeg, rawvideo, pcm_s16le, aac, wrapped_avframe |
| Parsers | mjpeg, h264, aac |
| Demuxers | mjpeg, rawvideo |
| Muxers | flv, mp4, null |
| Protocols | file, pipe, tcp, udp, rtmp, rtmps, tls |
| Filters | scale, pad, setsar, format, fps, drawtext, anullsrc, null, aformat, aresample, testsrc2 |
| Inputs | Linux: v4l2, lavfi. Windows: dshow, lavfi |

FFmpeg also selects a few internal filters and bitstream filters that its CLI requires.
There is no HTTP protocol: for HTTP streaming, write fragmented MP4 to `pipe:1` and serve it from your app.

## Usage

`drawtext` has no fontconfig here, so `fontfile=` is required.

```sh
./fpgstream-linux-x86_64 -f v4l2 -input_format mjpeg -video_size 1280x720 -framerate 30 -i /dev/video0 \
  -f lavfi -i "anullsrc=r=44100:cl=stereo,aformat=sample_fmts=s16" \
  -vf "drawtext=fontfile=/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf:text='%{localtime}':x=20:y=20:fontcolor=white,format=yuv420p" \
  -c:v libx264 -preset veryfast -b:v 3000k -maxrate 3000k -bufsize 6000k -g 60 -c:a aac -b:a 128k \
  -tls_verify 1 -ca_file /etc/ssl/certs/ca-certificates.crt \
  -f flv "rtmps://a.rtmps.youtube.com/live2/$STREAM_KEY"
```

FFmpeg 9 verifies certificates by default. The Linux build (mbedTLS) needs `-ca_file`; the Windows build uses Schannel and the system store.
For fragmented MP4 use `-f mp4 -movflags frag_keyframe+empty_moov+default_base_moof pipe:1`.

## youstream

`app/main.rs` is the streamer with fpgstream embedded. Releases ship `youstream-<target>` binaries.
Build it after fpgstream with `bash scripts/build-app.sh <target>` (needs rustup).

- Linux runs fpgstream from memory. Windows extracts it once to `%TEMP%`.
- Disk is otherwise written only when you save a permanent profile.
- Camera exposure, gain and white balance work on Linux only, and need `v4l2-ctl` (package `v4l-utils`).
- Linux needs `ca-certificates`; overlays need a TrueType font.

## Build from source

Linux targets build natively in an Alpine (musl) container and need Docker (aarch64 on an x86 host also needs
QEMU binfmt, and is slow). Windows needs a Debian/Ubuntu host with `gcc-mingw-w64-x86-64 g++-mingw-w64-x86-64
nasm meson ninja-build cmake pkg-config git curl`.

```sh
./scripts/build.sh --target linux-x86_64   # or linux-aarch64, windows-x86_64, all
./scripts/build.sh --print-versions
```

The latest releases are used by default. To reproduce a release, export the versions listed in its notes first.
The toolchain (Alpine tag, Ubuntu packages) is not pinned by digest, so output is not guaranteed bit-identical.

## Embedding in a single-binary app

On Linux, run the embedded binary from memory with `memfd_create`, writing nothing to disk.
The image occupies RAM while it runs.

```rust
// Cargo dependency: libc
use std::{fs::File, io::Write, os::fd::FromRawFd, process::Command};
static FPG: &[u8] = include_bytes!("../fpgstream-linux-x86_64");

fn main() -> std::io::Result<()> {
    let fd = unsafe { libc::memfd_create(c"fpgstream".as_ptr(), libc::MFD_CLOEXEC) };
    if fd < 0 { return Err(std::io::Error::last_os_error()); }
    let mut f = unsafe { File::from_raw_fd(fd) };
    f.write_all(FPG)?;
    Command::new(format!("/proc/self/fd/{fd}")).arg("-version").status()?;
    Ok(())
}
```

- Go: embed with `//go:embed`, create the descriptor with `unix.MemfdCreate`, then `exec.Command("/proc/self/fd/N")`.
- C++: link the bytes in with `ld -r -b binary`, call `memfd_create`, then `fexecve`.
- Windows has no memfd: extract the `.exe` to a private temporary directory and launch it.

## License

GPL-3.0 (see `LICENSE`). The binaries include libx264 (GPL) and mbedTLS. Each release ships
`fpgstream-sources.tar.gz` with the corresponding library and FFmpeg sources. If you distribute these binaries
inside your app, you must meet the GPL's terms for them.
