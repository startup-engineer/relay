# Relay engine in Rust

This independent library implements Relay's 960 PPQ beat clock, transport requests, callback advancement, presentation-time interpolation, clip validation and per-track scheduling. The desktop app still runs the existing engine. There is no plug-in host, audio device, MIDI input or project migration here.

Create the controller and render cursor together during setup. Move the cursor to the render thread and keep the controller on the control thread. A stop followed by play before the next callback still rewinds. Each callback publishes presentation timing with atomic stores. Only the reader retries. Keep both endpoints alive until output has stopped so final deallocation occurs off the callback.

Compile clips on the control thread. Each clip stores up to 256 notes in a fixed array of sorted events. Create a publisher and a player with `clip_channel` before starting output. Move the player to the render thread and publish compiled clips from the control thread. Each callback begins a schedule and drains it up to successive exclusive offsets to interleave live input. The handoff uses three preallocated slots and an atomic index exchange. Each endpoint owns one slot. Rapid edits replace the pending slot until the player claims it at block start. An unchanged callback performs one atomic check. An updated callback also swaps indices once and copies up to 512 packed events. There are no callback locks, retries or allocations. The event sink must also be safe for real-time use.

## Verification

Run `cargo test --offline` and `cargo test --offline --release` here with stable Rust and a C++17 compiler. No external crates are required. For the optional project-local toolchain, run the following in this directory first.

```sh
export CARGO_HOME="$PWD/.toolchain/cargo" RUSTUP_HOME="$PWD/.toolchain/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
```

The integration test compiles the shipping C++ headers in isolation. It compares 1,024 successive callbacks and 288 tick boundary observations across four sample rates and four tempos. It also compares 72 scheduled events using the fixture in `tests/clip.cpp`. Additional cases cover pause, panic, rewind, disabled and replaced clips, invalid input, capacity, exact callback boundaries and same-tempo edits. The publication tests exercise 20,000 concurrent reads and writes, writer preemption, skipped edits and release ordering. They cannot prove all possible thread interleavings.

Run `cargo run --offline --release --example publication_cost` to time the start of 10,000 callbacks with and without full-capacity updates. This measures the reader and initial scheduling only. It excludes publication on the control thread, thread contention, device I/O, plug-in work and event dispatch.

Next, measure multiple tracks under concurrent edit load before host integration. Preserve a separate plug-in isolation plan because native plug-ins can terminate their process.
