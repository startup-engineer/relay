use relay_engine::{clip::*, transport, BeatClock, Block, BAR};
mod common;

#[test]
fn selected_start_resets_even_if_pause_and_restart_arrive_in_one_block() {
    let (mut control, mut cursor) = transport();
    for target in [169412, 169412, 0] {
        assert!(control.play_from(target));
        assert_eq!(control.position(), target);
        let block = cursor.advance(128, 0);
        assert!(block.running && block.rewind && block.start == target);
        control.pause();
    }
    assert!(!control.play_from(u64::MAX));
    assert_eq!(control.position(), 128);
    assert!(!cursor.advance(128, 0).running);
}

#[test]
fn invalid_tempo_never_interrupts_playback() {
    let (mut control, mut cursor) = transport();
    control.play();
    cursor.advance(256, 0);
    assert!(!control.set_tempo(29));
    assert!(!control.set_tempo(301));
    assert!(control.set_tempo(120));
    let block = cursor.advance(64, 0);
    assert!(block.running && !block.rewind && block.start == 256);
    assert_eq!(control.display_frame(1234, 1.0), 320.0);
    assert!(BeatClock::new(f64::NAN, 134).is_none());
    assert!(BeatClock::new(0.0, 134).is_none());
}

#[test]
fn compare_native_timing_and_scheduling() {
    let reference = common::reference("reference");
    let mut expected = reference.lines();
    let (mut control, mut cursor) = transport();
    for i in 0..1024 {
        match i % 6 {
            0 => control.play(),
            2 => control.pause(),
            3 => {
                if i % 12 == 3 {
                    control.stop();
                }
                control.play();
            }
            5 => assert!(control.set_tempo(30 + (i % 271) as u16)),
            _ => {}
        }
        let host = 1000 + 1024 * u64::from(i);
        let before = format!(
            "{} {} {}",
            control.mode() as u64,
            control.position(),
            control.display_frame(host, 0.5)
        );
        assert_eq!(before, expected.next().unwrap(), "before callback {i}");
        let b = cursor.advance(1 + i % 512, host);
        let row = format!(
            "{} {} {} {} {} {} {}",
            b.start,
            b.running as u8,
            b.rewind as u8,
            b.bpm,
            control.position(),
            control.display_frame(host + 50, 0.5),
            control.display_frame(host - 100, 0.5)
        );
        assert_eq!(row, expected.next().unwrap(), "callback {i}");
    }
    for rate in [8000., 44100., 48000., 192000.] {
        for bpm in [30, 134, 137, 300] {
            let c = BeatClock::new(rate, bpm).unwrap();
            for tick in [0, 1, 959, 960, 3840, 56789123] {
                let f = c.frame(tick);
                for frame in [f.saturating_sub(1), f, f + 1] {
                    let p = c.position(frame);
                    let row = format!(
                        "{} {} {} {} {} {}",
                        f,
                        c.lower(frame),
                        p.bar,
                        p.beat,
                        p.tick,
                        BeatClock::snap(tick, 120)
                    );
                    assert_eq!(
                        row,
                        expected.next().unwrap(),
                        "rate {rate}, BPM {bpm}, tick {tick}"
                    );
                }
            }
        }
    }
    for rate in [8000., 44100., 48000., 192000.] {
        let clock = BeatClock::new(rate, 137).unwrap();
        let mut player = ClipPlayer::new(Clip::compile(1, true, true, &[FIXTURE]).unwrap());
        let mut start = 0;
        let mut count = 0;
        let mut verify = |start: u64, event: Event| {
            let row = format!(
                "{} {} {} {}",
                start, event.key, event.velocity, event.offset
            );
            assert_eq!(row, expected.next().unwrap(), "rate {rate}");
            count += 1;
        };
        while start < clock.frame(8 * BAR) + 1 {
            let mut send = |e| verify(start, e);
            let mut schedule = player.begin(&block(start), rate, false, &mut send);
            schedule.until(23, &mut send);
            schedule.until(257, send);
            start += 257;
        }
        player.replace(Clip::compile(1, true, true, &[]).unwrap());
        let mut send = |e| verify(start, e);
        player
            .begin(&block(start), rate, false, &mut send)
            .until(257, send);
        assert_eq!(count, 18);
    }
    assert_eq!(expected.next(), None);
}

