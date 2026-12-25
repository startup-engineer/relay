//! Render-only monitor for notes played during an arrangement overdub. Input
//! is already timestamped on the take's unwrapped clock. No clip publication
//! or feedback through the input router, and no scan of earlier passes.
use relay_engine::midi_take::MAX_NOTES;
use std::cmp::Reverse;
use std::collections::BinaryHeap;
use std::ffi::c_void;

const MAX_HELD: usize = 512;
const MAX_EDGES_PER_BLOCK: u32 = 1024;

#[derive(Clone, Copy, Default)]
struct Press {
    time: u64,
    source: u16, // CoreMIDI slot and channel
    key: u8,
    velocity: u8,
    sustained: bool,
}

// There is exactly one pending edge per completed note. A release goes
// before a new attack at the same frame. Newest equal-time attack wins.
#[derive(Clone, Copy, Default, Eq, PartialEq, Ord, PartialOrd)]
struct Edge {
    time: u64,
    attack: bool,
    key: u8,
    serial: u32,
    velocity: u8,
    duration: u64,
}

pub struct Replay {
    period: u64,
    held: Vec<Press>,
    pedals: [bool; 64 * 16],
    events: BinaryHeap<Reverse<Edge>>,
    serial: u32,
    active: [u32; 128],
    budget: u32,
}

impl Replay {
    fn new(period: u64) -> Self {
        // Allocate and touch storage only on the control thread.
        let mut held = vec![Press::default(); MAX_HELD];
        held.clear();
        let mut events = vec![Reverse(Edge::default()); MAX_NOTES];
        events.clear();
        Self {
            period,
            held,
            pedals: [false; 64 * 16],
            events: BinaryHeap::from(events),
            serial: 0,
            active: [0; 128],
            budget: 0,
        }
    }

    fn close(&mut self, press: Press, end: u64) -> bool {
        if self.events.len() >= MAX_NOTES {
            return false;
        }
        // A key held through a complete loop is still heard via live input.
        // Start monitoring on its next onset, never by revisiting missed laps.
        let elapsed = end.saturating_sub(press.time);
        let time = press.time + elapsed.max(1).div_ceil(self.period) * self.period;
        self.serial += 1;
        self.events.push(Reverse(Edge {
            time,
            attack: true,
            key: press.key,
            serial: self.serial,
            velocity: press.velocity,
            duration: elapsed.clamp(1, self.period),
        }));
        true
    }

    fn release(&mut self, time: u64, close: impl Fn(&Press) -> bool) -> bool {
        let mut keep = 0;
        for i in 0..self.held.len() {
            let press = self.held[i];
            if close(&press) {
                if !self.close(press, time) {
                    return false;
                }
            } else {
                self.held[keep] = press;
                keep += 1;
            }
        }
        self.held.truncate(keep);
        true
    }

    fn input(&mut self, time: u64, slot: u8, word: u32) -> bool {
        let status = (word >> 16) as u8;
        let source = u16::from(slot) * 16 + u16::from(status & 15);
        let key = (word >> 8) as u8 & 127;
        let velocity = word as u8 & 127;
        let pedal = &mut self.pedals[source as usize];
        match status >> 4 {
            9 if velocity != 0 => {
                if self.held.len() == MAX_HELD {
                    return false;
                }
                self.held.push(Press {
                    time,
                    source,
                    key,
                    velocity,
                    sustained: false,
                });
            }
            8 | 9 => {
                if let Some(i) = self
                    .held
                    .iter()
                    .position(|p| !p.sustained && p.source == source && p.key == key)
                {
                    if *pedal {
                        self.held[i].sustained = true;
                    } else {
                        let press = self.held.remove(i);
                        return self.close(press, time);
                    }
                }
            }
            11 if matches!(key, 64 | 120 | 121 | 123) => {
                *pedal = key == 64 && velocity >= 64;
                if !*pedal {
                    return self.release(time, |p| {
                        p.source == source && (p.sustained || matches!(key, 120 | 123))
                    });
                }
            }
            _ => {}
        }
        true
    }

    fn until(&mut self, end: u64, mut send: impl FnMut(u64, u8, u8)) -> bool {
        while let Some(&Reverse(mut edge)) = self.events.peek() {
            if edge.time >= end {
                break;
            }
            if self.budget == 0 {
                return false;
            }
            self.budget -= 1;
            self.events.pop();
            let gate = &mut self.active[edge.key as usize];
            if edge.attack {
                // A later pass can overwrite the same pitch on this exact frame.
                if self
                    .events
                    .peek()
                    .is_some_and(|Reverse(e)| e.attack && e.time == edge.time && e.key == edge.key)
                {
                    continue;
                }
                if *gate != 0 {
                    send(edge.time, edge.key, 0);
                }
                *gate = edge.serial;
                send(edge.time, edge.key, edge.velocity);
                edge.time += edge.duration;
            } else {
                if *gate == edge.serial {
                    *gate = 0;
                    send(edge.time, edge.key, 0);
                }
                edge.time += self.period - edge.duration;
            }
            edge.attack = !edge.attack;
            self.events.push(Reverse(edge));
        }
        true
    }
}

