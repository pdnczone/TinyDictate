#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export CARGO_NET_OFFLINE=true
cargo build --release
args=(-target "$(uname -m)"-apple-macosx13.0 -import-objc-header include/tinydictate_core.h)
swiftc -typecheck -warnings-as-errors "${args[@]}" ../macos/Core/Models.swift TinyASREngine.swift
echo 'Swift typecheck passed'
swiftc "${args[@]}" ../macos/Core/Models.swift TinyASREngine.swift tests/AdapterSmoke.swift target/release/libtinydictate_core.a -o target/adapter-smoke
target/adapter-smoke
cargo test --release
