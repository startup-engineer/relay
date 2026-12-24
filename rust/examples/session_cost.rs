//! Offline scheduling and mixer timing under live event load.
use relay_engine::{
    clip::{Clip, Event},
    mixer::{Mixer, Track, TRACKS},
    sampler::{Hit, Sampler, SliceMap, MAX_HITS},
    session::Session,
};
use std::{hint::black_box, time::Instant};

fn main() {
    const FRAMES: usize = 128;
    let (mut transport, mut session) = Session::new(48000., Mixer::default()).unwrap();
    let silence = [[0.; 2]; 512];
    for _ in 0..TRACKS {
        let sampler = Sampler::new(&silence, SliceMap::divide(512, 48, 1).unwrap(), 48).unwrap();
        session
            .add(
                Track::new(sampler),
                Clip::compile(1, true, true, &[]).unwrap(),
            )
            .unwrap();
    }
    let mut output = [[0.; 2]; FRAMES];
    transport.play();
    println!(
        "one MAX_HITS buffer = {} bytes",
        MAX_HITS * std::mem::size_of::<Hit>()
    );
    for count in [0, 4, 32] {
        let hits: Vec<_> = (0..count)
            .map(|i| Event {
                key: 48,
                velocity: 1,
                offset: i,
            })
            .collect();
        let live = [hits.as_slice(); TRACKS];
        let mut times = [0; 1000];
        for ns in &mut times {
            let start = Instant::now();
            black_box(session.render(0, &live, &mut output).unwrap());
            black_box(&output);
            *ns = start.elapsed().as_nanos();
        }
        times.sort_unstable();
        println!(
            "{TRACKS} tracks, {count} events per track, {FRAMES} frames: median {} ns, p99 {} ns",
            times[500], times[990]
        );
    }
}
