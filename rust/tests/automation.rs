use relay_engine::{
    automation::{Curve, Error, Point, Shape::*},
    BeatClock, Block, Plan, Window,
};

fn point(tick: u32, value: f64) -> Point {
    Point {
        tick,
        value,
        shape: Linear,
    }
}
fn plan(start: u64) -> Plan {
    Block {
        start,
        running: true,
        rewind: false,
        bpm: 120,
    }
    .into()
}
fn curve() -> Curve {
    Curve::new(
        vec![
            point(2, 0.),
            Point {
                shape: Hold,
                ..point(6, 1.)
            },
            point(8, 0.25),
        ],
        0.,
        1.,
    )
    .unwrap()
}

#[test]
fn endpoints_ramp_hold_and_seek() {
    let clock = BeatClock::new(48000., 120).unwrap();
    let mut out = [0.; 256];
    curve().render(clock, plan(0), &mut out);
    assert_eq!(
        [out[0], out[50], out[100], out[150], out[199], out[200], out[255]],
        [0., 0., 0.5, 1., 1., 0.25, 0.25]
    );
    let mut seek = [0.; 120];
    curve().render(clock, plan(93), &mut seek);
    assert_eq!(&seek, &out[93..213]);
    let mut paused = plan(100);
    paused.block.running = false;
    curve().render(clock, paused, &mut out);
    assert_eq!(out, [0.5; 256]);
}

#[test]
fn loop_splits_match_independent_seeks() {
    let clock = BeatClock::new(48000., 120).unwrap();
    let mut looped = plan(4144);
    looped.window = Window {
        start: 50,
        end: 4146,
    };
    let mut out = [0.; 8192];
    curve().render(clock, looped, &mut out);
    let mut cycle = [0.; 4096];
    curve().render(clock, plan(50), &mut cycle);
    assert_eq!(&out[..2], &[0.25; 2]);
    assert_eq!(out[2..4098], cycle);
    assert_eq!(out[4098..], cycle[..4094]);
}

#[test]
fn fractional_clock_and_dense_points_are_block_size_independent() {
    let clock = BeatClock::new(44100., 136).unwrap();
    let lane = Curve::new(
        (0..100000).map(|t| point(t, (t % 7) as f64 / 6.)).collect(),
        0.,
        1.,
    )
    .unwrap();
    let start = clock.frame(99000);
    let at = |frame| {
        let mut p = plan(frame);
        p.block.bpm = 136;
        p
    };
    let mut full = [0.; 8192];
    lane.render(clock, at(start), &mut full);
    let mut split = [0.; 8192];
    for (i, chunk) in split.chunks_mut(127).enumerate() {
        lane.render(clock, at(start + (127 * i) as u64), chunk);
    }
    assert_eq!(split, full);
    for p in &lane.points()[99000..99400] {
        assert_eq!(
            full[(clock.frame(p.tick.into()) - start) as usize],
            p.value as f32
        );
    }
}

#[test]
fn invalid_edits_are_rejected_before_playback() {
    let checked = |v| Curve::new(v, 0., 1.).unwrap_err();
    assert_eq!(checked(vec![]), Error::Empty);
    assert_eq!(checked(vec![point(2, 0.), point(2, 1.)]), Error::Order);
    assert_eq!(checked(vec![point(2, 0.), point(1, 1.)]), Error::Order);
    for v in [-1., 2., f64::NAN, f64::INFINITY] {
        assert_eq!(checked(vec![point(1, v)]), Error::Value);
    }
}

#[test]
fn colliding_moves_and_invalid_batches_preserve_original() {
    use relay_engine::automation::Edit::*;
    let old = curve();
    let moved = old
        .edited(&[
            Replace {
                tick: 6,
                point: point(10, 0.8),
            },
            Delete(8),
            Add(point(5, 0.3)),
        ])
        .unwrap();
    assert_eq!(
        moved.points(),
        &[point(2, 0.), point(5, 0.3), point(10, 0.8)]
    );
    assert_eq!(
        old.edited(&[Replace {
            tick: 6,
            point: point(8, 0.)
        }])
        .unwrap_err(),
        Error::Occupied
    );
    assert_eq!(
        old.edited(&[Delete(6), Delete(6)]).unwrap_err(),
        Error::Missing
    );
    assert_eq!(
        old.edited(&[Delete(2), Add(point(25, 1.5))]).unwrap_err(),
        Error::Value
    );
    assert_eq!(old.points(), curve().points());
}
