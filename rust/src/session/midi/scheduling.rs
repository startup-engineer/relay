//! Single-owner scheduling of MIDI 1.0 Universal MIDI Packets in host ticks.
use super::{Destination, Message, MAX_LIVE};
use std::{cmp::Ordering, collections::BinaryHeap};

struct Pending {
    time: u64,
    order: u64,
    message: Message,
}
impl Pending {
    fn key(&self) -> (u64, u64) {
        (self.time, self.order)
    }
}
impl PartialEq for Pending {
    fn eq(&self, other: &Self) -> bool {
        self.key() == other.key()
    }
}
impl Eq for Pending {}
impl Ord for Pending {
    fn cmp(&self, other: &Self) -> Ordering {
        other.key().cmp(&self.key())
    }
}
impl PartialOrd for Pending {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

#[repr(C)]
pub struct Clock {
    frames_per_tick: f64,
    lead: u64,
    previous: u64,
    previous_frames: u32,
}

impl Clock {
    pub fn new(frames_per_tick: f64) -> Self {
        Self {
            frames_per_tick,
            lead: 0,
            previous: 0,
            previous_frames: 0,
        }
    }

    pub fn frame(time: u64, start: u64, frames_per_tick: f64) -> f64 {
        (time.saturating_sub(start) as f64 * frames_per_tick).round()
    }

    pub fn start(&mut self, presentation: u64, now: u64, frames: u32) -> u64 {
        let presentation = if presentation == 0 { now } else { presentation };
        let elapsed = presentation.saturating_sub(self.previous) as f64 * self.frames_per_tick;
        if self.previous == 0
            || presentation <= self.previous
            || (elapsed - f64::from(self.previous_frames)).abs() > 2.0
        {
            let lookback = (f64::from(frames) / self.frames_per_tick).round() as u64;
            self.lead = presentation.saturating_sub(now.saturating_sub(lookback));
        }
        self.previous = presentation;
        self.previous_frames = frames;
        presentation.saturating_sub(self.lead)
    }
}

pub struct Scheduler {
    clock: Clock,
    pending: BinaryHeap<Pending>,
    ready: Vec<Message>,
    order: u64,
    overflow: bool,
}

impl Scheduler {
    pub(crate) fn new(rate: f64, numerator: u32, denominator: u32) -> Option<Self> {
        let frames_per_tick = rate * 1e-9 * f64::from(numerator) / f64::from(denominator);
        if !frames_per_tick.is_finite() || frames_per_tick <= 0.0 {
            return None;
        }
        Some(Self {
            clock: Clock::new(frames_per_tick),
            pending: BinaryHeap::with_capacity(MAX_LIVE),
            ready: Vec::with_capacity(MAX_LIVE),
            order: 0,
            overflow: false,
        })
    }

    /// Supply one UMP word with the host ticks of its packet and receipt.
    /// Ignore other packet types here. The caller walks whole packets.
    pub fn push(
        &mut self,
        word: u32,
        timestamp: u64,
        received: u64,
        source: u8,
        target: Option<Destination>,
    ) {
        if word >> 28 != 2 {
            return;
        }
        if source >= 64 || self.pending.len() == MAX_LIVE {
            self.overflow = true;
            return;
        }
        let message = Message {
            source,
            target,
            status: (word >> 16) as u8,
            key: ((word >> 8) & 127) as u8,
            value: (word & 127) as u8,
            offset: 0,
        };
        self.pending.push(Pending {
            time: if timestamp == 0 { received } else { timestamp },
            order: self.order,
            message,
        });
        self.order = self.order.wrapping_add(1);
    }

    pub fn pending(&self) -> usize {
        self.pending.len()
    }

    pub(crate) fn discard(&mut self) {
        self.pending.clear();
    }

    pub(crate) fn place(
        &mut self,
        presentation: u64,
        now: u64,
        frames: u32,
        panic: bool,
    ) -> (&[Message], bool) {
        let start = self.clock.start(presentation, now, frames);
        self.ready.clear();
        let overflow = std::mem::take(&mut self.overflow);
        if overflow || panic {
            return (&self.ready, overflow);
        }
        while let Some(next) = self.pending.peek() {
            let frame = Clock::frame(next.time, start, self.clock.frames_per_tick);
            if frame >= f64::from(frames) {
                break;
            }
            let mut message = self.pending.pop().unwrap().message;
            message.offset = frame as u32;
            self.ready.push(message);
        }
        (&self.ready, false)
    }
}
