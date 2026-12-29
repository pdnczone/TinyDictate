#!/usr/bin/env bash
set -euo pipefail

BASE="$(cd "$(dirname "$0")/.." && pwd)"
APP="$BASE/build/TinyDictate.app"
DIST="$BASE/dist"
OUT="$DIST/TinyDictate-macOS-AppleSilicon.dmg"

mkdir -p "$DIST"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/tinydictate-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP" "$STAGE/TinyDictate.app"
cp "$BASE/LICENSE" "$BASE/NOTICE" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

cat << 'TXT' > "$STAGE/Install Guide (راهنمای نصب).txt"
TinyDictate 2.0 — Offline Persian & English Voice Dictation for Apple Silicon Mac
Powered by Telegram TinyASR + Rust Backend (100% On-Device, Zero Cloud)

=== راهنمای نصب (فارسی) ===
1. آیکون TinyDictate.app را بکشید و داخل پوشه Applications رها کنید.
2. برنامه را از Applications باز کنید (آیکون میکروفون بالای صفحه کنار ساعت می‌آید).
   * اگر macOS بار اول پیام امنیتی (Apple could not verify...) نشان داد:
     روی Done بزنید، سپس بروید به:
     System Settings -> Privacy & Security -> پایین صفحه روی Open Anyway بزنید.
3. دسترسی Microphone و Accessibility را تایید کنید.
4. کلید میانبر (پیش‌فرض Left Control، قابل تغییر به Right Option / Fn و...) را هر جایی نگه دارید، صحبت کنید و رها کنید — متن به‌صورت خودکار تایپ می‌شود!

=== Install Guide (English) ===
1. Drag TinyDictate.app into the Applications folder.
2. Launch TinyDictate from Applications (look for the microphone icon in the top menu bar).
   * If macOS shows a Gatekeeper warning on first launch (unsigned local build):
     Click Done, open System Settings -> Privacy & Security -> click Open Anyway
3. Grant Microphone and Accessibility permissions when prompted.
4. Hold your hotkey anywhere on macOS, speak in Persian or English, and release to auto-paste!

Requirements: Apple Silicon Mac (M1/M2/M3/M4/M5), macOS 13+.
All speech models (~78 MB) are bundled inside the app — no internet or extra downloads required.
TXT

rm -f "$OUT"
hdiutil create \
  -volname "TinyDictate 2.0" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$OUT"

ls -lh "$OUT"
