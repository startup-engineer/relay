use relay_engine::{BeatClock, BAR};

#[test]
fn song_preserves_audio_edges_and_rounded_tick_boundaries() {
    for rate in [44_100., 48_000., 96_000.] {
        let clock = BeatClock::new(rate, 137).unwrap();
        assert_eq!(clock.song_end(0, 0), (0, 0));
        for tick in [1, BAR, 137 * BAR, 347_103] {
            let frame = clock.frame(tick);
            assert_eq!(clock.song_end(frame - 1, tick), (frame, tick));
            assert_eq!(clock.song_end(frame, 0), (frame, tick));
            assert_eq!(clock.song_end(frame + 1, tick), (frame + 1, tick + 1));
        }
    }
}
