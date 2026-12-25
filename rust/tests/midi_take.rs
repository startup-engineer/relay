use relay_engine::{
    clip::Clip,
    midi_take::{MidiTake, MAX_EVENTS, MAX_NOTES},
    BeatClock,
};

fn perform(messages: &[(u64, u32, u32)], end: u64) -> MidiTake {
    let mut take = MidiTake::new(48_000., 120, 0).unwrap();
    for &(tick, source, word) in messages {
        take.push(25 * tick, source, word);
    }
    assert!(take.finish(25 * end));
    assert!(Clip::compile(1, false, true, take.notes()).is_ok());
    take
}
fn notes(take: &MidiTake) -> Vec<(u32, u32, u8, u8)> {
    take.notes()
        .iter()
        .map(|n| (n.tick, n.duration, n.key, n.velocity))
        .collect()
}

#[test]
fn unquantized_fractional_clock_after_long_seek_and_stop() {
    for rate in [8000., 44100., 48000., 192000.] {
        let clock = BeatClock::new(rate, 137).unwrap();
        let mut take = MidiTake::new(rate, 137, 0).unwrap();
        let start = 70_815_337_u64;
        let frame = |tick| clock.frame(start + tick);
        take.begin_frame(frame(0));
        take.push(frame(3), 0, 0x903c45);
        take.push(frame(259), 0, 0x903c00);
        take.push(frame(403), 5, 0x913f37);
        take.push(frame(520), 5, 0x914037);
        assert_eq!(take.count(), 3);
        assert!(take.finish(frame(520)));
        assert_eq!(take.start_tick(), start as u32);
        assert_eq!(notes(&take), [(3, 256, 60, 69), (403, 117, 63, 55)]);
        assert!(!take.finish(frame(520)));
    }
}

#[test]
fn source_and_channel_fifo_pairing_and_trim_at_retrigger() {
    let t = perform(
        &[
            (0, 1, 0x803c00), // press predates recording
            (1, 1, 0x903c30),
            (2, 1, 0x903c40),
            (3, 1, 0x803c00),
            (4, 1, 0x813c00), // unrelated channel
            (5, 2, 0x803c00), // unrelated source
            (6, 1, 0x803c00),
            (7, 1, 0x913c40),
            (8, 1, 0x803c00),
            (9, 1, 0x913c00),
        ],
        12,
    );
    assert_eq!(notes(&t), [(1, 1, 60, 48), (2, 4, 60, 64), (7, 2, 60, 64)]);
    assert_eq!(t.trimmed(), 1);
}

#[test]
fn sustain_is_local_to_pedal_owner_and_baked_into_note_lengths() {
    let t = perform(
        &[
            (0, 2, 0xb0407f),
            (1, 2, 0x903c60),
            (1, 3, 0x903d50),
            (1, 2, 0x913e40),
            (2, 2, 0x903c00),
            (2, 3, 0x903d00),
            (2, 2, 0x813e00),
            (3, 2, 0x903f50),
            (4, 3, 0xb04000),
            (5, 2, 0xb04000),
            (7, 2, 0x803f00),
        ],
        10,
    );
    assert_eq!(
        notes(&t),
        [
            (1, 4, 60, 96),
            (1, 1, 61, 80),
            (1, 1, 62, 64),
            (3, 4, 63, 80)
        ]
    );
}

#[test]
fn panic_replug_and_controllers_release_owned_keys_only() {
    let mut t = MidiTake::new(48000., 120, 0).unwrap();
    t.push(0, 63, 0xb0407f);
    t.push(0, 63, 0x903c40);
    t.push(0, 0, 0x903d40);
    t.push(25, 63, 0x903c00);
    t.disconnect(50, 1 << 63);
    t.push(50, 127, 0x903c45); // next generation
    t.push(75, 127, 0x903c00);
    t.disconnect(100, u64::MAX);
    t.push(125, 1, 0xb0407f);
    t.push(125, 1, 0x903e41);
    t.push(125, 1, 0x903f37);
    t.push(150, 1, 0x803e00);
    t.push(175, 1, 0xb07900);
    t.push(200, 1, 0xb07b00);
    assert!(t.finish(250));
    assert_eq!(
        notes(&t),
        [
            (0, 2, 60, 64),
            (0, 4, 61, 64),
            (2, 1, 60, 69),
            (5, 2, 62, 65),
            (5, 3, 63, 55)
        ]
    );
}

#[test]
fn coincident_strikes_merge_and_subtick_attacks_remain_playable() {
    let mut t = MidiTake::new(48000., 120, 0).unwrap();
    t.push(0, 1, 0x903c30);
    t.push(2, 2, 0x903c40);
    t.push(20, 2, 0x803c00);
    t.push(60, 1, 0x803c00);
    t.push(99, 1, 0x903d41);
    assert!(t.finish(100));
    assert_eq!(t.merged(), 1);
    assert_eq!(notes(&t), [(0, 2, 60, 64), (3, 1, 61, 65)]);
}

