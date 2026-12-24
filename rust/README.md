# Relay engine in Rust

This independent library implements Relay's 960 PPQ beat clock, transport requests, callback advancement and presentation-time interpolation. The desktop app still runs the existing engine. There is no plug-in host, audio device, MIDI input or project migration here.

Create the controller and render cursor together during setup. Move the cursor to the render thread and keep the controller on the control thread. A stop followed by play before the next callback still rewinds. Each callback publishes presentation timing with atomic stores. Only the reader retries. Keep both endpoints alive until output has stopped so final deallocation occurs off the callback.

## Verification

Run `cargo test --offline` and `cargo test --offline --release` here with stable Rust and a C++17 compiler. No external crates are required. For the optional project-local toolchain, run the following in this directory first.

```sh
export CARGO_HOME="$PWD/.toolchain/cargo" RUSTUP_HOME="$PWD/.toolchain/rustup"
export PATH="$CARGO_HOME/bin:$PATH"
```

The integration test compiles the shipping C++ headers in isolation. It compares 1,024 successive callbacks and 288 tick boundary observations across four sample rates and four tempos. It also checks invalid inputs and same-tempo edits. These tests do not measure real-time performance, device latency, concurrency under load or third-party plug-in safety.

Next, port clip validation and scheduling behind the same offline comparison approach. Check boundary releases, replacement and pause before considering a host integration. Preserve a separate plug-in isolation plan because native plug-ins can terminate their process.
