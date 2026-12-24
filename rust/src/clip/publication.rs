//! Single-writer, single-reader exchange of whole precompiled clips.
use super::{Clip, ClipPlayer, Edge, Event, Schedule, MAX_NOTES};
use crate::{Block, BAR};
use std::sync::{
    atomic::{
        AtomicBool, AtomicU32, AtomicUsize,
        Ordering::{AcqRel, Acquire, Relaxed},
    },
    Arc,
};

// All valid edge ticks fit in 16 bits, including the release at the final tick.
const _: () = assert!(16 * BAR <= u16::MAX as u64);
const READY: usize = 4;

struct Slot {
    length: AtomicU32,
    looping: AtomicBool,
    enabled: AtomicBool,
    edges: [AtomicU32; MAX_NOTES * 2],
    len: AtomicUsize,
}

impl Slot {
    fn empty() -> Self {
        Self {
            length: AtomicU32::new(0),
            looping: false.into(),
            enabled: false.into(),
            edges: std::array::from_fn(|_| AtomicU32::new(0)),
            len: AtomicUsize::new(0),
        }
    }

    // The middle-index swap transfers exclusive ownership of a slot. The fields
    // are atomic so safe Rust can share the backing storage without unsafe code.
    fn store(&self, clip: &Clip) {
        self.length.store(clip.length as u32, Relaxed);
        self.looping.store(clip.looping, Relaxed);
        self.enabled.store(clip.enabled, Relaxed);
        self.len.store(clip.len, Relaxed);
        for (dst, edge) in self.edges.iter().zip(&clip.edges[..clip.len]) {
            let packed = edge.tick | (u32::from(edge.key) << 16) | (u32::from(edge.velocity) << 24);
            dst.store(packed, Relaxed);
        }
    }

    fn load_into(&self, clip: &mut Clip) {
        clip.length = u64::from(self.length.load(Relaxed));
        clip.looping = self.looping.load(Relaxed);
        clip.enabled = self.enabled.load(Relaxed);
        clip.len = self.len.load(Relaxed);
        for (src, edge) in self.edges.iter().zip(&mut clip.edges[..clip.len]) {
            let packed = src.load(Relaxed);
            *edge = Edge {
                tick: packed & 0xffff,
                key: (packed >> 16) as u8,
                velocity: (packed >> 24) as u8,
            };
        }
    }
}

struct Shared {
    slots: [Slot; 3],
    middle: AtomicUsize,
}

pub struct ClipPublisher {
    shared: Arc<Shared>,
    writer: usize,
}

pub struct PublishedPlayer {
    shared: Arc<Shared>,
    reader: usize,
    player: ClipPlayer,
}

/// Allocate once on the control thread. Keep the endpoints alive until output stops.
pub fn clip_channel(initial: Clip) -> (ClipPublisher, PublishedPlayer) {
    let shared = Arc::new(Shared {
        slots: std::array::from_fn(|_| Slot::empty()),
        middle: AtomicUsize::new(2),
    });
    (
        ClipPublisher {
            shared: shared.clone(),
            writer: 1,
        },
        PublishedPlayer {
            shared,
            reader: 0,
            player: ClipPlayer::new(initial),
        },
    )
}

impl ClipPublisher {
    /// A newer edit supersedes any pending edit the reader has not claimed.
    pub fn publish(&mut self, clip: &Clip) {
        self.shared.slots[self.writer].store(clip);
        self.writer = self.shared.middle.swap(self.writer | READY, AcqRel) & !READY;
    }
}

impl PublishedPlayer {
    pub(crate) fn refresh(&mut self) {
        if self.shared.middle.load(Acquire) & READY == 0 {
            return;
        }
        // Only this reader clears READY. A concurrent writer can replace the
        // pending slot before this swap, but cannot take the reader's slot.
        self.reader = self.shared.middle.swap(self.reader, AcqRel) & !READY;
        self.shared.slots[self.reader].load_into(&mut self.player.clip);
        self.player.changed = true;
    }

    /// Borrow the snapshot already claimed at the session block boundary.
    pub(crate) fn current(&mut self) -> &mut ClipPlayer {
        &mut self.player
    }

    /// Continue this block after returning to the host. Never claim a new edit here.
    pub fn until(&mut self, exclusive: u32, emit: impl FnMut(Event)) {
        self.player.until(exclusive, emit);
    }