// The existing native tests/clip.cpp edge fixture. Only numeric events are compared.
const FIXTURE: Note = Note {
    tick: 0,
    duration: BAR as u32,
    key: 0,
    velocity: 1,
};

fn block(start: u64) -> Block {
    Block {
        start,
        running: true,
        rewind: false,
        bpm: 137,
    }
}

#[test]
fn clip_constraints() {
    for bars in [0, 17] {
        assert_eq!(
            Clip::compile(bars, true, true, &[]).err(),
            Some(ClipError::InvalidBars)
        );
    }
    assert_eq!(
        Clip::compile(1, true, true, &[FIXTURE; MAX_NOTES + 1]).err(),
        Some(ClipError::TooManyNotes)
    );
    for invalid in [
        Note {
            tick: u32::MAX,
            ..FIXTURE
        },
        Note {
            duration: 0,
            ..FIXTURE
        },
        Note {
            velocity: 0,
            ..FIXTURE
        },
        Note {
            velocity: 128,
            ..FIXTURE
        },
        Note {
            key: 128,
            ..FIXTURE
        },
    ] {
        assert_eq!(
            Clip::compile(1, true, true, &[invalid]).err(),
            Some(ClipError::InvalidNote)
        );
    }
    assert_eq!(
        Clip::compile(1, true, true, &[FIXTURE, FIXTURE]).err(),
        Some(ClipError::Overlap)
    );
    let mut capacity = [Note {
        duration: 1,
        ..FIXTURE
    }; MAX_NOTES];
    for (i, note) in capacity.iter_mut().rev().enumerate() {
        note.tick = i as u32;
    }
    assert!(Clip::compile(16, false, true, &capacity).is_ok());
}

#[test]
fn release_on_pause_panic_rewind_disable_and_replace() {
    for mode in ["pause", "panic", "rewind", "disable", "replace"] {
        let clip = |enabled| Clip::compile(1, true, enabled, &[FIXTURE]).unwrap();
        let mut player = ClipPlayer::new(clip(true));
        let mut events = Vec::new();
        let mut emit = |event| events.push(event);
        player
            .begin(&block(0), 48000., false, &mut emit)
            .until(1, &mut emit);
        if mode == "disable" || mode == "replace" {
            player.replace(clip(mode == "replace"));
        }
        let mut b = block(1);
        b.running = mode != "pause";
        b.rewind = mode == "rewind";
        player
            .begin(&b, 48000., mode == "panic", &mut emit)
            .until(1, &mut emit);
        player
            .begin(&block(2), 48000., false, &mut emit)
            .until(1, &mut emit);
        assert_eq!(
            events,
            [
                Event {
                    key: 0,
                    velocity: 1,
                    offset: 0
                },
                Event {
                    key: 0,
                    velocity: 0,
                    offset: 0
                }
            ],
            "{mode}"
        );
    }
}

#[test]
fn non_looping_release_at_exact_callback_boundary() {
    let mut player = ClipPlayer::new(Clip::compile(1, false, true, &[FIXTURE]).unwrap());
    let end = BeatClock::new(48000., 137).unwrap().frame(BAR);
    let mut events = Vec::new();
    let mut schedule = player.begin(&block(0), 48000., false, |_| panic!());
    schedule.until(0, |_| panic!());
    schedule.until(end as u32, |event| events.push(event));
    assert_eq!(
        events,
        [Event {
            key: 0,
            velocity: 1,
            offset: 0
        }]
    );
    events.clear();
    player
        .begin(&block(end), 48000., false, |_| panic!())
        .until(end as u32 + 1, |event| events.push(event));
    assert_eq!(
        events,
        [Event {
            key: 0,
            velocity: 0,
            offset: 0
        }]
    );
}