#[no_mangle]
pub extern "C" fn relay_replay_create(period: u64) -> *mut Replay {
    if period == 0 || period > u64::MAX / 4 {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(Replay::new(period)))
}

/// # Safety
/// Return each owned handle once after retirement from the render thread.
#[no_mangle]
pub unsafe extern "C" fn relay_replay_destroy(ptr: *mut Replay) {
    drop(unsafe { Box::from_raw(ptr) });
}

#[no_mangle]
pub extern "C" fn relay_replay_begin(state: &mut Replay) {
    state.budget = MAX_EDGES_PER_BLOCK;
}

#[no_mangle]
pub extern "C" fn relay_replay_input(state: &mut Replay, time: u64, slot: u32, word: u32) -> bool {
    slot < 64 && state.input(time, slot as u8, word)
}

#[no_mangle]
pub extern "C" fn relay_replay_disconnect(state: &mut Replay, time: u64, mask: u64) -> bool {
    let mut slots = mask;
    while slots != 0 {
        let i = slots.trailing_zeros() as usize * 16;
        state.pedals[i..i + 16].fill(false);
        slots &= slots - 1;
    }
    if mask == u64::MAX {
        state.active.fill(0);
    }
    state.release(time, |p| mask & (1 << (p.source >> 4)) != 0)
}

#[no_mangle]
pub extern "C" fn relay_replay_until(
    state: &mut Replay,
    start: u64,
    exclusive: u32,
    ctx: *mut c_void,
    send: extern "C" fn(*mut c_void, u8, u8, u32),
) -> bool {
    state.until(start + u64::from(exclusive), |frame, key, vel| {
        send(ctx, key, vel, frame.saturating_sub(start) as u32);
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn drain(state: &mut Replay, end: u64) -> Vec<(u64, u8, u8)> {
        let mut edges = Vec::new();
        relay_replay_begin(state);
        assert!(state.until(end, |t, k, v| edges.push((t, k, v))));
        edges
    }

    #[test]
    fn repeats_at_exact_offsets_across_boundaries() {
        let mut r = Replay::new(100);
        assert!(r.input(98, 0, 0x903064));
        assert!(r.input(106, 0, 0x803000));
        assert!(drain(&mut r, 198).is_empty());
        assert_eq!(
            drain(&mut r, 307),
            [(198, 48, 100), (206, 48, 0), (298, 48, 100), (306, 48, 0)]
        );
    }

    #[test]
    fn retrigger_and_coincident_attacks_do_not_release_the_new_gate() {
        let mut r = Replay::new(100);
        for (time, word) in [
            (10, 0x903064),
            (15, 0x903068),
            (20, 0x803000),
            (30, 0x903000),
        ] {
            assert!(r.input(time, 0, word));
        }
        assert_eq!(drain(&mut r, 111), [(110, 48, 100)]);
        assert!(r.input(115, 0, 0x903071));
        assert!(r.input(140, 0, 0x803000));
        assert_eq!(
            drain(&mut r, 241),
            [
                (115, 48, 0),
                (115, 48, 104),
                (130, 48, 0),
                (210, 48, 100),
                (215, 48, 0),
                (215, 48, 113),
                (240, 48, 0)
            ]
        );
    }

    #[test]
    fn held_across_whole_laps_resumes_on_exact_release_boundary() {
        let mut r = Replay::new(100);
        assert!(r.input(4, 0, 0x903070));
        assert!(drain(&mut r, 204).is_empty());
        assert!(r.input(204, 0, 0x803000));
        assert_eq!(
            drain(&mut r, 305),
            [(204, 48, 112), (304, 48, 0), (304, 48, 112)]
        );
    }

    #[test]
    fn disconnect_and_sustain_are_source_scoped() {
        let mut r = Replay::new(100);
        assert!(r.input(1, 5, 0xb0407f));
        assert!(r.input(2, 5, 0x903064));
        assert!(r.input(3, 6, 0x903164));
        assert!(r.input(4, 5, 0x803000));
        assert!(relay_replay_disconnect(&mut r, 5, 1 << 6));
        assert!(r.input(8, 5, 0xb04000));
        assert_eq!(
            drain(&mut r, 110),
            [(102, 48, 100), (103, 49, 100), (105, 49, 0), (108, 48, 0)]
        );
    }

    #[test]
    fn resource_limits_fail_without_growing() {
        let mut r = Replay::new(2);
        assert!(r.events.capacity() >= MAX_NOTES);
        assert!(r.held.capacity() >= MAX_HELD);
        for _ in 0..MAX_HELD {
            assert!(r.input(0, 0, 0x903064));
        }
        assert!(!r.input(0, 0, 0x903064));
        assert!(relay_replay_disconnect(&mut r, 1, u64::MAX));
        relay_replay_begin(&mut r);
        assert!(!r.until(65536, |_, _, _| {}));
        assert_eq!(r.budget, 0);
    }
}
