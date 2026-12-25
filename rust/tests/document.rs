use relay_engine::{
    clip::Note,
    mixer::TRACKS,
    project::{Device, Error, Pattern, Project, Track},
};

fn sample(id: usize) -> Track {
    Track {
        inserts: Vec::new(),
        id: id.to_string(),
        name: "音".into(),
        source: "fixture.wav".into(),
        gain: 0.123456789,
        pan: -1.,
        solo: false,
        mute: false,
        clip: None,
        device: Device::Sample {
            root: 126,
            cuts: vec![0., 0.25, 1.],
            looping: false,
            choke: true,
        },
    }
}

#[test]
fn identity_selection_and_limits() {
    let mut p = Project::default();
    assert_eq!(p.selected(), None);
    assert_eq!(p.bpm(), 120);
    for i in 0..TRACKS {
        p.append(sample(i)).unwrap();
    }
    assert_eq!(p.append(sample(TRACKS)), Err(Error::Capacity));
    p.select(0).unwrap();
    p.move_track(0, TRACKS - 1).unwrap();
    assert_eq!(p.selected(), Some(TRACKS - 1));
    p.remove(0).unwrap();
    assert_eq!(p.selected(), Some(TRACKS - 2));
    p.remove(TRACKS - 2).unwrap();
    assert_eq!(p.selected(), Some(0));
    assert_eq!(p.tracks()[0].id, "2");
    while !p.tracks().is_empty() {
        p.remove(0).unwrap();
    }
    assert_eq!(p.selected(), None);
}

#[test]
fn failed_edits_preserve_document() {
    let mut p = Project::default();
    p.set_tempo(136).unwrap();
    p.append(sample(1)).unwrap();
    assert_eq!(p.append(sample(1)), Err(Error::Identity));
    assert_eq!(p.set_tempo(301), Err(Error::Tempo));
    assert_eq!(p.move_track(0, 1), Err(Error::Index));
    assert_eq!(p.select(1), Err(Error::Index));
    assert_eq!(p.remove(1), Err(Error::Index));
    let mut t = sample(1);
    t.name = "rejected".into();
    t.pan = f64::NAN;
    assert_eq!(p.replace(0, t), Err(Error::Mix));
    assert_eq!(p.replace(0, sample(2)), Err(Error::Identity));
    let mut t = sample(1);
    t.device = Device::Instrument;
    assert_eq!(p.replace(0, t), Err(Error::Identity));
    assert_eq!(p.selected(), Some(0));
    assert_eq!(p.bpm(), 136);
    assert_eq!(p.tracks()[0].name, "音");
    assert_eq!(p.tracks()[0].gain, 0.123456789);
}

#[test]
fn validate_cuts_and_patterns() {
    let mut p = Project::default();
    for cuts in [
        vec![],
        vec![0., 0., 1.],
        vec![0., f64::NAN, 1.],
        vec![0., 0.1, 0.2, 1.],
    ] {
        let mut t = sample(1);
        if let Device::Sample { cuts: edges, .. } = &mut t.device {
            *edges = cuts;
        }
        assert_eq!(p.append(t), Err(Error::Mapping));
    }
    let mut t = sample(1);
    let note = Note {
        tick: 0,
        duration: 1,
        key: 60,
        velocity: 1,
    };
    t.clip = Some(Pattern {
        bars: 1,
        looping: true,
        enabled: true,
        notes: [note, note].into(),
    });
    assert_eq!(p.append(t.clone()), Err(Error::Clip));
    t.clip.as_mut().unwrap().notes = [note].into();
    p.append(t).unwrap();
    let notes = p.tracks()[0].clip.as_ref().unwrap().notes.as_ptr();
    let draft = p.clone();
    assert_eq!(
        draft.tracks()[0].clip.as_ref().unwrap().notes.as_ptr(),
        notes
    );
    let mut edit = sample(1);
    edit.pan = 2.;
    assert_eq!(p.replace_settings(0, edit.clone()), Err(Error::Mix));
    edit.pan = 0.5;
    p.replace_settings(0, edit).unwrap();
    assert_eq!(p.tracks()[0].pan, 0.5);
    let kept = &p.tracks()[0].clip.as_ref().unwrap().notes;
    assert_eq!(kept.len(), 1);
    assert_eq!(kept.as_ptr(), notes);
    p.replace(0, sample(1)).unwrap();
    assert!(p.tracks()[0].clip.is_none());
}

#[test]
fn automation_follows_return_and_insert_ids() {
    use relay_engine::{automation::Target, project::Insert};
    let mut p = Project::default();
    let mut source = sample(1);
    let fx = Insert {
        id: [1; 16],
        kind: u32::from_be_bytes(*b"aufx"),
        subtype: 2,
        manufacturer: 3,
        bypass: false,
    };
    source.inserts = vec![fx, Insert { id: [2; 16], ..fx }];
    let mut bus = sample(2);
    bus.device = Device::Return;
    p.append(source.clone()).unwrap();
    p.append(bus).unwrap();
    let send = Target::Send {
        return_id: "2".into(),
    };
    let filter = Target::Insert {
        device_id: fx.id,
        parameter: 7,
    };
    assert!(!send.exists(&p, "2"));
    assert!(!filter.exists(&p, "2"));
    assert!(!Target::Instrument { parameter: 7 }.exists(&p, "1"));
    p.move_track(1, 0).unwrap();
    source.inserts.reverse();
    p.replace(1, source.clone()).unwrap();
    assert!(send.exists(&p, "1") && filter.exists(&p, "1"));
    source.inserts.pop();
    p.replace(1, source).unwrap();
    p.remove(0).unwrap();
    assert!(!send.exists(&p, "1") && !filter.exists(&p, "1"));
}
