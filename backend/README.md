# TinyDictate Core

The Rust API exposes a worker handle, configuration, commands and typed responses. Send commands from a background thread. One handle owns one active stream.

```rust
use tinydictate_core::{Command, Config, Mode, Reply, TdEngine};

fn transcribe(pcm_16k_mono: Vec<f32>) -> Result<String, String> {
    let engine = TdEngine::new("../models".into(), Config::new(4, 4, 90))
        .ok_or("Worker unavailable")?;
    engine.check()?;
    match engine.call(Command::Decode(Mode::Fa, pcm_16k_mono, 4, String::new(), true))? {
        Reply::Text(text, _, _) => Ok(text),
        _ => Err("Expected a transcript".into()),
    }
}
```

For live previews, send `Start`, then `Push` with 16 kHz mono float samples. Finish or cancel with `End`. Final decoding uses the complete recording separately. Auto buffers the first 1.5 seconds of the preview and detects the language again during final decoding. Dictionary entries are newline-separated phrases with an optional tab and replacement text.

The [C header](include/tinydictate_core.h) and [Swift adapter](TinyASREngine.swift) use the same worker. Keep the engine alive throughout each call and release returned strings with `td_string_free`. Apple Silicon maps large tensor allocations directly. Other platforms use the standard allocator.

Run the model download script from the repository root first. From this directory use `cargo test --release` for the engine tests, or `./verify.sh` on Apple Silicon to include the linked Swift smoke test. The macOS benchmark uses ffmpeg and a two-second idle timeout. Run `./benchmark.sh /path/to/recording.wav auto` with speech long enough for a partial result. Memory numbers are process snapshots, not peak usage.
