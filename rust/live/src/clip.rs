//! Control-only compilation and a separate audio endpoint per track.
//! Send is synchronous and must never reenter the player or unwind.
use relay_engine::{
    clip::{clip_channel, Clip, ClipPublisher, Note, PublishedPlayer},
    Block, Plan,
};
use std::ffi::c_void;

#[repr(C)]
pub struct Channel {
    publisher: *mut ClipPublisher,
    player: *mut PublishedPlayer,
}

#[no_mangle]
pub extern "C" fn relay_clip_create() -> Channel {
    let (publisher, player) = clip_channel(Clip::compile(1, false, false, &[]).unwrap());
    Channel {
        publisher: Box::into_raw(Box::new(publisher)),
        player: Box::into_raw(Box::new(player)),
    }
}

/// # Safety
/// Return the original pair once after retirement from both threads.
#[no_mangle]
pub unsafe extern "C" fn relay_clip_destroy(channel: Channel) {
    unsafe {
        drop(Box::from_raw(channel.publisher));
        drop(Box::from_raw(channel.player));
    }
}

/// # Safety
/// The note array contains count initialized entries. A null publisher requests
/// validation only. Otherwise it must be the exclusive control endpoint.
#[no_mangle]
pub unsafe extern "C" fn relay_clip_compile(
    publisher: Option<&mut ClipPublisher>,
    bars: u32,
    looping: bool,
    enabled: bool,
    notes: *const Note,
    count: usize,
) -> bool {
    if count > isize::MAX as usize / size_of::<Note>() || (count != 0 && notes.is_null()) {
        return false;
    }
    let notes = if count == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(notes, count) }
    };
    let Ok(clip) = Clip::compile_lane(bars, looping, enabled, notes) else {
        return false;
    };
    if let Some(tx) = publisher {
        tx.publish_owned(clip);
    }
    true
}

type Send = extern "C" fn(*mut c_void, u8, u8, u32);

#[no_mangle]
pub extern "C" fn relay_clip_begin(
    player: &mut PublishedPlayer,
    block: Block,
    rate: f64,
    panic: bool,
    context: *mut c_void,
    send: Send,
) -> bool {
    player
        .begin(&block, rate, panic, |e| {
            send(context, e.key, e.velocity, e.offset)
        })
        .active()
}

#[no_mangle]
pub extern "C" fn relay_clip_begin_plan(
    player: &mut PublishedPlayer,
    plan: Plan,
    rate: f64,
    panic: bool,
    context: *mut c_void,
    send: Send,
) -> bool {
    player
        .begin_plan(&plan, rate, panic, |e| {
            send(context, e.key, e.velocity, e.offset)
        })
        .active()
}

#[no_mangle]
pub extern "C" fn relay_clip_until(
    player: &mut PublishedPlayer,
    exclusive: u32,
    context: *mut c_void,
    send: Send,
) -> u32 {
    let mut triggers = 0;
    player.until(exclusive, |e| {
        triggers += u32::from(e.velocity != 0);
        send(context, e.key, e.velocity, e.offset);
    });
    triggers
}
