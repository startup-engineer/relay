mod common;
use relay_engine::{clip::Event, sampler::*};

#[test]
fn cuts_must_define_distinct_frames_and_keys() {
    assert_eq!(
        SliceMap::divide(11, 48, 4).unwrap().boundaries(),
        [0, 3, 6, 8, 11]
    );
    assert!(SliceMap::divide(32, 96, 32).is_ok());
    assert!(SliceMap::divide(32, 97, 32).is_err());
    assert!(SliceMap::divide(3, 48, 4).is_err());
    for invalid in [0., 0.001, 1., f64::NAN, -1., f64::INFINITY] {
        assert!(SliceMap::new(32, 48, &[0., invalid, 1.]).is_err());
    }
    assert!(Sampler::new(&[[0.; 2]; 31], SliceMap::divide(32, 48, 1).unwrap(), 0).is_err());
}

#[test]
fn malformed_batches_leave_output_and_state_unchanged() {
    let mut sampler =
        Sampler::new(&[[0.; 2]; 32], SliceMap::divide(32, 48, 1).unwrap(), 0).unwrap();
    let mut output = [[1.; 2]; 2];
    let note = || {
        Hit::Live(Event {
            key: 48,
            velocity: 1,
            offset: 1,
        })
    };
    assert_eq!(
        sampler.render(&mut output, &[note(), Hit::Stop(0)], false),
        Err(Error::InvalidBlock)
    );
    assert_eq!(
        sampler.render(&mut output, &[note(), Hit::Stop(2)], false),
        Err(Error::InvalidBlock)
    );
    let overflow: Vec<_> = (0..=MAX_HITS).map(|_| note()).collect();
    assert_eq!(
        sampler.render(&mut output, &overflow, false),
        Err(Error::InvalidBlock)
    );
    assert_eq!(
        sampler.render(&mut output, &[], false).unwrap(),
        State::default()
    );
    assert_eq!(output, [[1.; 2]; 2]);
}

#[test]
fn live_hits_survive_sequenced_gate_and_release_tails_expire() {
    let mut sampler =
        Sampler::new(&[[0.; 2]; 32], SliceMap::divide(32, 48, 1).unwrap(), 4).unwrap();
    let event = |velocity, offset| Event {
        key: 48,
        velocity,
        offset,
    };
    let state = sampler
        .render(
            &mut [[0.; 2]; 3],
            &[
                Hit::Live(event(1, 0)),
                Hit::Sequence(event(1, 0)),
                Hit::Sequence(event(0, 2)),
            ],
            false,
        )
        .unwrap();
    assert_eq!(
        state,
        State {
            voices: 1,
            mask: 1,
            cursor: 3,
            tails: true
        }
    );
    let state = sampler.render(&mut [[0.; 2]; 3], &[], false).unwrap();
    assert_eq!(
        state,
        State {
            voices: 1,
            mask: 1,
            cursor: 6,
            tails: false
        }
    );
    assert_eq!(
        sampler
            .render(&mut [[0.; 2]; 1], &[Hit::Stop(0)], false)
            .unwrap(),
        State::default()
    );
}

#[test]
fn native_sampler_parity() {
    let reference = common::reference("sampler");
    let mut tokens = reference.split_whitespace();
    let source: [[f32; 2]; 128] =
        std::array::from_fn(|i| std::array::from_fn(|c| (((2 * i + c) % 13) as f32 - 6.) / 7.));
    let mut sampler = Sampler::new(&source, SliceMap::divide(128, 48, 4).unwrap(), 5).unwrap();
    let mut frames = 0;
    let mut peak_voices = 0;
    while let Some(n) = tokens.next() {
        let n: usize = n.parse().unwrap();
        let choke = tokens.next().unwrap() == "1";
        let mut hits = Vec::new();
        for offset in 0..n as u32 {
            let count: usize = tokens.next().unwrap().parse().unwrap();
            for _ in 0..count {
                let event = Event {
                    key: tokens.next().unwrap().parse().unwrap(),
                    velocity: tokens.next().unwrap().parse().unwrap(),
                    offset,
                };
                hits.push(if tokens.next().unwrap() == "1" {
                    Hit::Sequence(event)
                } else {
                    Hit::Live(event)
                });
            }
        }
        let mut output = vec![[0.; 2]; n];
        let state = sampler.render(&mut output, &hits, choke).unwrap();
        peak_voices = peak_voices.max(state.voices);
        assert_eq!(state.mask, tokens.next().unwrap().parse::<u32>().unwrap());
        assert_eq!(
            state.voices,
            tokens.next().unwrap().parse::<usize>().unwrap()
        );
        assert_eq!(
            state.cursor,
            tokens.next().unwrap().parse::<usize>().unwrap()
        );
        assert_eq!(
            state.voices == 0 && !state.tails,
            tokens.next().unwrap() == "1"
        );
        for frame in output {
            for value in frame {
                let expected: f32 = tokens.next().unwrap().parse().unwrap();
                assert!(
                    (value - expected).abs() < 1e-5,
                    "frame {frames}: {value} vs {expected}"
                );
            }
            frames += 1;
        }
    }
    assert_eq!(frames, 1024);
    assert_eq!(peak_voices, MAX_VOICES);
}

