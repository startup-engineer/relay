//! Boundary for Relay's Core Audio host. No allocation or locks during rendering.
#![deny(unsafe_op_in_unsafe_fn)]
mod audio_writer;
mod automation;
mod clip;
mod graph;
mod midi_take;
mod loop_replay;
mod project;
mod sampler;
mod stream;
mod stretch;
mod transport;
use relay_engine::mixer::{Channel, MAX_FRAMES};
#[cfg(target_os = "macos")]
pub use relay_live_au::*;
pub use relay_live_midi::*;
use std::slice;

#[repr(C)]
#[derive(Default)]
pub struct Peaks {
    left: f32,
    right: f32,
}

/// # Safety
/// Each plane spans n floats. Destination planes are exclusive and initialized.
#[no_mangle]
pub unsafe extern "C" fn relay_sum(
    a: *const f32,
    b: *const f32,
    left: *mut f32,
    right: *mut f32,
    n: usize,
    gain: f32,
    pan: f32,
) -> Peaks {
    let [gl, gr] = Channel {
        gain,
        pan,
        ..Channel::default()
    }
    .gains(false);
    let mut peaks = Peaks {
        left: 0.,
        right: 0.,
    };
    if n == 0 || n > MAX_FRAMES || a.is_null() || b.is_null() || left.is_null() || right.is_null() {
        return peaks;
    }
    // SAFETY: Engine checks the buffer sizes and supplies disjoint planes.
    unsafe {
        peaks.left = add(
            slice::from_raw_parts(a, n),
            slice::from_raw_parts_mut(left, n),
            gl,
        );
        peaks.right = add(
            slice::from_raw_parts(b, n),
            slice::from_raw_parts_mut(right, n),
            gr,
        );
    }
    peaks
}

fn add(src: &[f32], dst: &mut [f32], gain: f32) -> f32 {
    let mut peak = 0f32;
    for (&sample, out) in src.iter().zip(dst) {
        let x = sample * gain;
        *out += x;
        peak = peak.max(x.abs());
    }
    peak
}

/// # Safety
/// Both planes span n initialized floats, writable exclusively by this callback.
#[no_mangle]
pub unsafe extern "C" fn relay_master(left: *mut f32, right: *mut f32, n: usize) -> Peaks {
    if n == 0 || n > MAX_FRAMES || left.is_null() || right.is_null() {
        return Peaks::default();
    }
    let clamp = |plane: *mut f32| {
        let mut high = 0f32;
        for x in unsafe { slice::from_raw_parts_mut(plane, n) } {
            high = high.max(x.abs());
            *x = x.clamp(-1., 1.);
        }
        high
    };
    Peaks {
        left: clamp(left),
        right: clamp(right),
    }
}
#[test]
fn planar_peaks_and_clipping() {
    let src = [1., -1.];
    let mut left = [0., 0.];
    let mut right = [0.5, -0.5];
    unsafe {
        let p = relay_sum(
            src.as_ptr(),
            src.as_ptr(),
            left.as_mut_ptr(),
            right.as_mut_ptr(),
            2,
            1.,
            0.5,
        );
        assert_eq!([p.left, p.right], [0.5, 1.]);
        let master = relay_master(left.as_mut_ptr(), right.as_mut_ptr(), 2);
        assert_eq!([master.left, master.right], [0.5, 1.5]);
    }
    assert_eq!(left, [0.5, -0.5]);
    assert_eq!(right, [1., -1.]);
}
mod effects;
mod routing;
