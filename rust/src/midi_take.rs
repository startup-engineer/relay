//! One all-input performance shared by the armed tracks. The audio callback
//! only appends events. Pairing, pedal expansion and clip conversion run after
//! exclusive ownership returns to the control thread.
use crate::{clip::Note, BeatClock, Plan, Window};
use std::collections::{BTreeMap, VecDeque};

pub const MAX_NOTES: usize = 65_536;
pub const MAX_EVENTS: usize = 4 * MAX_NOTES;

#[derive(Clone, Copy)]
struct Event {
    frame: u64,
    slot: u8,
    status: u8, // zero marks retirement of this input slot
    key: u8,
    value: u8,
}

pub struct MidiTake {
    clock: BeatClock,
    bpm: u16,
    window: Window,
    loop_ticks: u64,
    loop_end_tick: u64,
    origin: u64,
    length: u32,
    passes: u32,
    events: Vec<Event>,
    strikes: usize,
    overflow: bool,
    finished: bool,
    notes: Vec<Note>,
    merged: u32,
    trimmed: u32,
}

impl MidiTake {
    pub fn new(rate: f64, bpm: u16, frame: u64) -> Option<Self> {
        let clock = BeatClock::new(rate, bpm)?;
        // Touch the tape here so first use of each page isn't deferred to render.
        let mut events = vec![
            Event {
                frame,
                slot: 0,
                status: 0,
                key: 0,
                value: 0
            };
            MAX_EVENTS
        ];
        events.clear();
        let mut take = Self {
            clock,
            bpm,
            window: Window::default(),
            loop_ticks: 0,
            loop_end_tick: 0,
            origin: 0,
            length: 0,
            passes: 0,
            events,
            strikes: 0,
            overflow: false,
            finished: false,
            notes: Vec::new(),
            merged: 0,
            trimmed: 0,
        };
        take.begin_frame(frame);
        (!take.overflow).then_some(take)
    }

    /// The transport rounds the two absolute loop edges independently. Retain
    /// both representations so each completed lap contributes exactly its
    /// musical length, even when that many ticks span a fractional frame.
    pub fn set_loop(&mut self, start: u32, end: u32) -> bool {
        let window = Window {
            start: self.clock.frame(start.into()),
            end: self.clock.frame(end.into()),
        };
        if self.finished || !self.events.is_empty() || !window.valid() || self.origin >= window.end
        {
            return false;
        }
        self.window = window;
        self.loop_ticks = u64::from(end - start);
        self.loop_end_tick = end.into();
        true
    }

    /// Last pass touched by this callback. Reject discontinuities before
    /// appending any event. The entire callback uses one unrolled origin.
    pub fn block_pass(&self, plan: Plan, unrolled: u64, frames: u32) -> Option<u32> {
        let end = unrolled.checked_add(u64::from(frames))?;
        if self.overflow
            || self.finished
            || !plan.block.running
            || frames == 0
            || plan.block.bpm != self.bpm
            || plan.window != self.window
            || plan.block.start != self.window.map(unrolled)
            || end > self.clock.frame(u64::from(u32::MAX))
        {
            return None;
        }
        u32::try_from(1 + self.lap(end - 1)).ok()
    }

    /// Set the actual origin on the first moving block, before any event.
    pub fn begin_frame(&mut self, frame: u64) {
        self.overflow |= !self.events.is_empty()
            || frame >= self.clock.frame(u64::from(u32::MAX))
            || (self.loop_ticks != 0 && frame >= self.window.end);
        self.origin = frame;
    }

    pub fn start_tick(&self) -> u32 {
        self.tick(self.origin, true) as u32
    }

    pub fn length_ticks(&self) -> u32 {
        self.length
    }

    pub fn passes(&self) -> u32 {
        self.passes
    }

    pub fn count(&self) -> usize {
        if self.finished {
            self.notes.len()
        } else {
            self.strikes
        }
    }

    pub fn overflow(&self) -> bool {
        self.overflow
    }
    pub fn notes(&self) -> &[Note] {
        &self.notes
    }
    pub fn merged(&self) -> u32 {
        self.merged
    }
    pub fn trimmed(&self) -> u32 {
        self.trimmed
    }

    // Invert the absolute arrangement clock once at each edge. Subtracting
    // frames first would change tick rounding when a take starts mid-beat.
    fn nearest(&self, frame: u64) -> u64 {
        let hi = self.clock.lower(frame);
        let lo = hi.saturating_sub(1);
        if frame.abs_diff(self.clock.frame(lo)) < frame.abs_diff(self.clock.frame(hi)) {
            lo
        } else {
            hi
        }
    }

    fn lap(&self, frame: u64) -> u64 {
        if self.loop_ticks == 0 || frame < self.window.end {
            return 0;
        }
        (frame - self.window.start) / (self.window.end - self.window.start)
    }

    fn tick(&self, frame: u64, attack: bool) -> u64 {
        let mut tick = self.nearest(self.window.map(frame));
        if self.loop_ticks != 0 {
            // Don't round a strike in the last half tick into the next pass.
            if attack {
                tick = tick.min(self.loop_end_tick - 1);
            }
            tick += self.lap(frame) * self.loop_ticks;
        }
        tick
    }

    fn append(&mut self, event: Event) {
        if self.finished || self.overflow {
            return;
        }
        let attack = event.status >> 4 == 9 && event.value != 0;
        if self.events.len() == MAX_EVENTS
            || (attack && self.strikes == MAX_NOTES)
            || event.frame < self.events.last().map_or(self.origin, |e| e.frame)
        {
            self.overflow = true;
            return;
        }
        self.strikes += usize::from(attack);
        self.events.push(event);
    }

