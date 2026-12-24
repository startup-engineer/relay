//! Offline timing probe. Run with cargo run --release --example publication_cost.
use relay_engine::{
    clip::{clip_channel, Clip, Note, MAX_NOTES},
    Block,
};
use std::{hint::black_box, time::Instant};

fn main() {
    let notes: [Note; MAX_NOTES] = std::array::from_fn(|i| Note {
        tick: i as u32,
        duration: 1,
        key: 0,
        velocity: 1,
    });
    let make = || Clip::compile(1, true, true, &notes).unwrap();
    let clip = make();
    let (mut tx, mut rx) = clip_channel(make());
    let block = Block {
        start: 0,
        running: true,
        rewind: true,
        bpm: 120,
    };
    for update in [false, true] {
        let mut times = [0u64; 10_000];
        for ns in &mut times {
            if update {
                tx.publish(&clip);
            }
            let start = Instant::now();
            let schedule = rx.begin(&block, 48000., false, |_| unreachable!());
            black_box(&schedule);
            *ns = start.elapsed().as_nanos() as u64;
        }
        times.sort_unstable();
        println!(
            "update={update}   median={} ns   p99={} ns   max={} ns",
            times[5000], times[9900], times[9999]
        );
    }
}
