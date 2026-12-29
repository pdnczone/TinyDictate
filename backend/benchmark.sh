#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
pcm="$(mktemp /tmp/tinydictate-audio.XXXXXXXX)"
trap 'rm -f "$pcm"' EXIT
ffmpeg -v error -y -i "$1" -ac 1 -ar 16000 -f f32le "$pcm"
RUSTFLAGS="-C target-cpu=native" cargo run --offline --release --example bench -- "$pcm" "${2:-fa}"
