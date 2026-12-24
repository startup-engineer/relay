use relay_engine::{
    clip::Clip,
    mixer::{Mixer, Track},
    sampler::{Sampler, SliceMap},
    session::{
        midi::{Counts, Destination, Message, MAX_HELD},
        Session, MAX_LIVE,
    },
};

fn graph() -> Session<'static> {
    let (_, mut graph) = Session::new(48000., Mixer::default()).unwrap();
    for _ in 0..2 {
        let map = SliceMap::divide(64, 64, 1).unwrap();
        graph
            .add(
                Track::new(Sampler::new(&[[0.; 2]; 64], map, 0).unwrap()),
                Clip::compile(1, true, true, &[]).unwrap(),
            )
            .unwrap();
    }
    graph
}
fn press(target: Option<Destination>) -> Message {
    Message {
        source: 0,
        status: 0x91,
        key: 64,
        value: 80,
        offset: 0,
        target,
    }
}
fn send(graph: &mut Session<'_>, batch: &[Message]) {
    graph
        .render_midi(0, batch, false, &mut [[0.; 2]; 8])
        .unwrap();
}

#[test]
fn fifo_survives_switches_sources_channels_and_velocity_zero() {
    let mut s = graph();
    let a = press(s.destination(0));
    let b = press(s.destination(1));
    let other_source = Message { source: 1, ..b };
    let other_channel = Message { status: 0x92, ..b };
    send(&mut s, &[a, b, other_source, other_channel]);
    send(
        &mut s,
        &[
            Message {
                value: 0,
                ..other_source
            },
            Message { status: 0x81, ..b },
            Message { status: 0x82, ..a },
        ],
    );
    let stats = s.midi_stats();
    assert_eq!(stats.held, 1);
    assert_eq!(stats.counts[0], Counts { on: 1, off: 1 });
    assert_eq!(stats.counts[1], Counts { on: 3, off: 2 });
    // A physical key release must not gate a live sampler hit.
    assert_eq!(s.track(0).unwrap().state().voices, 1);
    assert_eq!(s.track(1).unwrap().state().voices, 3);
    let release = Message { value: 0, ..a };
    send(&mut s, &[release, release]);
    assert_eq!(s.midi_stats().held, 0);
    assert_eq!(s.midi_stats().unmatched, 1);
}

#[test]
fn stale_and_unarmed_presses_cannot_release_a_later_owner() {
    let stale = graph().destination(0);
    let mut s = graph();
    let current = press(s.destination(0));
    let release = Message {
        status: 0x81,
        ..current
    };
    send(
        &mut s,
        &[press(stale), press(None), current, release, release],
    );
    assert_eq!(s.midi_stats().held, 1);
    assert_eq!(s.midi_stats().counts[0], Counts { on: 1, off: 0 });
    assert_eq!(s.track(0).unwrap().state().voices, 1);
    send(&mut s, &[release]);
    assert_eq!(s.midi_stats().counts[0], Counts { on: 1, off: 1 });
}

#[test]
fn channel_stop_targets_prior_owners_at_the_requested_offset() {
    let mut s = graph();
    let a = Message {
        offset: 5,
        ..press(s.destination(0))
    };
    let b = Message {
        status: 0x92,
        ..press(s.destination(1))
    };
    send(&mut s, &[b, a]);
    assert_eq!(s.track(0).unwrap().state().cursor, 3);
    let stop = Message {
        status: 0xb1,
        key: 123,
        value: 0,
        target: None,
        ..a
    };
    send(&mut s, &[stop]);
    assert_eq!(s.track(0).unwrap().state().voices, 0);
    assert_eq!(s.track(1).unwrap().state().voices, 1);
    assert_eq!(s.midi_stats().held, 1);
    s.render_midi(0, &[], true, &mut [[0.; 2]; 8]).unwrap();
    assert_eq!(s.track(1).unwrap().state().voices, 0);
    assert_eq!(s.midi_stats().held, 0);
    assert_eq!(s.midi_stats().resets, 1);
}

#[test]
fn malformed_and_overloaded_blocks_reset_without_stuck_voices() {
    let mut s = graph();
    let a = press(s.destination(0));
    for bad in [
        vec![a; MAX_LIVE + 1],
        vec![a; MAX_HELD + 1],
        vec![Message { source: 64, ..a }],
        vec![Message { offset: 8, ..a }],
        vec![Message { offset: 2, ..a }, a],
    ] {
        send(&mut s, &[a]);
        assert_eq!(s.track(0).unwrap().state().voices, 1);
        send(&mut s, &bad);
        assert_eq!(s.track(0).unwrap().state().voices, 0);
        assert_eq!(s.midi_stats().held, 0);
    }
    assert_eq!(s.midi_stats().resets, 5);
    assert_eq!(s.midi_stats().drops, 5);
}

#[test]
fn rapid_repeats_are_paired_without_leaking_ownership() {
    let mut s = graph();
    let a = press(s.destination(0));
    let pair = [a, Message { value: 0, ..a }];
    let events = pair.repeat(100);
    for _ in 0..100 {
        send(&mut s, &events);
    }
    assert_eq!(
        s.midi_stats().counts[0],
        Counts {
            on: 10_000,
            off: 10_000
        }
    );
    assert_eq!(s.midi_stats().unmatched, 0);
    assert_eq!(s.midi_stats().held, 0);
    assert_eq!(s.midi_stats().resets, 0);
}
