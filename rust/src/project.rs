//! Editable document, independent of devices, decoded media and the audio callback.
//! Track IDs are opaque and survive reordering. Only validated edits are published.
use std::sync::Arc;

use crate::{
    clip::{Clip, Note},
    mixer::TRACKS,
    sampler::MAX_SLICES,
};

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Tempo,
    Capacity,
    Identity,
    Index,
    Mix,
    Mapping,
    Clip,
}

#[derive(Clone, Debug)]
pub struct Pattern {
    pub bars: u32,
    pub looping: bool,
    pub enabled: bool,
    // Immutable snapshots share unchanged note arrays across control-thread drafts.
    pub notes: Arc<[Note]>,
}

#[derive(Clone, Debug)]
pub enum Device {
    Midi,
    Return,
    Instrument,
    Sample {
        root: u8,
        cuts: Vec<f64>,
        looping: bool,
        choke: bool,
    },
}

/// Session-stable identity and order. The host retains opaque component state.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(C)]
pub struct Insert {
    pub id: [u8; 16],
    pub kind: u32,
    pub subtype: u32,
    pub manufacturer: u32,
    pub bypass: bool,
}

/// Retain document precision. Conversion to f32 belongs at render publication.
#[derive(Clone, Debug)]
pub struct Track {
    pub id: String,
    pub name: String,
    pub source: String,
    pub device: Device,
    pub inserts: Vec<Insert>,
    pub gain: f64,
    pub pan: f64,
    pub mute: bool,
    pub solo: bool,
    pub clip: Option<Pattern>,
}

impl Track {
    fn validate(&self) -> Result<Option<Clip>, Error> {
        if self.id.is_empty() || self.name.is_empty() || self.source.is_empty() {
            return Err(Error::Identity);
        }
        if !(0.0..=1.0).contains(&self.gain) || !(-1.0..=1.0).contains(&self.pan) {
            return Err(Error::Mix);
        }
        // Actual frame boundaries depend on the device rate and decoded media.
        if let Device::Sample { root, cuts, .. } = &self.device {
            if !(2..=MAX_SLICES + 1).contains(&cuts.len())
                || usize::from(*root) + cuts.len() - 1 > 128
                || cuts.first() != Some(&0.0)
                || cuts.last() != Some(&1.0)
                || !cuts.windows(2).all(|pair| pair[0] < pair[1])
            {
                return Err(Error::Mapping);
            }
        }
        if matches!(self.device, Device::Return) && self.clip.is_some() {
            return Err(Error::Clip);
        }
        self.clip
            .as_ref()
            .map(|c| {
                Clip::compile_lane(c.bars, c.looping, c.enabled, &c.notes).map_err(|_| Error::Clip)
            })
            .transpose()
    }
}

#[derive(Clone, Debug)]
pub struct Project {
    bpm: u16,
    tracks: Vec<Track>,
    selected: Option<String>,
}

impl Default for Project {
    fn default() -> Self {
        Self {
            bpm: 120,
            tracks: Vec::new(),
            selected: None,
        }
    }
}

