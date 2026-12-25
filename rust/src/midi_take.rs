//! One all-input performance shared by the armed tracks. The audio callback
//! only appends events. Pairing, pedal expansion and clip conversion run after
//! exclusive ownership returns to the control thread.
use crate::{clip::Note, BeatClock};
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
    origin: u64,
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
            origin: 0,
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

    /// Set the actual origin on the first moving block, before any event.
    pub fn begin_frame(&mut self, frame: u64) {
        self.overflow |= !self.events.is_empty() || frame >= self.clock.frame(u64::from(u32::MAX));
        self.origin = frame;
    }

    pub fn start_tick(&self) -> u32 {
        self.nearest(self.origin)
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
    fn nearest(&self, frame: u64) -> u32 {
        let hi = self.clock.lower(frame);
        let lo = hi.saturating_sub(1);
        if frame.abs_diff(self.clock.frame(lo)) < frame.abs_diff(self.clock.frame(hi)) {
            lo as u32
        } else {
            hi as u32
        }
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
        let origin = self.start_tick();
        let length = self.nearest(end) - origin;
        let mut channels = BTreeMap::<(u8, u8), Channel>::new();
        self.notes.reserve_exact(self.strikes);
        for &e in &self.events {
            if e.frame >= end {
                break;
            }
            let tick = self.nearest(e.frame) - origin;
            if e.status == 0 {
                for channel in 0..16 {
                    if let Some(mut state) = channels.remove(&(e.slot, channel)) {
                        state.release(tick, &mut self.notes);
                    }
                }
                continue;
            }
            let state = channels.entry((e.slot, e.status & 15)).or_default();
            if e.status >> 4 == 9 && e.value != 0 {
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
