//! Single-writer, single-reader exchange of whole precompiled clips.
use super::{Clip, ClipPlayer, Event, Schedule};
use crate::Block;

pub struct ClipPublisher(relay_exchange::Writer<Clip>);
pub struct PublishedPlayer {
    reader: relay_exchange::Reader<Clip>,
    player: ClipPlayer,
}

pub fn clip_channel(initial: Clip) -> (ClipPublisher, PublishedPlayer) {
    let (writer, reader) = relay_exchange::channel();
    (
        ClipPublisher(writer),
        PublishedPlayer {
            reader,
            player: ClipPlayer::new(initial),
        },
    )
}

impl ClipPublisher {
    pub fn publish(&mut self, clip: &Clip) {
        self.0.publish(clip.clone());
    }

    pub fn publish_owned(&mut self, clip: Clip) {
        self.0.publish(clip);
    }

    /// No compilation or reclamation. The caller retires the returned clip.
    pub fn replace_owned(&mut self, clip: Clip) -> Option<Clip> {
        self.0.replace(clip)
    }
}

impl PublishedPlayer {
    pub(crate) fn refresh(&mut self) {
        if self.reader.claim(&mut self.player.clip) {
            self.player.changed = true;
        }
    }

    /// Borrow the snapshot already claimed at the session block boundary.
    pub(crate) fn current(&mut self) -> &mut ClipPlayer {
        &mut self.player
    }

    /// Continue this block after returning to the host. Never claim a new edit here.
    pub fn until(&mut self, exclusive: u32, emit: impl FnMut(Event)) {
        self.player.until(exclusive, emit);
    }

    /// Wraps reuse this snapshot through the entire device callback.
    pub fn begin_plan(
        &mut self,
        plan: &crate::Plan,
        rate: f64,
        panic: bool,
        emit: impl FnMut(Event),
    ) -> Schedule<'_> {
        self.refresh();
        self.player.begin_plan(plan, rate, panic, emit)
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
    use crate::{
        clip::{Note, MAX_NOTES},
        BAR,
    };
    use std::sync::Barrier;

    #[test]
    fn prepared_publication_returns_superseded_storage_to_the_control_thread() {
        let (mut tx, _rx) = clip_channel(fixture(false));
        let first = fixture(true);
        let storage = first.edges.as_ptr();
        assert!(tx.replace_owned(first).is_none());
        assert!(tx.replace_owned(fixture(false)).is_none());
        let retired = tx.replace_owned(fixture(true)).unwrap();
        assert_eq!(retired.edges.as_ptr(), storage);
    }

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
        assert_eq!(clip.edges.len(), expected.edges.len());
        for (edge, reference) in clip.edges.iter().zip(&expected.edges) {
            assert_eq!(
                (edge.tick, edge.key, edge.velocity),
                (reference.tick, reference.key, reference.velocity)
            );
        }
    }

    #[test]
    fn dense_lane_transfers_storage_without_copying_in_the_callback() {
        let notes: Vec<_> = (0..65536)
            .map(|i| Note {
                tick: i * 16,
                duration: 1,
                key: 0,
                velocity: 1,
            })
            .collect();
        let lane = Clip::compile_lane(1024, false, true, &notes).unwrap();
        let edges = lane.edges.as_ptr();
        let (mut tx, mut rx) = clip_channel(fixture(false));
        tx.publish_owned(lane);
        rx.refresh();
        assert_eq!(edges, rx.player.clip.edges.as_ptr());
        assert_eq!(rx.player.clip.edges.len(), 2 * notes.len());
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
    fn idle_writer_does_not_block_or_change_the_reader() {
        let (_tx, mut rx) = clip_channel(fixture(false));
        // A stalled producer leaves the current schedule available.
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
        assert_eq!(rx.player.clip.edges.len(), 0);
        assert!(rx.player.clip.enabled);
        b.start += 128;
        rx.begin(&b, 48000., false, |_| panic!())
            .until(128, |_| panic!());
    }

    #[test]
    fn reader_never_reclaims_retired_schedules() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        struct Probe<'a>(&'a AtomicUsize);
        impl Drop for Probe<'_> {
            fn drop(&mut self) {
                self.0.fetch_add(1, Ordering::Relaxed);
            }
        }
        let drops = AtomicUsize::new(0);
        {
            let (mut writer, mut reader) = relay_exchange::channel();
            let mut current = Probe(&drops);
            for _ in 0..100 {
                writer.publish(Probe(&drops));
                let before = drops.load(Ordering::Relaxed);
                assert!(reader.claim(&mut current));
                assert_eq!(drops.load(Ordering::Relaxed), before);
            }
            assert!(drops.load(Ordering::Relaxed) > 0);
        }
        assert_eq!(drops.load(Ordering::Relaxed), 101);
    }
}
