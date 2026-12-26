#[cfg(target_os = "macos")]
mod common;
use relay_engine::{
    clip::{Clip, Event, Note},
    mixer::{Error, Mixer, Track},
    sampler::{Sampler, SliceMap},
    session::{Session, MAX_LIVE},
    BAR,
};

fn track(source: &[[f32; 2]]) -> Track<'_> {
    let map = SliceMap::divide(source.len(), 0, 1).unwrap();
    Track::new(Sampler::new(source, map, 8).unwrap())
}

fn fixture() -> Clip {
    Clip::compile(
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
    .unwrap()
}

#[test]
#[cfg(target_os = "macos")]
fn native_callback_equivalence() {
    let reference = common::reference("session");
    let mut values = reference.split_whitespace();
    let source = vec![[1.; 2]; 8000];
    let (mut control, mut graph) = Session::new(8000., Mixer::default()).unwrap();
    control.set_tempo(300);
    let mut a = track(&source);
    a.channel.pan = -1.;
    a.channel.gain = 0.5;
    let mut b = track(&[[1., -1.], [2., -2.], [3., -3.]]);
    b.source_enabled = true;
    b.channel.pan = 1.;
    b.channel.gain = 0.5;
    let empty = || Clip::compile(1, true, true, &[]).unwrap();
    let mut edits = graph.add(a, fixture()).unwrap();
    graph.add(b, empty()).unwrap();
    for i in 0..11 {
        match i {
            0 | 2 | 9 => control.play(),
            1 => control.pause(),
            4 => edits.publish(&empty()),
            5 => edits.publish(&fixture()),
            6 => {
                control.stop();
                control.play();
            }
            7 => graph.channel_mut(0).unwrap().solo = true,
            8 => {
                graph.channel_mut(0).unwrap().solo = false;
                control.set_tempo(137);
            }
            10 => control.stop(),
            _ => {}
        }
        let mut out = vec![[0.; 2]; if i == 3 { 8192 } else { 17 }];
        let peak = graph.render(0, &[&[], &[]], &mut out).unwrap();
        assert_eq!(
            control.position(),
            values.next().unwrap().parse::<u64>().unwrap()
        );
        assert_eq!(peak, values.next().unwrap().parse::<f32>().unwrap());
        assert_eq!(
            graph.track(0).unwrap().state().voices,
            values.next().unwrap().parse::<usize>().unwrap()
        );
        for sample in out.into_iter().flatten() {
            assert!(
                (sample - values.next().unwrap().parse::<f32>().unwrap()).abs() < 1e-6,
                "block {i}"
            );
        }
    }
    assert!(values.next().is_none());
}

#[test]
fn validate_before_advancing_and_order_equal_offsets() {
    assert!(Session::new(7999., Mixer::default()).is_none());
    let (mut control, mut graph) = Session::new(8000., Mixer::default()).unwrap();
    let mut a = track(&[[1.; 2]; 64]);
    a.choke = true;
    a.channel.gain = 1.;
    graph.add(a, fixture()).unwrap();
    let live = Event {
        key: 0,
        velocity: 127,
        offset: 0,
    };
    let mut output = [[1.; 2]; 8];
    control.play();
    let overflow = vec![live; MAX_LIVE + 1];
    assert_eq!(
        graph.render(0, &[&overflow], &mut output),
        Err(Error::InvalidHits(0))
    );
    assert_eq!(control.position(), 0);
    assert_eq!(output, [[1.; 2]; 8]);
    graph.render(0, &[&[live]], &mut output).unwrap();
    // The live hit replaces the lower-velocity fixture at the identical offset.
    assert_eq!(output[0], [1. / 9.; 2]);
    assert_eq!(graph.track(0).unwrap().state().voices, 1);
}

#[test]
fn scratch_reuse_isolates_tracks_and_rejects_bad_final_lane_before_changes() {
    use relay_engine::mixer::TRACKS;
    let (mut control, mut graph) = Session::new(48000., Mixer::default()).unwrap();
    let mut publishers = Vec::new();
    for _ in 0..TRACKS {
        publishers.push(
            graph
                .add(
                    track(&[[0.; 2]; 64]),
                    Clip::compile(1, true, true, &[]).unwrap(),
                )
                .unwrap(),
        );
    }
    control.play();
    publishers[1].publish(&fixture());
    let event = Event {
        key: 0,
        velocity: 1,
        offset: 0,
    };
    let dense = [event; MAX_LIVE];
    let invalid = [Event {
        offset: 16,
        ..event
    }];
    let mut inputs: [&[Event]; TRACKS] = [&[]; TRACKS];
    inputs[0] = &dense;
    inputs[TRACKS - 1] = &invalid;
    let mut output = [[1.; 2]; 16];
    assert_eq!(
        graph.render(0, &inputs, &mut output),
        Err(Error::InvalidHits(TRACKS - 1))
    );
    assert_eq!(control.position(), 0);
    assert_eq!(output, [[1.; 2]; 16]);
    assert_eq!(graph.track(0).unwrap().state().voices, 0);
    inputs[TRACKS - 1] = &[];
    graph.render(0, &inputs, &mut output).unwrap();
    assert_eq!(
        graph.track(0).unwrap().state().voices,
        relay_engine::sampler::MAX_VOICES
    );
    assert_eq!(graph.track(1).unwrap().state().voices, 1);
    for i in 2..TRACKS {
        assert_eq!(graph.track(i).unwrap().state().voices, 0);
    }
    assert!(graph.track(TRACKS).is_none());
}

#[test]
fn remote_controls_take_effect_together_before_solo_and_after_preflight() {
    let (mut control, mut session) = Session::new(48000., Mixer::default()).unwrap();
    let empty = || Clip::compile(1, true, true, &[]).unwrap();
    let mut first = track(&[[1.; 2]; 4]);
    first.source_enabled = true;
    session.add(first, empty()).unwrap();
    session.add(track(&[[0.5; 2]; 4]), empty()).unwrap();
    let mut tx = session.take_controller(1).unwrap();
    assert!(session.take_controller(1).is_none());
    assert!(session.channel_mut(1).is_none());
    let mut next = tx.requested();
    next.channel.gain = 0.5;
    next.channel.pan = -0.5;
    next.channel.solo = true;
    next.choke = true;
    next.source_enabled = true;
    tx.publish(next).unwrap();
    let mut bad = next;
    bad.channel.gain = f32::NAN;
    assert!(tx.publish(bad).is_err());
    assert_eq!(tx.requested(), next);
    let mut output = [[0.; 2]; 4];
    control.play();
    let late = Event {
        key: 0,
        velocity: 1,
        offset: 4,
    };
    assert_eq!(
        session.render(0, &[&[], &[late]], &mut output),
        Err(Error::InvalidHits(1))
    );
    assert!(!session.track(1).unwrap().source_enabled);
    session.render(0, &[&[], &[]], &mut output).unwrap();
    assert_eq!(output, [[0.25, 0.125]; 4]);
    assert!(session.track(1).unwrap().choke);
    next.channel.mute = true;
    tx.publish(next).unwrap();
    drop(tx);
    session.render(0, &[&[], &[]], &mut output).unwrap();
    assert_eq!(output, [[0.; 2]; 4]);
}

#[test]
fn wrapped_session_outputs_every_source_frame_in_order() {
    let source = [[0.1; 2], [0.2; 2], [0.3; 2]].repeat(1400);
    let mut a = track(&source);
    a.source_enabled = true;
    a.channel.gain = 1.;
    let (mut control, mut session) = Session::new(48000., Mixer::default()).unwrap();
    session
        .add(a, Clip::compile(1, false, true, &[]).unwrap())
        .unwrap();
    let mut output = vec![[0.; 2]; 8192];
    assert!(control.set_loop(100, 4196));
    assert!(control.play_from(4193));
    session.render(20, &[&[]], &mut output).unwrap();
    for (index, frame) in output.iter().enumerate() {
        assert_eq!(*frame, source[100 + (4093 + index) % 4096]);
    }
    assert_eq!(control.position(), 4193);
}
