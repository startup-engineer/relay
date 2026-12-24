mod common;
use relay_engine::{
    clip::Clip,
    mixer::{Mixer, Track},
    sampler::{Sampler, SliceMap},
    session::{Session, MAX_LIVE},
};

fn graph() -> Session<'static> {
    let (_, mut s) = Session::new(48000., Mixer::default()).unwrap();
    for _ in 0..4 {
        let source = &[[0.; 2]; 1024];
        let sampler = Sampler::new(source, SliceMap::divide(1024, 64, 1).unwrap(), 0).unwrap();
        s.add(
            Track::new(sampler),
            Clip::compile(1, true, true, &[]).unwrap(),
        )
        .unwrap();
    }
    s
}
const ON: u32 = 0x20914050;
const OFF: u32 = 0x20914000;

#[test]
fn match_native_lookback_and_reanchor() {
    let reference = common::reference("scheduling");
    let mut s = graph();
    let mut queue = s.midi_scheduler(31250, 3).unwrap();
    for line in reference.lines() {
        let mut fields = line.split_whitespace().map(|f| f.parse::<u64>().unwrap());
        let host = fields.next().unwrap();
        let now = fields.next().unwrap();
        let n = fields.next().unwrap() as usize;
        for i in 0..4 {
            queue.push(ON, fields.next().unwrap(), now, 0, s.destination(i));
        }
        s.render_scheduled(host, now, &mut queue, false, &mut [[0.; 2]; 128][..n])
            .unwrap();
        for _ in 0..4 {
            let i = fields.next().unwrap() as usize;
            let offset = fields.next().unwrap() as usize;
            assert_eq!(
                s.track(i).unwrap().state().cursor,
                n - offset,
                "host {host}, track {i}"
            );
        }
        assert_eq!(queue.pending(), 0);
    }
}

#[test]
fn timestamp_zero_uses_receipt_and_boundary_waits_for_next_callback() {
    let mut s = graph();
    assert!(s.midi_scheduler(0, 3).is_none());
    assert!(s.midi_scheduler(1, 0).is_none());
    let mut queue = s.midi_scheduler(31250, 3).unwrap();
    queue.push(ON, 2500, 2600, 0, s.destination(1));
    queue.push(ON, 0, 2310, 0, s.destination(0));
    queue.push(OFF, 2310, 2600, 0, s.destination(1));
    let mut out = [[0.; 2]; 100];
    s.render_scheduled(3000, 2500, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(queue.pending(), 1);
    assert_eq!(s.track(0).unwrap().state().cursor, 95);
    assert_eq!(s.midi_stats().held, 0);
    assert_eq!(s.midi_stats().unmatched, 0);
    assert_eq!(s.midi_stats().counts[0].off, 1);
    s.render_scheduled(3200, 2700, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(queue.pending(), 0);
    assert_eq!(s.track(1).unwrap().state().cursor, 100);
    assert_eq!(s.midi_stats().held, 1);
}

#[test]
fn overload_discards_future_events_and_panics_once() {
    let mut s = graph();
    let mut queue = s.midi_scheduler(31250, 3).unwrap();
    let mut out = [[0.; 2]; 100];
    queue.push(ON, 2400, 2400, 0, s.destination(0));
    s.render_scheduled(3000, 2500, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(s.midi_stats().held, 1);
    for _ in 0..MAX_LIVE {
        queue.push(OFF, 10000, 2500, 0, s.destination(0));
    }
    s.render_scheduled(3200, 2700, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(queue.pending(), MAX_LIVE);
    queue.push(ON, 3000, 3000, 0, s.destination(1));
    s.render_scheduled(3400, 2900, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(queue.pending(), 0);
    assert_eq!(s.midi_stats().held, 0);
    assert_eq!(s.midi_stats().resets, 1);
    assert_eq!(s.midi_stats().drops, 1);
    s.render_scheduled(3600, 3100, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(s.midi_stats().resets, 1);
}

#[test]
fn held_overflow_clears_queued_future_input() {
    let mut s = graph();
    let mut queue = s.midi_scheduler(31250, 3).unwrap();
    queue.push(ON, 2600, 2500, 0, s.destination(1));
    for _ in 0..=relay_engine::session::midi::MAX_HELD {
        queue.push(ON, 2400, 2500, 0, s.destination(0));
    }
    let mut out = [[0.; 2]; 100];
    s.render_scheduled(3000, 2500, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(s.midi_stats().resets, 1);
    assert_eq!(queue.pending(), 0);
    s.render_scheduled(3200, 2700, &mut queue, false, &mut out)
        .unwrap();
    assert_eq!(s.midi_stats().held, 0);
    assert_eq!(s.track(1).unwrap().state().voices, 0);
}
