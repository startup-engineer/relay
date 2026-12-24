use relay_engine::{transport, BeatClock};
use std::{path::Path, process::Command};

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
fn compare_native_transport_and_clock() {
    let exe = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target")
        .join(format!("reference-{}", std::process::id()));
    std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
    let status = Command::new("c++")
        .args(["-std=c++17", "tests/reference.cpp", "-o"])
        .arg(&exe)
        .status()
        .unwrap();
    assert!(status.success());
    let output = Command::new(&exe).output().unwrap();
    std::fs::remove_file(&exe).unwrap();
    assert!(output.status.success());
    let reference = String::from_utf8(output.stdout).unwrap();
    let mut expected = reference.lines();
    let (mut control, mut cursor) = transport();
    for i in 0..1024 {
        match i % 6 {
            0 => control.play(),
            2 => control.pause(),
            3 => {
                control.stop();
                control.play();
            }
            5 => assert!(control.set_tempo(30 + (i % 271) as u16)),
            _ => {}
        }
        let b = cursor.advance(1 + i % 512, 1000);
        let row = format!(
            "{} {} {} {} {} {}",
            b.start,
            b.running as u8,
            b.rewind as u8,
            b.bpm,
            control.position(),
            control.display_frame(1050, 0.5)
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
    assert_eq!(expected.next(), None);
}
