//! Exclusive ownership passes from control to render and back. Only begin_frame,
//! push and disconnect mutate the recorder in the callback.
use relay_engine::{clip::Note, midi_take::MidiTake, Plan};

#[no_mangle]
pub extern "C" fn relay_take_create(rate: f64, bpm: u32, start: u64) -> *mut MidiTake {
    u16::try_from(bpm)
        .ok()
        .and_then(|tempo| MidiTake::new(rate, tempo, start))
        .map_or(std::ptr::null_mut(), |take| Box::into_raw(Box::new(take)))
}

/// # Safety
/// Pass a live handle from relay_take_create once, after render has retired it.
#[no_mangle]
pub unsafe extern "C" fn relay_take_destroy(take: *mut MidiTake) {
    drop(unsafe { Box::from_raw(take) });
}

#[no_mangle]
pub extern "C" fn relay_take_set_loop(take: &mut MidiTake, start: u32, end: u32) -> bool {
    take.set_loop(start, end)
}

#[no_mangle]
pub extern "C" fn relay_take_block_pass(
    take: &MidiTake,
    plan: Plan,
    frame: u64,
    frames: u32,
) -> u32 {
    take.block_pass(plan, frame, frames).unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn relay_take_begin_frame(take: &mut MidiTake, frame: u64) {
    take.begin_frame(frame);
}

#[no_mangle]
pub extern "C" fn relay_take_push(take: &mut MidiTake, frame: u64, source: u32, word: u32) {
    take.push(frame, source, word);
}

#[no_mangle]
pub extern "C" fn relay_take_disconnect(take: &mut MidiTake, frame: u64, mask: u64) {
    take.disconnect(frame, mask);
}

#[no_mangle]
pub extern "C" fn relay_take_finish(take: &mut MidiTake, frame: u64) -> bool {
    take.finish(frame)
}

#[repr(C)]
pub struct TakeView {
    notes: *const Note,
    count: u32,
    start: u32,
    merged: u32,
    trimmed: u32,
    length: u32,
    passes: u32,
    overflow: bool,
}

#[no_mangle]
pub extern "C" fn relay_take_view(take: &MidiTake) -> TakeView {
    TakeView {
        notes: if take.notes().is_empty() {
            std::ptr::null()
        } else {
            take.notes().as_ptr()
        },
        count: take.count() as u32,
        start: take.start_tick(),
        merged: take.merged(),
        trimmed: take.trimmed(),
        length: take.length_ticks(),
        passes: take.passes(),
        overflow: take.overflow(),
    }
}
