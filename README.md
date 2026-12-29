<div align="center">

# TinyDictate

**Offline Persian and English dictation for Windows and macOS**

Hold a shortcut, speak, and release to insert text at the cursor. Recognition runs on your CPU with Telegram TinyASR and Rust.

[![CI](https://github.com/pdnczone/TinyDictate/actions/workflows/ci.yml/badge.svg)](https://github.com/pdnczone/TinyDictate/actions/workflows/ci.yml)
[![Release](https://github.com/pdnczone/TinyDictate/actions/workflows/release.yml/badge.svg)](https://github.com/pdnczone/TinyDictate/actions/workflows/release.yml)
[![Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)

[Download for Windows x64](https://github.com/pdnczone/TinyDictate/releases/latest/download/TinyDictate-Windows-x64.zip) · [Download for Apple Silicon](https://github.com/pdnczone/TinyDictate/releases/latest/download/TinyDictate-macOS-AppleSilicon.dmg) · [راهنمای فارسی](#fa)

<img src="assets/hud-preview.png" width="410" alt="macOS widget showing an audio ribbon, Persian and English previews, transcription and completion">

*The macOS widget during dictation. Windows uses a native layered window.*

</div>

## Install

Both [release packages](https://github.com/pdnczone/TinyDictate/releases/latest) include all five model files (about 78 MiB). No account, Python, GPU, or network connection is required to dictate. Compare the package hash with the release's **SHA256SUMS** before opening.

| Platform | Setup | Default shortcut |
| --- | --- | --- |
| Windows 10/11 x64 | Extract **the entire ZIP**. Keep the `models` folder next to `TinyDictate.exe`. Run the executable and click the microphone in the notification area to open Settings. | Right Alt |
| macOS 13+ on Apple Silicon | Open the DMG, drag TinyDictate into Applications, then launch it from there. Grant Microphone and Accessibility access. | Left Control |

The Windows executable is unsigned. The macOS app has an ad-hoc signature and is not notarized. Your OS may display a warning. Only open a build you trust. On macOS, review the app under **System Settings → Privacy & Security**. On Windows, enable microphone access for desktop apps.

## Dictate

1. Place the cursor in an editable field. Choose **Persian**, **English**, or **Auto** from the tray or menu bar. Auto selects one language per recording.
2. Hold your shortcut until the widget appears. Speak, then release to finish. In **Hybrid** mode you can also double-tap, speak hands-free, then tap once to finish. **Esc** discards the recording.
3. Choose automatic paste with clipboard restoration, paste and keep, or copy only. If the destination blocks simulated input, use copy only and paste manually.

Windows supports either Ctrl or Alt key, Right Windows, or F20. You can also bind middle click or either side button. The bound mouse button is reserved for dictation. Choose a different key if Right Alt acts as AltGr on your layout. On Mac choose either Control or Option key, Fn, or Right Command.

### Make it yours

- **Dictionary** · Use the term and replacement fields on macOS. On Windows, enter one rule per line, such as `تیتریکود -> T3 Code` or `گیت‌هاب -> GitHub`. A phrase by itself biases recognition. Persian cleanup normalizes Arabic ی and ک variants and punctuation spacing.
- **Audio** · Pick an input, check its level, and set separate start and stop cues. Soft Chime and Soft Tap are synthesized locally.
- **Floating widget** · Place it at the top, bottom, near the pointer, or hide it. Its ribbons follow twelve frequency bands. The live preview can change during the final full-context pass.
- **Performance** · Use beam 4 for accuracy or beam 1 for speed. Adjust the thread count to suit your CPU. One recognizer is loaded on demand and released after 90 seconds of inactivity. The Windows UI blocks on messages and stops its animation timer when hidden.

### Privacy and storage

Audio is processed in memory. The app does not upload recordings or transcripts. Clipboard managers and OS clipboard sync can retain pasted text. Windows restores plain Unicode text only, skips restoration if the clipboard changes, and refuses to replace a non-text clipboard in restore mode. Rich formatting is not preserved. Windows recordings finalize automatically at 30 minutes.

| Platform | Local data | History |
| --- | --- | --- |
| Windows | `%APPDATA%\TinyDictate` | Off by default. Up to 100 entries if enabled. |
| macOS | `~/Library/Application Support/TinyDictate` | On by default. Up to 200 entries. Paste diagnostics include the destination app name. |

History is plain text in `history.json`. Use **Clear history** to remove previous entries. On Windows the app looks for a complete model set beside the executable first, then in `%APPDATA%\TinyDictate\models`.

## Build from source

Clone this repository and use current stable Rust. The download scripts fetch the compressed models from a pinned [TelegramMessenger/TinyASR revision](https://huggingface.co/TelegramMessenger/TinyASR/tree/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models), decompress them and check the SHA-256 of every file. Models are excluded from Git.

**Windows** · Install Visual Studio Build Tools with Desktop development with C++, the Windows SDK, and the x64 MSVC Rust toolchain. From PowerShell at the repository root, run

```powershell
.\scripts\download-models.ps1
cd windows
cargo test --locked
cargo build --release --locked
Copy-Item -Recurse -Force ..\models target\release\
.\target\release\TinyDictate.exe
```

**Apple Silicon** · Install Xcode Command Line Tools. The build writes to `build/` and the disk image to `dist/`.

```bash
./scripts/download-models.sh
./backend/verify.sh
./macos/build.sh --staging
./macos/package_dmg.sh
```

**Core** · After downloading the models, run `cd backend && cargo test --release --locked` on macOS, Windows, or Linux. See the [engine API and tests](backend/README.md). The [Windows app](windows/src) uses Win32, GDI, and WASAPI through CPAL. The [Mac app](macos) uses AppKit and SwiftUI through a Swift adapter to the same Rust engine.

### Benchmark

One local run on Apple M1 with a 7.48-second synthetic English clip, Auto mode, four threads, beam 4, and native CPU optimizations. The engine benchmark measured a **202 ms** cold model load, **123 ms** warm final decode (about **61×** real time), and **63.7 MiB** process RSS just after decode. RSS was **8.7 MiB** after the benchmark's shortened idle timeout. These are single-run core measurements. Microphone, UI and paste time are excluded. Windows performance has not been measured.

To reproduce with your own speech, install ffmpeg and run `cd backend && ./benchmark.sh /path/to/speech.wav auto` on Apple Silicon.

<a id="fa"></a>
<div dir="rtl">

## راهنمای فارسی

تاینی‌دیکتیت صدای فارسی و انگلیسی را روی کامپیوتر خودتان به متن تبدیل می‌کند. هر پنج مدل داخل بستهٔ انتشار هستند. برای دیکته به اینترنت، حساب کاربری یا کارت گرافیک جداگانه نیازی ندارید.

### نصب و شروع

- **ویندوز ۱۰ و ۱۱، نسخهٔ ۶۴ بیتی** · [فایل ZIP](https://github.com/pdnczone/TinyDictate/releases/latest/download/TinyDictate-Windows-x64.zip) را کامل از حالت فشرده خارج کنید. پوشهٔ مدل‌ها باید کنار فایل اجرایی بماند. برنامه را اجرا کنید و از آیکون میکروفون کنار ساعت به تنظیمات بروید. دسترسی میکروفون برای برنامه‌های دسکتاپ باید فعال باشد.
- **مک با تراشهٔ اپل و macOS 13 یا جدیدتر** · [فایل DMG](https://github.com/pdnczone/TinyDictate/releases/latest/download/TinyDictate-macOS-AppleSilicon.dmg) را باز کنید. برنامه را به پوشهٔ Applications بکشید و از همان‌جا اجرا کنید. دسترسی‌های Microphone و Accessibility را فعال کنید.
- نسخهٔ ویندوز امضای ناشر ندارد و نسخهٔ مک با امضای محلی ارائه شده است. پیش از اجرا، هش بسته را با فایل SHA256SUMS در [صفحهٔ انتشار](https://github.com/pdnczone/TinyDictate/releases/latest) مقایسه کنید.

### میان‌بر و تنظیمات

۱. مکان‌نما را در کادر متن بگذارید. در ویندوز **Alt راست** و در مک **Control چپ** را نگه دارید. وقتی نوار شناور ظاهر شد، صحبت کنید و کلید را رها کنید تا متن وارد شود.

۲. در حالت ترکیبی، دو بار سریع کلید را بزنید تا بدون نگه‌داشتن آن صحبت کنید. با یک ضربهٔ دیگر ضبط تمام می‌شود. برای لغو، Esc را بزنید. در ویندوز می‌توانید دکمهٔ وسط یا یکی از کلیدهای کناری ماوس را هم انتخاب کنید. دکمهٔ انتخاب‌شده دیگر برای عقب و جلو رفتن در مرورگر به کار نمی‌رود.

۳. بین فارسی، انگلیسی و تشخیص خودکار انتخاب کنید. حالت خودکار برای هر ضبط یک زبان برمی‌گزیند. در واژه‌نامه می‌توانید تعیین کنید که مثلاً «تیتریکود» به «T3 Code» تبدیل شود. برای سرعت بیشتر، اندازهٔ جست‌وجو را از ۴ به ۱ تغییر دهید.

۴. تاریخچهٔ متنی در ویندوز پیش‌فرض خاموش و در مک روشن است. متن‌ها محلی و بدون رمزگذاری ذخیره می‌شوند. در ویندوز فقط متن سادهٔ کلیپ‌بورد بازیابی می‌شود. اگر برنامهٔ مقصد اجازهٔ چسباندن خودکار نمی‌دهد، گزینهٔ «فقط کپی» را انتخاب کنید.

در یک آزمایش روی مک M1، تبدیل نهایی نمونهٔ انگلیسی ۷٫۴۸ ثانیه‌ای پس از بارگذاری مدل حدود ۱۲۳ میلی‌ثانیه طول کشید. عملکرد ویندوز هنوز اندازه‌گیری نشده است. برای ساخت از سورس، دستورهای بخش Build from source را اجرا کنید.

</div>

## Credits and license

TinyDictate is distributed under [Apache 2.0](LICENSE). Recognition uses [Telegram TinyASR](https://github.com/dkaraush/tinyasr) and [Telegram's model files](https://huggingface.co/TelegramMessenger/TinyASR), licensed under Apache 2.0. The [vendored source](third_party/tinyasr) excludes weights and web assets. [Silero VAD](https://github.com/snakers4/silero-vad) is MIT licensed. See [NOTICE](NOTICE) for attribution and local changes.
