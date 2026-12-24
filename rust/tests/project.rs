//! Explicitly opt in using a local, trusted sampler-only project.
#![cfg(target_os = "macos")]
mod common;
use relay_engine::{
    clip::{Clip, Note},
    mixer::{Channel, Mixer, Track},
    sampler::{Sampler, SliceMap},
    session::Session,
};

struct Pipe<'a>(&'a [u8]);
impl Pipe<'_> {
    fn take<const N: usize>(&mut self) -> [u8; N] {
        let (field, rest) = self.0.split_at(N);
        self.0 = rest;
        field.try_into().unwrap()
    }
    fn word(&mut self) -> u32 {
        u32::from_ne_bytes(self.take())
    }
    fn sample(&mut self) -> f32 {
        f32::from_ne_bytes(self.take())
    }
    fn flag(&mut self) -> bool {
        self.word() != 0
    }
}

#[test]
#[ignore = "requires RELAY_TEST_PROJECT pointing to a local sampler project"]
fn compare_project_through_first_wrap() {
    assert!(std::env::var_os("RELAY_TEST_PROJECT").is_some());
    compare("native desktop", &common::reference_bytes("project"));
    if let Some(exe) = std::env::var_os("RELAY_TEST_DESKTOP") {
        let output = std::process::Command::new(exe).output().unwrap();
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        compare("Rust desktop", &output.stdout);
    }
}

fn compare(backend: &str, data: &[u8]) {
    let mut pipe = Pipe(data);
    let rate = pipe.word();
    let bpm = pipe.word();
    let count = pipe.word() as usize;
    let mut sources = Vec::new();
    let mut settings = Vec::new();
    for _ in 0..count {
        let frames = pipe.word() as usize;
        sources.push(
            (0..frames)
                .map(|_| [pipe.sample(), pipe.sample()])
                .collect::<Vec<_>>(),
        );
        let root = pipe.word() as u8;
        let cuts: Vec<_> = (0..=pipe.word())
            .map(|_| f64::from_ne_bytes(pipe.take()))
            .collect();
        let map = SliceMap::new(frames, root, &cuts).unwrap();
        let channel = Channel {
            gain: pipe.sample(),
            pan: pipe.sample(),
            mute: pipe.flag(),
            solo: pipe.flag(),
        };
        let full_loop = pipe.flag();
        let choke = pipe.flag();
        let bars = pipe.word() as u8;
        let looping = pipe.flag();
        let enabled = pipe.flag();
        let notes: Vec<_> = (0..pipe.word())
            .map(|_| Note {
                tick: pipe.word(),
                duration: pipe.word(),
                key: pipe.word() as u8,
                velocity: pipe.word() as u8,
            })
            .collect();
        let clip = Clip::compile(bars, looping, enabled, &notes).unwrap();
        settings.push((map, channel, full_loop, choke, clip));
    }
    let (mut control, mut graph) = Session::new(rate.into(), Mixer::default()).unwrap();
    assert!(control.set_tempo(bpm as u16));
    for (source, (map, channel, full_loop, choke, clip)) in sources.iter().zip(settings) {
        let mut track = Track::new(Sampler::new(source, map, (rate / 1000) as u16).unwrap());
        track.channel = channel;
        track.full_loop = full_loop;
        track.choke = choke;
        graph.add(track, clip).unwrap();
    }
    let blocks = pipe.word() as usize;
    let frames = pipe.word() as usize;
    let mut output = vec![[0.; 2]; frames];
    let empty = vec![&[][..]; count];
    control.play();
    let mut worst = 0f32;
    let mut peak = 0f32;
    for _ in 0..blocks {
        let high = graph.render(0, &empty, &mut output).unwrap();
        let native = pipe.sample();
        assert!((high - native).abs() <= 1e-5);
        peak = peak.max(high);
        for channel in 0..2 {
            for frame in &output {
                let delta = (frame[channel] - pipe.sample()).abs();
                assert!(delta.is_finite());
                worst = worst.max(delta);
            }
        }
    }
    assert!(pipe.0.is_empty());
    println!(
        "{backend}, {count} tracks, {bpm} BPM, {rate} Hz, {} stereo frames, peak {peak}, max error {worst}",
        blocks * frames
    );
    assert!(worst <= 1e-5);
}
