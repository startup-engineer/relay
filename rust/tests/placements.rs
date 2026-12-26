use relay_engine::clip::{place_notes, ClipError, Note};

#[test]
fn finite_source_trim_and_extension() {
    let note = Note {
        tick: 10,
        duration: 100,
        key: 42,
        velocity: 70,
    };
    let mut out = [note; 3];
    assert_eq!(place_notes(&[note], 1, 100, 10, &mut out), Ok(0));
    assert_eq!(place_notes(&[note], 1, 100, 7691, &mut out), Ok(3));
    assert_eq!(
        out.map(|n| (n.tick, n.duration)),
        [(110, 100), (3950, 100), (7790, 1)]
    );
    assert_eq!(
        place_notes(&[note], 1, 0, 4 * 3840, &mut out),
        Err(ClipError::TooManyNotes)
    );
    assert_eq!(
        place_notes(&[note], 1, u32::MAX, 1, &mut out),
        Err(ClipError::InvalidBars)
    );
    // Invalid source notes still fail even when playback trims them away.
    assert_eq!(
        place_notes(&[note, note], 1, 0, 1, &mut out),
        Err(ClipError::Overlap)
    );
}
