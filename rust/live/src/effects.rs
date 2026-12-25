//! Host effect handles stay alive from plan preparation through retirement.
//! No host callback may unwind or reenter the plan.
use relay_engine::{effects::Chain, mixer::MAX_FRAMES};
use std::{ffi::c_void, slice};

type EffectProcess = extern "C" fn(
    *mut c_void,
    *const c_void,
    u32,
    *const f32,
    *const f32,
    *mut f32,
    *mut f32,
    bool,
) -> bool;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Binding {
    context: *mut c_void,
    process: Option<EffectProcess>,
    bypass: bool,
    latency: u32,
}

/// # Safety
/// The array is readable for count bindings and each callback and context
/// remains valid until the plan is destroyed on the control thread.
#[no_mangle]
pub unsafe extern "C" fn relay_effects_create(
    bindings: *const Binding,
    count: usize,
) -> *mut Chain<Binding> {
    let entries = unsafe { slice::from_raw_parts(bindings, count) };
    if entries
        .iter()
        .any(|b| b.context.is_null() || b.process.is_none())
    {
        return std::ptr::null_mut();
    }
    Chain::prepare(entries.iter().map(|b| (*b, b.bypass, b.latency)))
        .map_or(std::ptr::null_mut(), |plan| Box::into_raw(Box::new(plan)))
}

/// # Safety
/// Release the original allocation exactly once after the render path has
/// stopped borrowing this chain.
#[no_mangle]
pub unsafe extern "C" fn relay_effects_destroy(plan: *mut Chain<Binding>) {
    drop(unsafe { Box::from_raw(plan) });
}

#[no_mangle]
pub extern "C" fn relay_effects_inherit(next: &mut Chain<Binding>, old: &mut Chain<Binding>) {
    next.inherit(old, |a, b| a.context == b.context);
}

/// # Safety
/// The four planes are disjoint writable arrays of n floats. Callbacks may
/// only read inputs and write outputs during their call. Success requires
/// initializing both output planes. The timestamp may be null.
#[no_mangle]
pub unsafe extern "C" fn relay_effects_render(
    plan: &mut Chain<Binding>,
    ts: *const c_void,
    n: u32,
    left: *mut f32,
    right: *mut f32,
    temp_l: *mut f32,
    temp_r: *mut f32,
    panic: bool,
    errors: &mut u32,
) -> bool {
    let frames = n as usize;
    if frames == 0 || frames > MAX_FRAMES {
        return false;
    }
    let input = unsafe {
        [
            slice::from_raw_parts_mut(left, frames),
            slice::from_raw_parts_mut(right, frames),
        ]
    };
    let temp = unsafe {
        [
            slice::from_raw_parts_mut(temp_l, frames),
            slice::from_raw_parts_mut(temp_r, frames),
        ]
    };
    let (flipped, failed) = plan.process(input, temp, panic, |b, [l, r], [out_l, out_r]| {
        b.process.is_some_and(|render| {
            render(
                b.context,
                ts,
                n,
                l.as_ptr(),
                r.as_ptr(),
                out_l.as_mut_ptr(),
                out_r.as_mut_ptr(),
                panic,
            )
        })
    });
    *errors = failed;
    flipped
}
