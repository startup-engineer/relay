#[cfg(target_os = "macos")]
mod common;
use relay_engine::{
    clip::Event,
    mixer::*,
    sampler::{Hit, Sampler, SliceMap},
    transport,
};

fn track(source: &[[f32; 2]]) -> Track<'_> {
    let map = SliceMap::divide(source.len(), 48, 1).unwrap();
    Track::new(Sampler::new(source, map, 0).unwrap())
}

#[test]
#[cfg(target_os = "macos")]
fn compare_native_mix_and_meter_drain() {
    let expected = common::reference("mixer");
    let mut values = expected
        .split_whitespace()
        .map(|s| s.parse::<f32>().unwrap());
    let mut mixer = Mixer::default();
    let source = [[-1., 0.], [0., 0.5], [1., 1.]].repeat(19);
    let mut tracks: [Track; TRACKS] = std::array::from_fn(|_| track(&source));
    let (mut control, mut cursor) = transport();
    control.play();
    for b in 0..8 {
        for (i, track) in tracks.iter_mut().enumerate() {
            track.source_enabled = true;
            track.channel = Channel {
                gain: (i % 5) as f32 / 4.,
                pan: ((i % 9) as f32 - 4.) / 4.,
                mute: b == 2 || (b == 3 && i % 2 == 0),
                solo: b >= 3 && i % (b + 1) == 0,
            };
        }
        let mut output = [[f32::NAN; 2]; 7];
        let high = mixer
            .render(
                &cursor.advance(7, 0),
                &mut tracks,
                &[&[] as &[Hit]; TRACKS],
                &mut output,
            )
            .unwrap();
        if b == 0 {
            assert!(high > 1.);
        }
        for t in &mut tracks {
            assert_eq!(t.block_peak(), values.next().unwrap());
            if b % 2 == 1 {
                assert_eq!(
                    t.drain_peaks(),
                    [values.next().unwrap(), values.next().unwrap()]
                );
                assert_eq!(t.drain_peaks(), [0.; 2]);
            }
        }
        for sample in output.into_iter().flatten() {
            assert_eq!(sample, values.next().unwrap());
        }
        assert_eq!(high, values.next().unwrap());
    }
    assert!(values.next().is_none());
}

#[test]
fn muted_voices_advance_and_stop_is_local() {
    let mut mixer = Mixer::default();
    let mut tracks = [track(&[[0.5; 2]; 8]), track(&[[0.5; 2]; 8])];
    tracks[0].channel.mute = true;
    let (_, mut cursor) = transport();
    let hit = [Hit::Live(Event {
        key: 48,
        velocity: 127,
        offset: 0,
    })];
    let mut output = [[0.; 2]; 2];
    mixer
        .render(
            &cursor.advance(2, 0),
            &mut tracks,
            &[&hit, &hit],
            &mut output,
        )
        .unwrap();
    assert_eq!(output, [[0.3; 2]; 2]);
    assert_eq!(tracks[0].state().cursor, 2);
    tracks[0].channel.mute = false;
    mixer
        .render(
            &cursor.advance(2, 0),
            &mut tracks,
            &[&[], &[Hit::Stop(0)]],
            &mut output,
        )
        .unwrap();
    assert_eq!(output, [[0.3; 2]; 2]);
    assert_eq!(tracks[0].state().cursor, 4);
    assert_eq!(tracks[1].state().voices, 0);
}

#[test]
fn reject_invalid_batches_before_mix_and_clear_empty_sessions() {
    let mut mixer = Mixer::default();
    let mut tracks = [track(&[[0.; 2]; 8]), track(&[[0.; 2]; 8])];
    let (_, mut cursor) = transport();
    let block = cursor.advance(2, 0);
    let hit = [Hit::Live(Event {
        key: 48,
        velocity: 127,
        offset: 0,
    })];
    let mut output = [[1.; 2]; 2];
    assert_eq!(
        mixer.render(&block, &mut tracks, &[&hit, &[Hit::Stop(2)]], &mut output),
        Err(Error::InvalidHits(1))
    );
    tracks[1].channel.gain = f32::NAN;
    assert_eq!(
        mixer.render(&block, &mut tracks, &[&hit, &[]], &mut output),
        Err(Error::InvalidChannel(1))
    );
    assert_eq!(tracks[0].state().voices, 0);
    assert_eq!(output, [[1.; 2]; 2]);
    let mut excess: Vec<_> = (0..=TRACKS).map(|_| track(&[[0.; 2]])).collect();
    assert_eq!(
        mixer.render(
            &block,
            &mut excess,
            &[&[] as &[Hit]; TRACKS + 1],
            &mut output
        ),
        Err(Error::Capacity)
    );
    assert_eq!(mixer.render(&block, &mut [], &[], &mut output), Ok(0.));
    assert_eq!(output, [[0.; 2]; 2]);
}

#[test]
fn track_and_master_meters_drain_independently_across_threads() {
    let (mut mixer, mut master) = Mixer::metered();
    let (track, mut display) = Track::metered(
        Sampler::new(
            &[[1., -0.25], [-0.5, 1.]],
            SliceMap::divide(2, 48, 1).unwrap(),
            0,
        )
        .unwrap(),
    );
    let mut tracks = [track];
    tracks[0].source_enabled = true;
    tracks[0].channel.gain = 1.;
    tracks[0].channel.pan = 0.25;
    let (mut control, mut cursor) = transport();
    control.play();
    std::thread::scope(|scope| {
        scope.spawn(|| {
            let mut out = [[0.; 2]];
            let hit = [Hit::Live(Event {
                key: 48,
                velocity: 127,
                offset: 0,
            })];
            mixer
                .render(&cursor.advance(1, 0), &mut tracks, &[&hit], &mut out)
                .unwrap();
            assert_eq!(out, [[1., -0.5]]);
            assert_eq!(tracks[0].drain_peaks(), [1.5, 0.5]);
            mixer
                .render(&cursor.advance(1, 0), &mut tracks, &[&[]], &mut out)
                .unwrap();
            assert_eq!(out, [[-0.75, 1.]]);
            assert_eq!(tracks[0].drain_peaks(), [0.75, 2.]);
        });
    });
    assert_eq!(display.drain(), [1.5, 2.]);
    assert_eq!(display.drain(), [0.; 2]);
    assert_eq!(master.drain(), [1.5, 2.]);
    tracks[0].channel.mute = true;
    mixer
        .render(&cursor.advance(1, 0), &mut tracks, &[&[]], &mut [[0.; 2]])
        .unwrap();
    assert_eq!(display.drain(), [0.; 2]);
    assert_eq!(master.drain(), [0.; 2]);
}