#[test]
fn pause_drains_last_block_and_resume_preserves_run_bounds() {
    let (mut control, mut cursor) = transport();
    control.play();
    cursor.advance(128, 1000);
    control.pause();
    cursor.advance(128, 1128);
    cursor.advance(128, 1256);
    assert_eq!(control.position(), 128);
    assert_eq!(control.display_frame(1040, 1.), 40.);
    assert_eq!(control.display_frame(1500, 1.), 128.);
    control.play();
    cursor.advance(128, 2000);
    assert_eq!(control.display_frame(1800, 1.), 128.);
    assert_eq!(control.display_frame(2040, 1.), 168.);
    cursor.advance(128, 2128);
    assert_eq!(control.display_frame(1800, 1.), 128.);
    assert_eq!(control.display_frame(2040, 1.), 168.);
    assert_eq!(control.display_frame(3000, 1.), 384.);
    control.stop();
    cursor.advance(128, 2256);
    assert_eq!(control.display_frame(2400, 1.), 0.);
    control.play();
    cursor.advance(128, 2500);
    assert_eq!(control.display_frame(2450, 1.), 0.);
    assert_eq!(control.display_frame(2540, 1.), 40.);
}

#[test]
fn pause_at_zero_is_distinct_from_stopped_and_each_stop_rewinds() {
    use relay_engine::Mode;
    let (mut control, mut cursor) = transport();
    assert_eq!(control.mode(), Mode::Stopped);
    control.pause();
    assert_eq!(control.mode(), Mode::Stopped);
    control.play();
    control.pause();
    assert_eq!(control.mode(), Mode::Paused);
    let block = cursor.advance(256, 1000);
    assert!(!block.running && !block.rewind);
    assert_eq!(control.position(), 0);
    for _ in 0..2 {
        control.stop();
        assert_eq!(control.mode(), Mode::Stopped);
        assert!(cursor.advance(256, 1100).rewind);
        assert!(!cursor.advance(256, 1200).rewind);
    }
}

#[test]
fn pending_stop_and_tempo_changes_hide_previous_presentation_immediately() {
    use relay_engine::Mode;
    for tempo_change in [false, true] {
        let (mut control, mut cursor) = transport();
        control.play();
        cursor.advance(256, 1000);
        control.pause();
        cursor.advance(256, 1256);
        control.play();
        cursor.advance(256, 1512);
        assert_eq!(control.display_frame(1511, 1.), 256.);
        if tempo_change {
            assert!(control.set_tempo(137));
        } else {
            control.stop();
        }
        assert_eq!(control.mode(), Mode::Stopped);
        assert_eq!(control.position(), 0);
        assert_eq!(control.display_frame(1511, 1.), 0.);
        control.play();
        assert_eq!(control.mode(), Mode::Playing);
        assert_eq!(control.position(), 0);
        assert_eq!(control.display_frame(1600, 1.), 0.);
        let block = cursor.advance(128, 1768);
        assert!(block.running && block.rewind);
        assert_eq!(block.start, 0);
        assert_eq!(control.position(), 128);
        assert_eq!(control.display_frame(1800, 1.), 32.);
    }
}

#[test]
fn resume_only_after_a_contiguous_drain_on_the_same_clock() {
    // At 48 kHz, tick 1 lands at sample 25 at 120 BPM, or 50 at 60 BPM.
    let make = |tick| {
        Clip::compile(
            1,
            false,
            true,
            &[Note {
                tick,
                duration: 1,
                key: 0,
                velocity: 1,
            }],
        )
        .unwrap()
    };
    let mut player = ClipPlayer::new(make(1));
    let mut run = |start, bpm, end| {
        let mut events = vec![];
        let mut send = |e: Event| events.push((e.offset, e.velocity));
        player
            .begin(
                &Block {
                    bpm,
                    ..block(start)
                },
                48000.,
                false,
                &mut send,
            )
            .until(end, &mut send);
        events
    };
    assert!(run(0, 120, 25).is_empty());
    assert_eq!(run(25, 120, 25), [(0, 1)]);
    assert_eq!(run(50, 120, 1), [(0, 0)]);
    assert!(run(0, 120, 5).is_empty());
    assert!(run(26, 120, 25).is_empty()); // Gap skips an unconsumed attack.
    assert!(run(0, 120, 40).contains(&(25, 1)));
    assert_eq!(run(40, 60, 11), [(10, 1)]); // New clock must seek again.
    player.replace(make(3));
    let mut events = vec![];
    let mut send = |e: Event| events.push((e.offset, e.velocity));
    player
        .begin(
            &Block {
                bpm: 120,
                ..block(51)
            },
            48000.,
            false,
            &mut send,
        )
        .until(25, &mut send);
    assert_eq!(events, [(0, 0), (24, 1)]);
}

