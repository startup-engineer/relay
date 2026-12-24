//! Bounded routing for already timestamped MIDI 1.0 channel messages.
mod scheduling;
use super::MAX_LIVE;
use crate::{clip::Event, mixer::TRACKS, sampler::Hit};
pub use scheduling::{Clock, Scheduler};
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};

pub const MAX_HELD: usize = 512;
const _: () = assert!(TRACKS <= 32);
static NEXT_GRAPH: AtomicU64 = AtomicU64::new(1);

/// Capture the selected destination at receipt, before the render thread runs.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Destination {
    graph: u64,
    index: usize,
}

#[derive(Clone, Copy, Debug)]
pub struct Message {
    pub target: Option<Destination>,
    pub source: u8,
    pub status: u8,
    pub key: u8,
    pub value: u8,
    pub offset: u32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Counts {
    pub on: u64,
    pub off: u64,
}

#[derive(Debug, Default)]
pub struct Diagnostics {
    pub counts: [Counts; TRACKS],
    pub held: usize,
    pub unmatched: u64,
    pub resets: u64,
    pub drops: u64,
}

struct Press {
    source: u8,
    channel: u8,
    key: u8,
    owner: Option<usize>,
}

struct Routed {
    targets: u32,
    hit: Hit,
}

pub(super) struct Router {
    graph: u64,
    presses: Vec<Press>,
    channels: [u32; 16],
    events: Vec<Routed>,
    pub(super) stats: Diagnostics,
}

impl Router {
    pub(super) fn new() -> Self {
        Self {
            graph: NEXT_GRAPH.fetch_add(1, Relaxed),
            presses: Vec::with_capacity(MAX_HELD),
            channels: [0; 16],
            events: Vec::with_capacity(MAX_LIVE),
            stats: Diagnostics::default(),
        }
    }

    pub(super) fn destination(&self, index: usize) -> Destination {
        Destination {
            graph: self.graph,
            index,
        }
    }

    fn reset(&mut self) {
        self.presses.clear();
        self.channels.fill(0);
        self.stats.held = 0;
        self.stats.resets += 1;
        self.events.clear();
        self.events.push(Routed {
            targets: u32::MAX,
            hit: Hit::Stop(0),
        });
    }

    /// Reject malformed or overflowing input with a block-wide panic. Full
    /// sample loops remain independent. Return whether to suppress clip onsets.
    pub(super) fn prepare(&mut self, batch: &[Message], frames: usize, panic: bool) -> bool {
        self.events.clear();
        if panic {
            self.reset();
            return true;
        }
        if batch.len() > MAX_LIVE
            || batch.windows(2).any(|p| p[0].offset > p[1].offset)
            || batch.iter().any(|m| {
                m.source >= 64
                    || m.offset as usize >= frames
                    || !(0x80..0xf0).contains(&m.status)
                    || m.key > 127
                    || m.value > 127
            })
        {
            self.stats.drops += 1;
            self.reset();
            return true;
        }
        for &m in batch {
            let target = m.target.filter(|d| d.graph == self.graph).map(|d| d.index);
            let channel = m.status & 15;
            let kind = m.status >> 4;
            let owners = &mut self.channels[channel as usize];
            if kind == 8 || (kind == 9 && m.value == 0) {
                // Pair repeated presses FIFO, even if focus changed in between.
                // A sampler release updates ownership but never gates a one-shot.
                if let Some(i) = self
                    .presses
                    .iter()
                    .position(|p| p.source == m.source && p.channel == channel && p.key == m.key)
                {
                    if let Some(owner) = self.presses.remove(i).owner {
                        self.stats.counts[owner].off += 1;
                    }
                } else {
                    self.stats.unmatched += 1;
                }
            } else if kind == 9 {
                if self.presses.len() == MAX_HELD {
                    self.stats.drops += 1;
                    self.reset();
                    return true;
                }
                self.presses.push(Press {
                    source: m.source,
                    channel,
                    key: m.key,
                    owner: target,
                });
                if let Some(i) = target {
                    self.stats.counts[i].on += 1;
                    *owners |= 1 << i;
                    self.events.push(Routed {
                        targets: 1 << i,
                        hit: Hit::Live(Event {
                            key: m.key,
                            velocity: m.value,
                            offset: m.offset,
                        }),
                    });
                }
            } else if kind == 11 && matches!(m.key, 120 | 123) {
                self.presses.retain(|p| p.channel != channel);
                if let Some(i) = target {
                    *owners |= 1 << i;
                }
                self.events.push(Routed {
                    targets: *owners,
                    hit: Hit::Stop(m.offset),
                });
            }
        }
        self.stats.held = self.presses.len();
        false
    }

    pub(super) fn hits(&self, index: usize) -> impl Iterator<Item = Hit> + '_ {
        self.events
            .iter()
            .filter(move |e| e.targets & (1 << index) != 0)
            .map(|e| e.hit)
    }
}
