#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
base=https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239
mkdir -p models
work=$(mktemp -d models/.fetch.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
hash() { shasum -a 256 "$1" | cut -d' ' -f1; }
while read -r digest file; do
  if [[ -f "$file" && "$(hash "$file")" == "$digest" ]]; then continue; fi
  echo "Downloading $file"
  curl -fsSL --retry 4 "$base/$file.gz" -o "$work/data.gz" </dev/null
  gzip -dc "$work/data.gz" > "$work/data"
  [[ "$(hash "$work/data")" == "$digest" ]] || { echo "Checksum mismatch for $file" >&2; exit 1; }
  mv "$work/data" "$file"
done < scripts/models.sha256
shasum -a 256 -c scripts/models.sha256
