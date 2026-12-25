//! Immutable automation curves are constructed and retired outside rendering.
use relay_engine::{
    automation::{Curve, Point, Shape},
    BeatClock, Plan,
};
use std::slice;

#[repr(C)]
pub struct Event {
    tick: u32,
    hold: bool,
    value: f64,
}

/// # Safety
/// The points span count readable events for this call.
#[no_mangle]
pub unsafe extern "C" fn relay_curve_create(
    points: *const Event,
    count: usize,
    min: f64,
    max: f64,
) -> *mut Curve {
    if points.is_null() || count == 0 {
        return std::ptr::null_mut();
    }
    let points = unsafe { slice::from_raw_parts(points, count) };
    let values = points
        .iter()
        .map(|p| Point {
            tick: p.tick,
            value: p.value,
            shape: if p.hold { Shape::Hold } else { Shape::Linear },
        })
        .collect();
    Curve::new(values, min, max).map_or(std::ptr::null_mut(), |c| Box::into_raw(Box::new(c)))
}

/// # Safety
/// The output span is exclusively borrowed, with no alias of the immutable curve.
#[no_mangle]
pub unsafe extern "C" fn relay_curve_render(
    curve: &Curve,
    plan: Plan,
    rate: f64,
    n: usize,
    out: *mut f32,
) {
    if n == 0 {
        return;
    }
    let samples = unsafe { slice::from_raw_parts_mut(out, n) };
    if let Some(clock) = BeatClock::new(rate, plan.block.bpm) {
        curve.render(clock, plan, samples);
    } else {
        samples.fill(0.);
    }
}

/// # Safety
/// The control thread returns the original allocation after all readers retire.
#[no_mangle]
pub unsafe extern "C" fn relay_curve_destroy(curve: *mut Curve) {
    drop(unsafe { Box::from_raw(curve) });
}
