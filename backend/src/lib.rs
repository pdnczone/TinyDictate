pub mod audio;
mod engine;
pub mod ffi;
mod text;

#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
mod pages;

/// Safe message-based API. Calls wait for the engine worker, so issue them off the UI thread.
pub use engine::{Command, Config, Mode, Reply, TdEngine};
pub use text::Rules;
