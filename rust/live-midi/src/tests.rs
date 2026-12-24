use super::*;

#[test]
fn native_layout_and_clock() {
    use std::mem::size_of;
    assert_eq!(size_of::<Clock>(), 32);
    assert_eq!(size_of::<Event>(), 32);
    assert_eq!(size_of::<Delivery>(), 40);
    assert_eq!(MAX_LIVE, 2048);
    let mut clock = Clock::new(0.5);
    assert_eq!(relay_midi_start(&mut clock, 1000, 900, 64), 772);
    assert_eq!(relay_midi_start(&mut clock, 1128, 1040, 64), 900);
    assert_eq!(relay_midi_start(&mut clock, 0, 2000, 64), 1872);
}

#[test]
fn late_ties_and_rounded_boundary() {
    let mut q = Consumer::new();
    for (i, t) in [227, 101, 90, 101].into_iter().enumerate() {
        assert!(q.input.push(i as u32, t, u32::MAX, u64::MAX));
    }
    let out = q.dispatch(100, 0.5, 64);
    assert_eq!(out.len(), 3);
    for (d, (word, frame)) in out.iter().zip([(2, 0), (1, 1), (3, 1)]) {
        assert_eq!((d.event.word, d.frame), (word, frame));
        assert_eq!(d.event.source, u32::MAX);
        assert_eq!(d.event.target, u64::MAX);
    }
    let out = q.dispatch(228, 0.5, 64);
    assert_eq!(out.len(), 1);
    assert_eq!((out[0].event.word, out[0].frame), (0, 0));
}

#[test]
fn bounded_future_storage_and_discard() {
    let mut q = Consumer::new();
    let capacities = (q.pending.capacity(), q.ready.capacity());
    for _ in 0..8 {
        for i in 0..MAX_LIVE {
            assert!(q.input.push(i as u32, 5000, 0, 0));
        }
        assert!(q.dispatch(0, 1., 64).is_empty());
        assert!(!q.input.push(1, 0, 0, 0));
        let out = q.dispatch(5000, 1., 64);
        assert_eq!(out.len(), MAX_LIVE);
        assert!(out
            .iter()
            .enumerate()
            .all(|(i, d)| d.event.word as usize == i));
        assert_eq!(capacities, (q.pending.capacity(), q.ready.capacity()));
        assert!(q.input.push(1, 5000, 0, 0));
        assert!(q.dispatch(0, 1., 64).is_empty());
        assert!(q.input.push(2, 5000, 0, 0));
        q.discard();
        assert!(q.dispatch(5000, 1., 64).is_empty());
    }
}

#[test]
fn busy_writer_rejects_other_producers_without_stalling_dispatch() {
    let mut q = Consumer::new();
    assert!(q.input.push(1, 0, 0, 0));
    q.input.writing.store(true, Release);
    assert!(!q.input.push(2, 0, 0, 0));
    assert_eq!(q.dispatch(0, 1., 64).len(), 1);
    assert!(q.input.writing.load(Acquire));
    q.input.writing.store(false, Release);
    assert!(q.input.push(3, 0, 0, 0));
    assert_eq!(q.dispatch(0, 1., 64)[0].event.word, 3);
}
