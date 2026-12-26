//! Control-thread bridge. No host object, callback, or pointer is stored in Project.
//! Input spans are copied synchronously. No Rust borrows escape this boundary.
use super::clip::PreparedClip;
use relay_engine::{
    clip::Note,
    project::{Device, Insert, Pattern, Project, Track},
    sampler::MAX_SLICES,
};
use std::{slice, str};

#[repr(C)]
struct Span<T> {
    data: *const T,
    len: usize,
}

impl<T> Span<T> {
    // SAFETY: caller supplies an aligned, readable span for the duration of this call.
    unsafe fn read(&self) -> Option<&[T]> {
        if self.len == 0 {
            return Some(&[]);
        }
        if self.data.is_null() || self.len > isize::MAX as usize / size_of::<T>() {
            return None;
        }
        Some(unsafe { slice::from_raw_parts(self.data, self.len) })
    }
}

#[repr(C)]
pub struct Row {
    id: Span<u8>,
    name: Span<u8>,
    source: Span<u8>,
    gain: f64,
    pan: f64,
    cuts: Span<f64>,
    notes: Span<Note>,
    inserts: Span<Insert>,
    mute: bool,
    solo: bool,
    sample: bool,
    root: u8,
    loop_enabled: bool,
    choke: bool,
    bars: u32, // Zero denotes an absent clip, distinct from an empty clip.
    looping: bool,
    enabled: bool,
    is_return: bool,
    midi: bool,
}

impl Row {
    unsafe fn decode(&self) -> Option<Track> {
        if self.cuts.len > MAX_SLICES + 1 {
            return None;
        }
        let text = |s: &Span<u8>| Some(str::from_utf8(unsafe { s.read()? }).ok()?.to_owned());
        Some(Track {
            id: text(&self.id)?,
            inserts: unsafe { self.inserts.read()? }.to_vec(),
            name: text(&self.name)?,
            source: text(&self.source)?,
            gain: self.gain,
            pan: self.pan,
            mute: self.mute,
            solo: self.solo,
            device: if self.sample {
                Device::Sample {
                    root: self.root,
                    cuts: unsafe { self.cuts.read()? }.to_vec(),
                    looping: self.loop_enabled,
                    choke: self.choke,
                }
            } else if self.is_return {
                Device::Return
            } else if self.midi {
                Device::Midi
            } else {
                Device::Instrument
            },
            clip: if self.bars == 0 {
                None
            } else {
                Some(Pattern {
                    bars: self.bars,
                    looping: self.looping,
                    enabled: self.enabled,
                    notes: unsafe { self.notes.read()? }.into(),
                })
            },
        })
    }
}

#[no_mangle]
pub extern "C" fn relay_project_create() -> *mut Project {
    Box::into_raw(Box::default())
}

#[no_mangle]
pub extern "C" fn relay_project_clone(p: &Project) -> *mut Project {
    Box::into_raw(Box::new(p.clone()))
}

/// # Safety
/// Pass the unique handle from create or clone once, after all borrows have ended.
#[no_mangle]
pub unsafe extern "C" fn relay_project_destroy(p: *mut Project) {
    drop(unsafe { Box::from_raw(p) });
}

/// # Safety
/// The host owns p exclusively and supplies valid spans unrelated to p.
/// A non-null output requests a replacement schedule and must be writable.
/// On success the caller owns the handle until relay_clip_release.
#[no_mangle]
pub unsafe extern "C" fn relay_project_put(
    p: &mut Project,
    index: usize,
    row: &Row,
    keep_clip: bool,
    output: Option<&mut *mut PreparedClip>,
) -> bool {
    let Some(track) = (unsafe { row.decode() }) else {
        return false;
    };
    if let Some(out) = output {
        if keep_clip {
            return false;
        }
        let Ok(schedule) = p.replace_prepared(index, track) else {
            return false;
        };
        *out = PreparedClip::into_handle(schedule);
        return true;
    }
    let result = if keep_clip {
        p.replace_settings(index, track)
    } else if index == p.tracks().len() {
        p.append(track)
    } else {
        p.replace(index, track)
    };
    result.is_ok()
}

#[no_mangle]
pub extern "C" fn relay_project_tempo(p: &Project) -> u16 {
    p.bpm()
}
#[no_mangle]
pub extern "C" fn relay_project_set_tempo(p: &mut Project, bpm: u16) -> bool {
    p.set_tempo(bpm).is_ok()
}
#[no_mangle]
pub extern "C" fn relay_project_selected(p: &Project) -> usize {
    p.selected().unwrap_or(usize::MAX)
}
#[no_mangle]
pub extern "C" fn relay_project_select(p: &mut Project, index: usize) -> bool {
    p.select(index).is_ok()
}
#[no_mangle]
pub extern "C" fn relay_project_move(p: &mut Project, from: usize, to: usize) -> bool {
    p.move_track(from, to).is_ok()
}
#[no_mangle]
pub extern "C" fn relay_project_remove(p: &mut Project, index: usize) -> bool {
    p.remove(index).is_ok()
}