    /// Called after the router rejects stale source generations. Word is
    /// 0xSSKKVV, matching the host scheduler. Ignore unrelated controllers.
    pub fn push(&mut self, frame: u64, source: u32, word: u32) {
        let status = (word >> 16) as u8;
        let key = (word >> 8) as u8 & 127;
        let value = word as u8 & 127;
        match status >> 4 {
            8 | 9 => (),
            11 if matches!(key, 64 | 120 | 121 | 123) => (),
            _ => return,
        }
        self.append(Event {
            frame,
            slot: source as u8 & 63,
            status,
            key,
            value,
        });
    }

    pub fn disconnect(&mut self, frame: u64, mut mask: u64) {
        while mask != 0 {
            let slot = mask.trailing_zeros() as u8;
            mask &= mask - 1;
            self.append(Event {
                frame,
                slot,
                status: 0,
                key: 0,
                value: 0,
            });
        }
    }

    /// End is exclusive. Never publish a partial tape after a capacity or
    /// clock violation. Notes still held at the end are closed at this cursor.
    pub fn finish(&mut self, end: u64) -> bool {
        if self.finished {
            return false;
        }
        self.finished = true;
        self.overflow |= end < self.origin || end > self.clock.frame(u64::from(u32::MAX));
        if self.overflow {
            return false;
        }
        let origin = u64::from(self.start_tick());
        let mut length = 0;
        if end > self.origin {
            // A final partial pass of even one sample needs a representable
            // tick. Stopping exactly at a wrap does not create another pass.
            let last_lap = self.lap(end - 1);
            let lap_start = if last_lap == 0 {
                origin
            } else {
                self.loop_end_tick + (last_lap - 1) * self.loop_ticks
            };
            length = self.tick(end, false).max(lap_start + 1) - origin;
            let Ok(passes) = u32::try_from(last_lap + 1) else {
                self.overflow = true;
                return false;
            };
            self.passes = passes;
        }
        let Ok(length) = u32::try_from(length) else {
            self.overflow = true;
            return false;
        };
        self.length = length;
        let mut channels = BTreeMap::<(u8, u8), Channel>::new();
        self.notes.reserve_exact(self.strikes);
        for &e in &self.events {
            if e.frame >= end {
                break;
            }
            let attack = e.status >> 4 == 9 && e.value != 0;
            let tick = (self.tick(e.frame, attack) - origin) as u32;
            if e.status == 0 {
                for channel in 0..16 {
                    if let Some(mut state) = channels.remove(&(e.slot, channel)) {
                        state.release(tick, &mut self.notes);
                    }
                }
                continue;
            }
            let state = channels.entry((e.slot, e.status & 15)).or_default();
            if attack {
                // A strike in the last fractional tick still needs one tick
                // of duration without spilling into the next clip.
                state
                    .held
                    .entry(e.key)
                    .or_default()
                    .push_back(self.notes.len());
                self.notes.push(Note {
                    tick: tick.min(length.saturating_sub(1)),
                    duration: 0,
                    key: e.key,
                    velocity: e.value,
                });
            } else if e.status >> 4 == 11 {
                match e.key {
                    64 => state.pedal(e.value >= 64, tick, &mut self.notes),
                    121 => state.pedal(false, tick, &mut self.notes),
                    120 | 123 => state.release(tick, &mut self.notes),
                    _ => (),
                }
            } else if let Some(i) = state.held.get_mut(&e.key).and_then(VecDeque::pop_front) {
                if state.sustain {
                    state.latched.push(i);
                } else {
                    close(&mut self.notes[i], tick);
                }
            }
        }
        for state in channels.values_mut() {
            state.release(length, &mut self.notes);
        }
        self.make_playable();
        true
    }

    // Clips have one voice per pitch. Preserve every distinct attack, trimming
    // sustained tails at the retrigger. Coincident strikes share one note.
    fn make_playable(&mut self) {
        let mut previous = [None::<usize>; 128];
        let mut count = 0;
        for i in 0..self.notes.len() {
            let note = self.notes[i];
            let last = &mut previous[note.key as usize];
            if let Some(j) = *last {
                let prior = &mut self.notes[j];
                let gap = note.tick - prior.tick;
                if gap == 0 {
                    prior.velocity = prior.velocity.max(note.velocity);
                    prior.duration = prior.duration.max(note.duration);
                    self.merged += 1;
                    continue;
                }
                if prior.duration > gap {
                    prior.duration = gap;
                    self.trimmed += 1;
                }
            }
            *last = Some(count);
            self.notes[count] = note;
            count += 1;
        }
        self.notes.truncate(count);
    }
}

#[derive(Default)]
struct Channel {
    sustain: bool,
    held: BTreeMap<u8, VecDeque<usize>>,
    latched: Vec<usize>,
}

impl Channel {
    fn pedal(&mut self, down: bool, tick: u32, notes: &mut [Note]) {
        self.sustain = down;
        if !down {
            for i in self.latched.drain(..) {
                close(&mut notes[i], tick);
            }
        }
    }

    fn release(&mut self, tick: u32, notes: &mut [Note]) {
        self.pedal(false, tick, notes);
        for queue in self.held.values_mut() {
            for i in queue.drain(..) {
                close(&mut notes[i], tick);
            }
        }
    }
}

fn close(note: &mut Note, tick: u32) {
    note.duration = (tick - note.tick).max(1);
}