impl Project {
    pub fn bpm(&self) -> u16 {
        self.bpm
    }
    pub fn tracks(&self) -> &[Track] {
        &self.tracks
    }
    pub fn selected(&self) -> Option<usize> {
        let id = self.selected.as_ref()?;
        self.tracks.iter().position(|t| &t.id == id)
    }
    pub fn set_tempo(&mut self, bpm: u16) -> Result<(), Error> {
        if !(30..=300).contains(&bpm) {
            return Err(Error::Tempo);
        }
        self.bpm = bpm;
        Ok(())
    }
    pub fn select(&mut self, index: usize) -> Result<(), Error> {
        self.selected = Some(self.tracks.get(index).ok_or(Error::Index)?.id.clone());
        Ok(())
    }
    fn validate_inserts(&self, index: usize, inserts: &[Insert]) -> Result<(), Error> {
        if inserts.len() > 32 {
            return Err(Error::Capacity);
        }
        for (position, fx) in inserts.iter().enumerate() {
            if fx.id == [0; 16]
                || fx.kind != u32::from_be_bytes(*b"aufx")
                || fx.subtype == 0
                || fx.manufacturer == 0
                || inserts[..position].iter().any(|d| d.id == fx.id)
            {
                return Err(Error::Identity);
            }
            for (i, row) in self.tracks.iter().enumerate() {
                if let Some(old) = row.inserts.iter().find(|d| d.id == fx.id) {
                    if i != index
                        || (Insert {
                            bypass: fx.bypass,
                            ..*old
                        }) != *fx
                    {
                        return Err(Error::Identity);
                    }
                }
            }
        }
        Ok(())
    }
    pub fn append(&mut self, track: Track) -> Result<(), Error> {
        if self.tracks.len() >= TRACKS {
            return Err(Error::Capacity);
        }
        self.validate_inserts(self.tracks.len(), &track.inserts)?;
        track.validate()?;
        if self.tracks.iter().any(|t| t.id == track.id) {
            return Err(Error::Identity);
        }
        self.selected = Some(track.id.clone());
        self.tracks.push(track);
        Ok(())
    }
    /// An edit cannot retarget an existing render object to different media.
    fn validated_target(
        &mut self,
        index: usize,
        track: &Track,
    ) -> Result<(&mut Track, Option<Clip>), Error> {
        self.validate_inserts(index, &track.inserts)?;
        let old = self.tracks.get_mut(index).ok_or(Error::Index)?;
        if old.id != track.id
            || old.source != track.source
            || std::mem::discriminant(&old.device) != std::mem::discriminant(&track.device)
        {
            return Err(Error::Identity);
        }
        Ok((old, track.validate()?))
    }
    pub fn replace(&mut self, index: usize, track: Track) -> Result<(), Error> {
        self.replace_prepared(index, track).map(drop)
    }
    /// Return the exact schedule validated for this edit. An absent pattern
    /// clears playback. Publication belongs to the owner of the entire batch.
    pub fn replace_prepared(&mut self, index: usize, track: Track) -> Result<Option<Clip>, Error> {
        let (old, schedule) = self.validated_target(index, &track)?;
        *old = track;
        Ok(schedule)
    }
    /// The caller omits the unchanged pattern. Move it only after validation.
    pub fn replace_settings(&mut self, index: usize, mut track: Track) -> Result<(), Error> {
        if track.clip.is_some() {
            return Err(Error::Clip);
        }
        let (old, _) = self.validated_target(index, &track)?;
        track.clip = old.clip.take();
        *old = track;
        Ok(())
    }
    pub fn move_track(&mut self, from: usize, to: usize) -> Result<(), Error> {
        if from >= self.tracks.len() || to >= self.tracks.len() {
            return Err(Error::Index);
        }
        let track = self.tracks.remove(from);
        self.tracks.insert(to, track);
        Ok(())
    }
    pub fn remove(&mut self, index: usize) -> Result<(), Error> {
        if index >= self.tracks.len() {
            return Err(Error::Index);
        }
        let old = self.tracks.remove(index);
        if self.selected.as_ref() == Some(&old.id) {
            self.selected = self.tracks.first().map(|t| t.id.clone());
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clip::COMPILES;

    #[test]
    fn replacement_compiles_once_and_mix_edits_preserve_the_pattern() {
        let mut project = Project::default();
        let mut track = Track {
            id: "keys".into(),
            name: "Keys".into(),
            source: "instrument".into(),
            device: Device::Instrument,
            inserts: vec![],
            gain: 0.5,
            pan: 0.,
            mute: false,
            solo: false,
            clip: None,
        };
        project.append(track.clone()).unwrap();
        let mut edit = track.clone();
        edit.clip = Some(Pattern {
            bars: 1,
            looping: false,
            enabled: true,
            notes: Arc::from([Note {
                tick: 0,
                duration: 24,
                key: 60,
                velocity: 100,
            }]),
        });
        COMPILES.with(|n| n.set(0));
        assert!(project.replace_prepared(0, edit).unwrap().is_some());
        track.gain = 0.75;
        project.replace_settings(0, track.clone()).unwrap();
        assert!(project.tracks()[0].clip.is_some());
        assert!(project.replace_prepared(0, track).unwrap().is_none());
        assert_eq!(COMPILES.with(|n| n.get()), 1);
    }
}