    /// Claim at most one update per callback. No allocation, locking or retries.
    pub fn begin(
        &mut self,
        block: &Block,
        rate: f64,
        panic: bool,
        emit: impl FnMut(Event),
    ) -> Schedule<'_> {
        self.refresh();
        self.player.begin(block, rate, panic, emit)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clip::Note;
    use std::sync::Barrier;

    // Numeric fixtures exercise the packing limits. No device or audio sink.
    fn fixture(high: bool) -> Clip {
        let bars = if high { 16 } else { 1 };
        let mut notes = [Note {
            tick: 0,
            duration: 1,
            key: if high { 127 } else { 0 },
            velocity: if high { 127 } else { 1 },
        }; MAX_NOTES];
        for (i, n) in notes.iter_mut().enumerate() {
            n.tick = (bars as u32 * BAR as u32) - (MAX_NOTES - i) as u32;
        }
        Clip::compile(bars, high, !high, &notes).unwrap()
    }

    fn assert_complete(clip: &Clip, expected: &Clip) {
        assert_eq!(clip.length, expected.length);
        assert_eq!(clip.looping, expected.looping);
        assert_eq!(clip.enabled, expected.enabled);
        assert_eq!(clip.len, expected.len);
        for (edge, reference) in clip.edges[..clip.len].iter().zip(&expected.edges) {
            assert_eq!(
                (edge.tick, edge.key, edge.velocity),
                (reference.tick, reference.key, reference.velocity)
            );
        }
    }

    #[test]
    fn concurrent_publication_preserves_complete_snapshots() {
        let (mut tx, mut rx) = clip_channel(fixture(false));
        let low = fixture(false);
        let high = fixture(true);
        let gate = Barrier::new(2);
        std::thread::scope(|scope| {
            let writer = scope.spawn(|| {
                gate.wait();
                for i in 0..20_000 {
                    tx.publish(if i % 2 == 0 { &low } else { &high });
                }
            });
            gate.wait();
            for _ in 0..20_000 {
                rx.refresh();
                let clip = &rx.player.clip;
                assert_complete(clip, if clip.looping { &high } else { &low });
            }
            writer.join().unwrap();
        });
        rx.refresh();
        assert_complete(&rx.player.clip, &high);
    }

    #[test]
    fn stalled_writer_does_not_block_or_expose_unpublished_data() {
        let (tx, mut rx) = clip_channel(fixture(false));
        // Simulate preemption immediately before the writer's ownership swap.
        tx.shared.slots[tx.writer].store(&fixture(true));
        for _ in 0..1_000 {
            rx.refresh();
        }
        assert_complete(&rx.player.clip, &fixture(false));
        assert!(!rx.player.changed);
    }

    #[test]
    fn latest_edit_applies_only_at_next_block_and_releases_once() {
        let initial = Clip::compile(
            1,
            true,
            true,
            &[Note {
                tick: 0,
                duration: BAR as u32,
                key: 0,
                velocity: 1,
            }],
        )
        .unwrap();
        let (mut tx, mut rx) = clip_channel(initial);
        let mut b = Block {
            start: 0,
            running: true,
            rewind: false,
            bpm: 120,
        };
        rx.until(128, |_| panic!());
        assert!(rx.begin(&b, 48000., false, |_| panic!()).active());
        tx.publish(&fixture(true));
        tx.publish(&Clip::compile(1, false, true, &[]).unwrap());
        let mut events = Vec::new();
        rx.until(0, |_| panic!());
        rx.until(1, |e| events.push(e));
        rx.until(128, |_| panic!());
        assert_eq!(
            events,
            [Event {
                key: 0,
                velocity: 1,
                offset: 0
            }]
        );
        b.start = 128;
        events.clear();
        rx.begin(&b, 48000., false, |e| events.push(e))
            .until(128, |_| panic!());
        assert_eq!(
            events,
            [Event {
                key: 0,
                velocity: 0,
                offset: 0
            }]
        );
        assert_eq!(rx.player.clip.len, 0);
        assert!(rx.player.clip.enabled);
        b.start += 128;
        rx.begin(&b, 48000., false, |_| panic!())
            .until(128, |_| panic!());
    }
}