#[test]
#[cfg(target_os = "macos")]
fn native_source_end_pause_resume_and_rewind() {
    let reference = common::reference("loop");
    let mut expected = reference.split_whitespace();
    let mut sampler = Sampler::new(
        &[[1., -1.], [2., -2.], [3., -3.]],
        SliceMap::divide(3, 48, 1).unwrap(),
        0,
    )
    .unwrap();
    let (mut control, mut cursor) = relay_engine::transport();
    for i in 0..12 {
        match i {
            0 | 3 | 8 => control.play(),
            2 => control.pause(),
            7 => control.stop(),
            10 => {
                control.stop();
                control.play();
            }
            _ => {}
        }
        let n = if i == 0 { 5 } else { 11 };
        let block = cursor.advance(n, 0);
        let mut output = vec![[f32::NAN; 2]; n as usize];
        sampler
            .render_track(&block, i != 5, &mut output, &[], false)
            .unwrap();
        assert_eq!(
            sampler.source_cursor(),
            expected.next().unwrap().parse::<usize>().unwrap()
        );
        for value in output.into_iter().flatten() {
            assert_eq!(value, expected.next().unwrap().parse::<f32>().unwrap());
        }
    }
    assert!(expected.next().is_none());
}

#[test]
fn source_and_live_hit_have_independent_lifetimes() {
    let source = [[1., -1.]; 8];
    let mut sampler = Sampler::new(&source, SliceMap::divide(8, 48, 1).unwrap(), 0).unwrap();
    let (mut control, mut cursor) = relay_engine::transport();
    let mut output = [[0.; 2]; 2];
    control.play();
    sampler
        .render_track(
            &cursor.advance(2, 0),
            true,
            &mut output,
            &[Hit::Live(Event {
                key: 48,
                velocity: 127,
                offset: 0,
            })],
            true,
        )
        .unwrap();
    assert_eq!(output, [[2., -2.]; 2]);
    control.pause();
    sampler
        .render_track(&cursor.advance(2, 0), true, &mut output, &[], true)
        .unwrap();
    assert_eq!(output, source[..2]);
    assert_eq!(sampler.source_cursor(), 2);
    control.stop();
    let state = sampler
        .render_track(&cursor.advance(2, 0), true, &mut output, &[], true)
        .unwrap();
    assert_eq!(output, [[0.; 2]; 2]);
    assert_eq!(state, State::default());
    assert_eq!(sampler.source_cursor(), 0);
}

#[test]
fn borrowed_voice_survives_blocks_and_resets_only_on_valid_length_change() {
    let mut state = Playback::default();
    let map = SliceMap::divide(8, 48, 1).unwrap();
    let source = [[1., -1.]; 8];
    let mut block = state.bind(&source, &map, 0).unwrap();
    let hit = Hit::Replay(Event {
        key: 48,
        velocity: 127,
        offset: 0,
    });
    let mut first = [[0.; 2]; 2];
    assert_eq!(block.render(&mut first, &[hit], false).unwrap().cursor, 2);
    assert!(state.bind(&source[..4], &map, 0).is_err());
    let mut next = state.bind(&source, &map, 0).unwrap();
    let mut second = [[0.; 2]; 2];
    assert_eq!(next.render(&mut second, &[], false).unwrap().cursor, 4);
    assert_eq!(second, [[1., -1.]; 2]);
    let shorter = SliceMap::divide(4, 48, 1).unwrap();
    let mut resized = state.bind(&source[..4], &shorter, 0).unwrap();
    assert_eq!(resized.triggers().0, 0);
    assert_eq!(resized.render(&mut second, &[], false).unwrap().voices, 0);
}
