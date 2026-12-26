//! Independent handles allow the control and audio threads to borrow disjoint state.
use relay_engine::{transport, Controller, Mode, Plan, RenderCursor};

#[repr(C)]
#[derive(Default)]
pub struct SongEnd {
    frame: u64,
    tick: u64,
}

#[no_mangle]
pub extern "C" fn relay_song_end(rate: f64, bpm: u16, audio: u64, musical: u64) -> SongEnd {
    let Some(clock) = relay_engine::BeatClock::new(rate, bpm) else {
        return SongEnd::default();
    };
    let (frame, tick) = clock.song_end(audio, musical);
    SongEnd { frame, tick }
}

#[repr(C)]
pub struct Endpoints {
    control: *mut Controller,
    render: *mut RenderCursor,
}

#[no_mangle]
pub extern "C" fn relay_transport_create() -> Endpoints {
    let (control, render) = transport();
    Endpoints {
        control: Box::into_raw(Box::new(control)),
        render: Box::into_raw(Box::new(render)),
    }
}

/// # Safety
/// Return the original pair exactly once after the last render callback.
#[no_mangle]
pub unsafe extern "C" fn relay_transport_destroy(pair: Endpoints) {
    unsafe {
        drop(Box::from_raw(pair.control));
        drop(Box::from_raw(pair.render));
    }
}

#[no_mangle]
pub extern "C" fn relay_transport_mode(c: &Controller) -> Mode {
    c.mode()
}
#[no_mangle]
pub extern "C" fn relay_transport_bpm(c: &Controller) -> u16 {
    c.bpm()
}
#[no_mangle]
pub extern "C" fn relay_transport_set_tempo(c: &mut Controller, bpm: u32) -> bool {
    u16::try_from(bpm).is_ok_and(|value| c.set_tempo(value))
}
#[no_mangle]
pub extern "C" fn relay_transport_play(c: &mut Controller) {
    c.play();
}
#[no_mangle]
pub extern "C" fn relay_transport_play_from(c: &mut Controller, frame: u64) -> bool {
    c.play_from(frame)
}
#[no_mangle]
pub extern "C" fn relay_transport_valid_loop(start: u64, end: u64) -> bool {
    relay_engine::Window { start, end }.valid()
}
#[no_mangle]
pub extern "C" fn relay_transport_set_loop(c: &mut Controller, start: u64, end: u64) -> bool {
    c.set_loop(start, end)
}
#[no_mangle]
pub extern "C" fn relay_transport_play_loop(c: &mut Controller, start: u64, end: u64) -> bool {
    c.play_loop(start, end)
}
#[no_mangle]
pub extern "C" fn relay_transport_clear_loop(c: &mut Controller) {
    c.clear_loop();
}
#[no_mangle]
pub extern "C" fn relay_transport_pause(c: &mut Controller) {
    c.pause();
}
#[no_mangle]
pub extern "C" fn relay_transport_seek(c: &mut Controller, frame: u64) -> bool {
    c.seek(frame)
}
#[no_mangle]
pub extern "C" fn relay_transport_stop(c: &mut Controller) {
    c.stop();
}
#[no_mangle]
pub extern "C" fn relay_transport_position(c: &Controller) -> u64 {
    c.position()
}
#[no_mangle]
pub extern "C" fn relay_transport_display(c: &Controller, target: u64, scale: f64) -> f64 {
    c.display_frame(target, scale)
}
#[no_mangle]
pub extern "C" fn relay_transport_advance(r: &mut RenderCursor, frames: u32, time: u64) -> Plan {
    r.plan(frames, time)
}

/// # Safety
/// Context is borrowed only during the synchronous callback.
#[no_mangle]
pub unsafe extern "C" fn relay_transport_plan_when(
    r: &mut RenderCursor,
    frames: u32,
    time: u64,
    ctx: *mut std::ffi::c_void,
    ready: unsafe extern "C" fn(*mut std::ffi::c_void, *const Plan) -> bool,
) -> Plan {
    r.plan_when(frames, time, |plan| unsafe { ready(ctx, plan) })
}