#[test]
fn invalid_clock_regression_and_capacity_reject_without_partial_results() {
    assert!(MidiTake::new(f64::NAN, 120, 0).is_none());
    assert!(MidiTake::new(48000., 120, u64::MAX).is_none());
    for (n, word) in [(MAX_NOTES, 0x903c30), (MAX_EVENTS, 0xb04000)] {
        let mut t = MidiTake::new(48000., 120, 0).unwrap();
        for i in 0..n {
            t.push(i as u64, 0, word);
        }
        assert!(!t.overflow());
        t.push(n as u64, 0, word);
        assert!(t.overflow());
        assert!(!t.finish(n as u64 + 1));
        assert!(t.notes().is_empty());
    }
    let mut t = MidiTake::new(48000., 120, 100).unwrap();
    t.push(150, 1, 0x903c40);
    t.push(145, 1, 0x803c00);
    assert!(!t.finish(200));
}

#[test]
fn fractional_wraps_keep_absolute_tick_boundaries_for_thousands_of_laps() {
    let clock = BeatClock::new(44100., 137).unwrap();
    let mut t = MidiTake::new(44100., 137, 0).unwrap();
    let (start, end, width) = (777, 4211, 4211 - 777);
    let period = clock.frame(end) - clock.frame(start);
    assert!(t.set_loop(start as u32, end as u32));
    t.begin_frame(clock.frame(start + 120));
    for lap in 0..4000 {
        t.push(clock.frame(start + 360) + lap * period, 0, 0x903c60);
        t.push(clock.frame(start + 611) + lap * period, 0, 0x803c00);
    }
    assert!(t.finish(clock.frame(start) + period * 4000));
    assert_eq!(t.start_tick(), 897);
    assert_eq!(t.passes(), 4000);
    assert_eq!(t.length_ticks(), (width * 4000 - 120) as u32);
    for (lap, note) in t.notes().iter().enumerate() {
        assert_eq!(note.tick, lap as u32 * width as u32 + 240);
        assert_eq!(note.duration, 251);
    }
}

#[test]
fn loop_tape_carries_physical_notes_and_pedal_across_edges() {
    let mut t = MidiTake::new(48000., 120, 0).unwrap();
    assert!(t.set_loop(240, 480));
    t.begin_frame(25 * 450);
    t.push(25 * 455, 0, 0x903c50);
    t.push(25 * 460, 0, 0xb0407f);
    t.push(25 * 479, 0, 0x803c00);
    t.push(25 * 480 - 1, 1, 0x903d50);
    t.push(25 * 480, 1, 0x803d00);
    t.push(25 * 480, 1, 0x903d58);
    t.disconnect(25 * 489, 1 << 1);
    t.push(25 * 730, 0, 0xb04000);
    assert!(t.finish(25 * 750));
    assert_eq!((t.passes(), t.length_ticks()), (3, 300));
    assert_eq!(
        notes(&t),
        [(5, 275, 60, 80), (29, 1, 61, 80), (30, 9, 61, 88)]
    );
}

#[test]
fn pass_counts_include_silence_and_only_visited_intervals() {
    for (end, passes, length) in [
        (0, 0, 0),
        (12000, 1, 480),
        (12001, 2, 481),
        (18000, 2, 720),
        (18001, 3, 721),
    ] {
        let mut t = MidiTake::new(48000., 120, 0).unwrap();
        assert!(t.set_loop(240, 480));
        assert!(t.finish(end));
        assert_eq!((t.passes(), t.length_ticks()), (passes, length));
        assert!(t.notes().is_empty());
    }
}

#[test]
fn reject_bad_windows_and_clock_changes() {
    use relay_engine::{Block, Plan, Window};
    let mut t = MidiTake::new(48000., 120, 0).unwrap();
    assert!(!t.set_loop(480, 480));
    assert!(!t.set_loop(480, 240));
    assert!(!t.set_loop(0, 120));
    assert!(t.set_loop(240, 480));
    let mut plan = Plan {
        block: Block {
            start: 6000,
            running: true,
            bpm: 120,
            rewind: false,
        },
        window: Window {
            start: 6000,
            end: 12000,
        },
        wrapped: true,
    };
    assert_eq!(t.block_pass(plan, 12000, 6000), Some(2));
    assert_eq!(t.block_pass(plan, 12000, 6001), Some(3));
    assert_eq!(t.block_pass(plan, 12001, 128), None);
    plan.block.bpm = 121;
    assert_eq!(t.block_pass(plan, 12000, 128), None);
    plan.block.bpm = 120;
    plan.window = Window::default();
    assert_eq!(t.block_pass(plan, 12000, 128), None);
    t.push(0, 0, 0x903c50);
    assert!(!t.set_loop(0, 240));
    assert!(!t.finish(u64::MAX));
    assert!(t.overflow() && t.notes().is_empty());
}
