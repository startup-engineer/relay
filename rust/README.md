# Relay engine in Rust

This independent library implements Relay's 960 PPQ beat clock, transport requests, callback advancement presentation-time interpolation, clip validation and per-track scheduling. The desktop app still runs the existing engine. There is no plug-in host, audio device, MIDI input or project migration here.

Create the controller and render cursor together during setup. Move the cursor to the render thread and keep the controller on the control thread. A stop followed by play before the next callback still rewinds. Each callback publishes presentation timing with atomic stores. Only the reader retries. Keep both endpoints alive until output has stopped so final deallocation occurs off the callback.

Compile clips on the control thread. Each clip stores up to 256 notes in a fixed array of sorted events. Apply a replacement between callbacks using exclusive access to the player. Each callback begins a schedule and drains it up to successive exclusive offsets to interleave live input. The scheduler performs no heap allocation or synchronization. The event sink must also be safe for real-time use.

## Verification

Run `cargo test --offline` and `cargo test --offline --release` here with stable Rust and a C++17 compiler. No external crates are required. For the optional project-local toolchain, run the following in this directory first.

```sh
export CARGO_HOME="$PWD/.toolchain/cargo" RUSTUP_HOME="$PWD/.toolchain/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
```

The integration test compiles the shipping C++ headers in isolation. It compares 1,024 successive callbacks and 288 tick boundary observations across four sample rates and four tempos. It also compares 72 scheduled events using the fixture in `tests/clip.cpp`. Additional cases cover pause, panic, rewind, disabled and replaced clips, invalid input, capacity, exact callback boundaries and same-tempo edits. These tests do not measure real-time performance, device latency, concurrency under load or third-party plug-in safety.

Next, design bounded cross-thread publication of validated clips and stress-test it before host integration. Preserve a separate plug-in isolation plan because native plug-ins can terminate their process.
