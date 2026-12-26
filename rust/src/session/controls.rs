//! One control writer, one block reader. Publication may skip intermediate edits.
use crate::mixer::{Channel, Track};
use std::sync::{
    atomic::{AtomicU64, Ordering::SeqCst},
    Arc,
};

#[derive(Debug, Copy, Clone, Default, PartialEq)]
pub struct TrackControls {
    pub channel: Channel,
    pub source_enabled: bool,
    pub choke: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub struct InvalidControls;

impl TrackControls {
    pub fn from_track(track: &Track<'_>) -> Self {
        Self {
            channel: track.channel,
            source_enabled: track.source_enabled,
            choke: track.choke,
        }
    }
    fn levels(self) -> u64 {
        u64::from(self.channel.gain.to_bits()) | (u64::from(self.channel.pan.to_bits()) << 32)
    }
    fn flags(self) -> u64 {
        u64::from(self.channel.mute)
            | (u64::from(self.channel.solo) << 1)
            | (u64::from(self.source_enabled) << 2)
            | (u64::from(self.choke) << 3)
    }
    fn unpack(levels: u64, flags: u64) -> Self {
        Self {
            channel: Channel {
                gain: f32::from_bits(levels as u32),
                pan: f32::from_bits((levels >> 32) as u32),
                mute: flags & 1 != 0,
                solo: flags & 2 != 0,
            },
            source_enabled: flags & 4 != 0,
            choke: flags & 8 != 0,
        }
    }
}

struct Shared {
    sequence: AtomicU64,
    levels: AtomicU64,
    flags: AtomicU64,
}

pub struct TrackController {
    shared: Arc<Shared>,
    requested: TrackControls,
}

pub(super) struct Reader {
    shared: Arc<Shared>,
    applied: u64,
}

pub(super) fn channel(initial: TrackControls) -> (TrackController, Reader) {
    let shared = Arc::new(Shared {
        sequence: 0.into(),
        levels: initial.levels().into(),
        flags: initial.flags().into(),
    });
    (
        TrackController {
            shared: shared.clone(),
            requested: initial,
        },
        Reader { shared, applied: 0 },
    )
}

impl TrackController {
    /// Last accepted request. This is not an acknowledgment from the renderer.
    pub fn requested(&self) -> TrackControls {
        self.requested
    }

    /// Publish the complete state or leave the last valid request untouched.
    pub fn publish(&mut self, next: TrackControls) -> Result<(), InvalidControls> {
        if !next.channel.valid() {
            return Err(InvalidControls);
        }
        self.shared.sequence.fetch_add(1, SeqCst);
        self.shared.levels.store(next.levels(), SeqCst);
        self.shared.flags.store(next.flags(), SeqCst);
        self.shared.sequence.fetch_add(1, SeqCst);
        self.requested = next;
        Ok(())
    }
}

impl Reader {
    fn poll(&mut self) -> Option<TrackControls> {
        let version = self.shared.sequence.load(SeqCst);
        if version == self.applied || version & 1 != 0 {
            return None;
        }
        let levels = self.shared.levels.load(SeqCst);
        let flags = self.shared.flags.load(SeqCst);
        // If publication overlaps this read, retain the previous state and
        // try again at the next callback. Never spin on the producer.
        if version != self.shared.sequence.load(SeqCst) {
            return None;
        }
        self.applied = version;
        Some(TrackControls::unpack(levels, flags))
    }

    pub(super) fn apply(&mut self, track: &mut Track<'_>) {
        if let Some(state) = self.poll() {
            track.channel = state.channel;
            track.source_enabled = state.source_enabled;
            track.choke = state.choke;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Barrier;
    #[test]
    fn never_mix_levels_and_flags_from_different_edits() {
        let a = TrackControls::default();
        let b = TrackControls {
            channel: Channel {
                gain: 0.25,
                pan: -0.75,
                mute: true,
                solo: true,
            },
            source_enabled: true,
            choke: true,
        };
        let (mut tx, mut rx) = channel(a);
        let gate = Barrier::new(2);
        let mut last = a;
        std::thread::scope(|scope| {
            let writer = scope.spawn(|| {
                gate.wait();
                for i in 0..100_000 {
                    tx.publish(if i % 2 == 0 { a } else { b }).unwrap();
                }
            });
            gate.wait();
            for _ in 0..100_000 {
                if let Some(state) = rx.poll() {
                    assert!(state == a || state == b);
                    last = state;
                }
            }
            writer.join().unwrap();
        });
        assert_eq!(rx.poll().unwrap_or(last), b);
        assert_eq!(rx.poll(), None);
        tx.shared.sequence.fetch_add(1, SeqCst);
        tx.shared.levels.store(a.levels(), SeqCst);
        assert_eq!(rx.poll(), None);
    }
}
