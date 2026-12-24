//! Borrow native AUv2 instances exclusively within the render callback.
//! The host owns creation, initialization and destruction off the audio thread.
#![deny(unsafe_op_in_unsafe_fn)]
use std::{ffi::c_void, ptr};

const PARAM: i32 = -50;
const FRAME_LIMIT: u32 = 8192;
const SILENT: u32 = 1 << 4;

#[repr(C)]
struct Buffer {
    channels: u32,
    bytes: u32,
    data: *mut f32,
}

// AudioBufferList with storage for exactly two AudioBuffer entries.
#[repr(C)]
struct Stereo {
    count: u32,
    buffers: [Buffer; 2],
}

#[cfg(test)]
mod tests;
#[cfg(test)]
use tests::{AudioUnitRender, MusicDeviceMIDIEvent};

#[cfg(not(test))]
#[link(name = "AudioToolbox", kind = "framework")]
extern "C" {
    fn AudioUnitRender(
        unit: *mut c_void,
        flags: *mut u32,
        timestamp: *const c_void,
        bus: u32,
        frames: u32,
        io: *mut Stereo,
    ) -> i32;
    fn MusicDeviceMIDIEvent(
        unit: *mut c_void,
        status: u32,
        key: u32,
        value: u32,
        offset: u32,
    ) -> i32;
}

/// Submit a channel message at a frame offset in the next render block.
///
/// # Safety
/// The host must hold a valid initialized music device through this call.
#[no_mangle]
pub unsafe extern "C" fn relay_au_midi(
    unit: *mut c_void,
    status: u32,
    key: u32,
    value: u32,
    offset: u32,
) -> i32 {
    if unit.is_null()
        || !(0x80..=0xef).contains(&status)
        || key > 127
        || value > 127
        || offset >= FRAME_LIMIT
    {
        return PARAM;
    }
    // SAFETY: the host owns the initialized device, and all arguments are scalar.
    unsafe { MusicDeviceMIDIEvent(unit, status, key, value, offset) }
}

/// Return 0 for valid output, 1 for silence or a negative status on failure.
///
/// # Safety
/// Supply a live, initialized, non-interleaved stereo float AU, a valid
/// AudioTimeStamp and two distinct writable arrays of at least frames floats.
/// The AU must honor AudioUnitRender's storage and lifetime contract.
#[no_mangle]
pub unsafe extern "C" fn relay_au_render(
    unit: *mut c_void,
    timestamp: *const c_void,
    frames: u32,
    left: *mut f32,
    right: *mut f32,
) -> i32 {
    if frames > FRAME_LIMIT {
        return -10874;
    }
    let bytes = frames * 4;
    if unit.is_null()
        || timestamp.is_null()
        || frames == 0
        || left.is_null()
        || right.is_null()
        || !left.is_aligned()
        || !right.is_aligned()
        || left.addr().abs_diff(right.addr()) < bytes as usize
    {
        return PARAM;
    }
    let mut io = Stereo {
        count: 2,
        buffers: [left, right].map(|data| Buffer {
            channels: 1,
            bytes,
            data,
        }),
    };
    let mut flags = 0;
    // SAFETY: see the caller contract. Stereo includes both buffer descriptors.
    let status = unsafe { AudioUnitRender(unit, &mut flags, timestamp, 0, frames, &mut io) };
    if status != 0 {
        // Some units can report positive, four-character status codes.
        return if status > 0 { -status } else { status };
    }
    if flags & SILENT != 0 {
        return 1;
    }
    if io.count != 2
        || io
            .buffers
            .iter()
            .any(|b| b.channels != 1 || b.bytes < bytes || b.data.is_null() || !b.data.is_aligned())
    {
        return PARAM;
    }
    for (buffer, dst) in io.buffers.iter().zip([left, right]) {
        if buffer.data != dst {
            // SAFETY: a replacement buffer must remain readable through the
            // call's return. Copy before a subsequent render can reuse it.
            unsafe { ptr::copy(buffer.data, dst, frames as usize) };
        }
    }
    0
}
