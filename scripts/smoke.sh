#!/usr/bin/env bash
# usage: smoke.sh <binary> <fontfile, already escaped for a filtergraph>
set -euo pipefail
BIN=$1
FONT=$2
filters=$("$BIN" -hide_banner -filters)
for f in drawtext anullsrc; do
  grep -qw "$f" <<<"$filters" || { echo "missing filter: $f" >&2; exit 1; }
done
text="drawtext=fontfile='$FONT':fontcolor=white:fontsize=32"
"$BIN" -nostdin -hide_banner -xerror \
  -f lavfi -i "testsrc2=size=1280x720:rate=30" \
  -f lavfi -i "anullsrc=r=44100:cl=stereo,aformat=sample_fmts=s16" \
  -t 2 -vf "$text:text='%{localtime\\:%H\\\\\\:%M\\\\\\:%S}':x=20:y=20,$text:expansion=none:text='fpgstream 100%':x=w-tw-20:y=h-th-20,format=yuv420p" \
  -c:v libx264 -preset veryfast -c:a aac -f null -
echo "smoke test passed"
