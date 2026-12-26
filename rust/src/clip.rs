//! Validated clips and per-track callback scheduling.
mod publication;
use crate::{BeatClock, Block, BAR};
pub use publication::{clip_channel, ClipPublisher, PublishedPlayer};

#[cfg(test)]
thread_local! {
    pub(crate) static COMPILES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

pub const MAX_NOTES: usize = 256;

#[derive(Clone, Copy, Debug)]
#[repr(C)]
pub struct Note {
    pub tick: u32,
    pub duration: u32,
    pub key: u8,
    pub velocity: u8,
}

#[derive(Debug, PartialEq, Eq)]
pub enum ClipError {
    InvalidBars,
    TooManyNotes,
    InvalidNote,
    Overlap,
}

/// Project a validated source into one finite timeline slot. The document
/// retains just the source notes. The immutable schedule owns all its edges.
pub fn place_notes(
    notes: &[Note],
    bars: u8,
    start: u32,
    duration: u32,
    out: &mut [Note],
) -> Result<usize, ClipError> {
    if duration == 0 || start.checked_add(duration).is_none() {
        return Err(ClipError::InvalidBars);
    }
    Clip::compile(bars, false, true, notes)?;
    let period = u32::from(bars) * BAR as u32;
    let mut count = 0;
    if !notes.is_empty() {
        for offset in (0..duration).step_by(period as usize) {
            let remaining = duration - offset;
            for &note in notes {
                if note.tick < remaining {
                    *out.get_mut(count).ok_or(ClipError::TooManyNotes)? = Note {
                        tick: start + offset + note.tick,
                        duration: note.duration.min(remaining - note.tick),
                        ..note
                    };
                    count += 1;
                }
            }
        }
    }
    Ok(count)
}

#[derive(Default, Clone, Copy)]
struct Edge {
    tick: u32,
    key: u8,
    velocity: u8,
}

/// Immutable sorted edges. Storage is allocated and retired on the control thread.
#[derive(Clone)]
pub struct Clip {
    length: u64,
    looping: bool,
    enabled: bool,
    edges: Box<[Edge]>,
}

impl Clip {
    /// Run validation and sorting on the control thread before publication.
    pub fn compile(
        bars: u8,
        looping: bool,
        enabled: bool,
        notes: &[Note],
    ) -> Result<Self, ClipError> {
        if !(1..=16).contains(&bars) {
            return Err(ClipError::InvalidBars);
        }
        if notes.len() > MAX_NOTES {
            return Err(ClipError::TooManyNotes);
        }
        Self::compile_lane(u32::from(bars), looping, enabled, notes)
    }

    /// Flattened events from independently validated non-overlapping placements.
    pub fn compile_lane(
        bars: u32,
        looping: bool,
        enabled: bool,
        notes: &[Note],
    ) -> Result<Self, ClipError> {
        #[cfg(test)]
        COMPILES.with(|n| n.set(n.get() + 1));
        let length = u64::from(bars) * BAR;
        if length == 0 || length > u64::from(u32::MAX) {
            return Err(ClipError::InvalidBars);
        }
        let mut edges = vec![Edge::default(); notes.len() * 2].into_boxed_slice();
        for (pair, &note) in edges.chunks_exact_mut(2).zip(notes) {
            let Note {
                tick,
                duration,
                key,
                velocity,
            } = note;
            if duration == 0
                || u64::from(tick) + u64::from(duration) > length
                || key > 127
                || !(1..=127).contains(&velocity)
            {
                return Err(ClipError::InvalidNote);
            }
            pair[0] = Edge {
                tick,
                key,
                velocity,
            };
            pair[1] = Edge {
                tick: tick + duration,
                key,
                velocity: 0,
            };
        }
        let len = 2 * notes.len();
        // A release must precede a retrigger at the same tick.
        edges[..len].sort_unstable_by_key(|e| (e.tick, e.velocity != 0, e.key));
        let mut held = 0u128;
        for e in &edges[..len] {
            let bit = 1u128 << e.key;
            if (held & bit != 0) == (e.velocity != 0) {
                return Err(ClipError::Overlap);
            }
            held ^= bit;
        }
        Ok(Self {
            length,
            looping,
            enabled,
            edges,
        })
    }
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub struct Event {
    pub key: u8,
    /// Zero is a release.
    pub velocity: u8,
    pub offset: u32,
}

// Owned position within the current block. No borrowed clip or callback crosses
// the host boundary between successive live MIDI offsets.
struct Cursor {
    clock: BeatClock,
    base: u64,
    start: u64,
    drained_to: u64,
    next: usize,
}

#[derive(Clone, Copy)]
struct Wrap {
    next: u64,
    offset: u32,
    window: crate::Window,
    bpm: u16,
    rate: f64,
}

pub struct ClipPlayer {
    wrap: Option<Wrap>,
    cursor: Option<Cursor>,
    clip: Clip,
    held: u128,
    changed: bool,
}

impl ClipPlayer {
    pub fn new(clip: Clip) -> Self {
        Self {
            clip,
            wrap: None,
            cursor: None,
            held: 0,
            changed: false,
        }
    }

    /// Call between blocks. The next block releases previously held notes.
    pub fn replace(&mut self, clip: Clip) {
        self.cursor = None;
        self.clip = clip;
        self.changed = true;
    }

    pub fn begin_plan(
        &mut self,
        plan: &crate::Plan,
        rate: f64,
        panic: bool,
        emit: impl FnMut(Event),
    ) -> Schedule<'_> {
        let mut block = plan.block;
        block.rewind |= plan.wrapped;
        self.begin(&block, rate, panic, emit);
        let window = plan.window;
        if self.cursor.is_some() && window.end > block.start && window.end > window.start {
            self.wrap = Some(Wrap {
                next: window.end - block.start,
                offset: 0,
                window,
                bpm: block.bpm,
                rate,
            });
        }
        Schedule(self)
    }

    /// A borrow keeps the clip unchanged until the callback is done.
    /// An invalid clock silences the track and releases pending notes.
    pub fn begin(
        &mut self,
        block: &Block,
        rate: f64,
        panic: bool,
        mut emit: impl FnMut(Event),
    ) -> Schedule<'_> {
        self.wrap = None;
        // An edit to an empty clip must still drain the previous held notes.
        if self.clip.edges.is_empty() && !self.changed {
            return Schedule(self);
        }
        let clip = &self.clip;
        let clock = if block.running && !panic && clip.enabled && !clip.edges.is_empty() {
            BeatClock::new(rate, block.bpm)
        } else {
            None
        };
        // A completely drained contiguous block already points at the first
        // unconsumed edge, including releases exactly on a loop boundary.
        if !self.changed && !block.rewind {
            if let (Some(cursor), Some(next_clock)) = (&mut self.cursor, clock) {
                if cursor.drained_to == block.start
                    && cursor.clock.frames_per_tick == next_clock.frames_per_tick
                {
                    cursor.start = block.start;
                    return Schedule(self);
                }
            }
        }
        if self.changed || block.rewind || clock.is_none() {
            while self.held != 0 {
                let key = self.held.trailing_zeros() as u8;
                self.held &= self.held - 1;
                emit(Event {
                    key,
                    velocity: 0,
                    offset: 0,
                });
            }
        }
        self.changed = false;
        self.cursor = clock.map(|clock| {
            let first = clock.lower(block.start);
            // Include the previous cycle's final release at a shared boundary.
            let base = if clip.looping {
                first.saturating_sub(1) / clip.length * clip.length
            } else {
                0
            };
            let next = clip
                .edges
                .partition_point(|edge| u64::from(edge.tick) < first - base);
            Cursor {
                clock,
                base,
                start: block.start,
                drained_to: block.start,
                next,
            }
        });
        Schedule(self)
    }

    fn until(&mut self, exclusive: u32, mut emit: impl FnMut(Event)) {
        let Some(mut wrap) = self.wrap else {
            return self.drain(exclusive, emit);
        };
        if exclusive <= wrap.offset {
            return;
        }
        // Offsets are relative to the original device callback. Live events can
        // interrupt a span at any frame, including exactly on the boundary.
        while wrap.next < u64::from(exclusive) {
            self.drain(wrap.next as u32 - wrap.offset, |mut event| {
                event.offset += wrap.offset;
                emit(event);
            });
            wrap.offset = wrap.next as u32;
            let restart = Block {
                start: wrap.window.start,
                running: true,
                rewind: true,
                bpm: wrap.bpm,
            };
            self.begin(&restart, wrap.rate, false, |mut release| {
                release.offset = wrap.offset;
                emit(release);
            });
            wrap.next += wrap.window.end - wrap.window.start;
        }
        self.wrap = Some(wrap);
        self.drain(exclusive - wrap.offset, |mut event| {
            event.offset += wrap.offset;
            emit(event);
        });
    }

    fn drain(&mut self, exclusive: u32, mut emit: impl FnMut(Event)) {
        let Some(cursor) = self.cursor.as_mut() else {
            return;
        };
        cursor.drained_to = cursor
            .drained_to
            .max(cursor.start.saturating_add(u64::from(exclusive)));
        loop {
            if cursor.next == self.clip.edges.len() {
                if !self.clip.looping {
                    return;
                }
                let Some(next) = cursor.base.checked_add(self.clip.length) else {
                    return;
                };
                cursor.base = next;
                cursor.next = 0;
            }
            let edge = self.clip.edges[cursor.next];
            let Some(tick) = cursor.base.checked_add(u64::from(edge.tick)) else {
                return;
            };
            let offset = cursor.clock.frame(tick).saturating_sub(cursor.start);
            if offset >= u64::from(exclusive) {
                return;
            }
            cursor.next += 1;
            let bit = 1u128 << edge.key;
            if edge.velocity == 0 {
                if self.held & bit == 0 {
                    continue;
                }
                self.held &= !bit;
            } else {
                self.held |= bit;
            }
            emit(Event {
                key: edge.key,
                velocity: edge.velocity,
                offset: offset as u32,
            });
        }
    }
}

pub struct Schedule<'a>(&'a mut ClipPlayer);

impl Schedule<'_> {
    pub fn active(&self) -> bool {
        self.0.cursor.is_some()
    }

    /// Drain offsets strictly below the limit, allowing live input to be interleaved.
    pub fn until(&mut self, exclusive: u32, emit: impl FnMut(Event)) {
        self.0.until(exclusive, emit);
    }
}
