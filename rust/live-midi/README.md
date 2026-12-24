# Live MIDI

With RELAY_RUST, Scheduler.h uses this crate to place timestamped events in audio blocks. MidiRouter retains note and pedal ownership. The native scheduler remains the fallback in other builds.

Construct before callbacks start and destroy only after all callbacks stop. Concurrent producers try once to claim the ring. A collision or a full queue requests native panic recovery. The single audio consumer drains one snapshot per block and maintains a timestamp heap. Both share a 2048-event budget. The returned delivery batch is borrowed until the next consumer operation. Do not reenter dispatch or discard during delivery.

Run `cargo test --offline --locked` here and repeat with `--release`. The host MIDI and concurrency tests also exercise the bridge. These checks use synthetic events and do not verify hardware or plug-ins.
