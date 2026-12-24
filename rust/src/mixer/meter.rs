//! Coherent stereo peaks for one render writer and one UI reader.
use std::sync::{
    atomic::{AtomicU64, Ordering::Relaxed},
    Arc,
};

pub(super) struct Writer(Arc<AtomicU64>);

/// An independent interval meter. Move to the UI thread before rendering starts.
pub struct Meter(Arc<AtomicU64>);

pub(super) fn channel() -> (Writer, Meter) {
    let peaks = Arc::new(AtomicU64::new(0));
    (Writer(peaks.clone()), Meter(peaks))
}

fn pack([left, right]: [f32; 2]) -> u64 {
    u64::from(left.to_bits()) | (u64::from(right.to_bits()) << 32)
}
fn unpack(word: u64) -> [f32; 2] {
    [
        f32::from_bits(word as u32),
        f32::from_bits((word >> 32) as u32),
    ]
}

impl Writer {
    pub(super) fn publish(&mut self, peak: [f32; 2]) {
        let old = self.0.load(Relaxed);
        let [left, right] = unpack(old);
        let merged = pack([left.max(peak[0]), right.max(peak[1])]);
        // If the old value already covers both channels, this update can
        // linearize at the load. Only the reader can intervene, by clearing it.
        if old != merged
            && self
                .0
                .compare_exchange(old, merged, Relaxed, Relaxed)
                .is_err()
        {
            // That drain consumed the old interval. Publish only this block
            // into the new interval. The callback never retries.
            self.0.store(pack(peak), Relaxed);
        }
    }
}

impl Meter {
    /// Return both maxima for the same interval and reset them together.
    pub fn drain(&mut self) -> [f32; 2] {
        unpack(self.0.swap(0, Relaxed))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Barrier;

    #[test]
    fn racing_drains_keep_pairs_coherent_and_preserve_final_peak() {
        let (mut tx, mut rx) = channel();
        let start = Barrier::new(2);
        let mut largest = 0.;
        std::thread::scope(|scope| {
            let writer = scope.spawn(|| {
                start.wait();
                for i in 1..=100_000 {
                    let v = i as f32;
                    tx.publish([v, 2. * v]);
                }
            });
            start.wait();
            for _ in 0..100_000 {
                let [left, right] = rx.drain();
                assert_eq!(right, 2. * left);
                if left != 0. {
                    assert!(left > largest);
                    largest = left;
                }
            }
            writer.join().unwrap();
        });
        let [left, right] = rx.drain();
        assert_eq!(right, 2. * left);
        assert_eq!(largest.max(left), 100_000.);
        assert_eq!(rx.drain(), [0.; 2]);
    }
}