#[test]
fn audition_loop_is_atomic_and_display_follows_presented_samples() {
    let (mut control, mut cursor) = transport();
    assert!(!control.set_loop(300, 299));
    assert!(!control.play_loop(300, 4395));
    assert!(!control.set_loop(300, u64::MAX));
    assert!(control.set_loop(300, 4396));
    assert!(!cursor.plan(128, 1000).block.running);
    control.play();
    let lead = cursor.plan(4300, 2000);
    assert_eq!(lead.block.start, 0);
    assert!(!lead.wrapped);
    assert!(!control.play_loop(0, 0));
    let cross = cursor.plan(128, 6300);
    assert_eq!(cross.block.start, 4300);
    assert_eq!(control.position(), 332);
    assert_eq!(control.display_frame(6395, 1.), 4395.);
    assert_eq!(control.display_frame(6396, 1.), 300.);
    assert_eq!(control.display_frame(7000, 1.), 332.);
    let next = cursor.plan(128, 6428);
    assert!(!next.block.rewind && !next.wrapped);
    assert_eq!(control.display_frame(6395, 1.), 4395.);
    control.pause();
    cursor.plan(256, 6556);
    assert_eq!(control.display_frame(6396, 1.), 300.);
    assert_eq!(control.position(), 460);
    assert!(control.play_loop(1000, 5096));
    assert_eq!(control.position(), 1000);
    let two = cursor.plan(8192, 10000);
    assert!(two.block.rewind && two.block.running);
    assert_eq!(control.display_frame(14095, 1.), 5095.);
    assert_eq!(control.display_frame(14096, 1.), 1000.);
    assert_eq!(control.position(), 1000);
    control.clear_loop();
    let after = cursor.plan(4096, 18192);
    assert!(after.wrapped && !after.block.rewind);
    assert_eq!(control.position(), 5096);
    assert!(control.set_loop(1000, 5096));
    assert!(control.seek(5096));
    assert_eq!(cursor.plan(200, 22288).block.start, 5096);
    assert_eq!(control.position(), 5296);
    control.stop();
    assert_eq!(cursor.advance(128, 22488).start, 0);
    assert_eq!(control.position(), 0);
    control.play();
    cursor.advance(5096, 22616);
    assert_eq!(control.position(), 1000);
}

#[test]
fn cold_media_defers_start_without_losing_a_seek_or_advancing_the_clock() {
    let (mut control, mut cursor) = transport();
    assert!(control.play_from(8193));
    for _ in 0..4 {
        let plan = cursor.plan_when(128, 0, |_| false);
        assert!(!plan.block.running);
        assert_eq!(control.position(), 8193);
    }
    assert!(control.play_from(4097));
    let first = cursor.plan_when(128, 0, |plan| plan.block.start == 4097);
    assert!(first.block.running && first.block.rewind);
    assert_eq!(control.position(), 4225);
    assert!(cursor.plan_when(128, 0, |_| unreachable!()).block.running);
    control.pause();
    assert!(!cursor.plan_when(128, 0, |_| unreachable!()).block.running);
    control.play();
    assert!(!cursor.plan_when(128, 0, |_| false).block.running);
    assert_eq!(control.position(), 4353);
    control.stop();
    assert_eq!(cursor.advance(128, 0).start, 0);
}
