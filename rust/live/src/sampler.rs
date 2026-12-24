//! Every pointer except the opaque handle is borrowed for one callback.
use relay_engine::{
    clip::Event,
    mixer::MAX_FRAMES,
    sampler::{Hit, Playback, Sampler, SliceMap, MAX_HITS, MAX_SLICES},
};
use std::slice;

pub struct LiveSampler {
    playback: Playback,
    events: Vec<Hit>,
    scratch: Box<[[f32; 2]]>,
}

#[repr(C)]
pub struct LiveHit {
    frame: u32,
    key: u32,
    velocity: u32,
    sequenced: u32,
}

#[derive(Default)]
#[repr(C)]
pub struct LiveState {
    mask: u32,
    voices: u32,
    cursor: u32,
    tails: u32,
    triggers: u32,
    last_slice: u32,
}

#[no_mangle]
pub extern "C" fn relay_sampler_create() -> *mut LiveSampler {
    Box::into_raw(Box::new(LiveSampler {
        playback: Playback::default(),
        events: Vec::with_capacity(MAX_HITS),
        scratch: vec![[0.; 2]; MAX_FRAMES].into_boxed_slice(),
    }))
}

/// # Safety
/// Return the unique handle once, after retiring this track from the render graph.
#[no_mangle]
pub unsafe extern "C" fn relay_sampler_destroy(handle: *mut LiveSampler) {
    drop(unsafe { Box::from_raw(handle) });
}

/// # Safety
/// pcm spans length stereo frames. Output planes are exclusive and span frames floats.
#[no_mangle]
pub unsafe extern "C" fn relay_loop(
    pcm: *const f32,
    length: u32,
    start: u64,
    left: *mut f32,
    right: *mut f32,
    frames: u32,
) -> u32 {
    if length == 0 || frames as usize > MAX_FRAMES {
        return 0;
    }
    let source = unsafe { slice::from_raw_parts(pcm.cast::<[f32; 2]>(), length as usize) };
    let mut pos = (start % u64::from(length)) as usize;
    // These planes need not be initialized before loop playback.
    for i in 0..frames as usize {
        let [l, r] = source[pos];
        unsafe {
            left.add(i).write(l);
            right.add(i).write(r);
        }
        pos += 1;
        if pos == source.len() {
            pos = 0;
        }
    }
    pos as u32
}

/// # Safety
/// The audio thread owns handle exclusively. Inputs span length stereo frames,
/// count + 1 normalized cuts and pending events. Both output planes span frames
/// initialized floats and are exclusive. No pointer is retained after return.
#[no_mangle]
pub unsafe extern "C" fn relay_sampler_render(
    handle: *mut LiveSampler,
    pcm: *const f32,
    length: u32,
    left: *mut f32,
    right: *mut f32,
    frames: u32,
    fade: u32,
    edges: *const f64,
    count: u32,
    root: u32,
    hits: *const LiveHit,
    pending: u32,
    preview: i32,
    reset: bool,
    choke: bool,
) -> LiveState {
    let live = unsafe { &mut *handle };
    let n = frames as usize;
    if reset {
        live.playback = Playback::default();
    }
    if n == 0
        || n > MAX_FRAMES
        || length == 0
        || count as usize > MAX_SLICES
        || pending as usize > MAX_HITS
        || root > 127
        || fade > 65535
    {
        return LiveState::default();
    }
    let cuts = unsafe { slice::from_raw_parts(edges, count as usize + 1) };
    let Ok(map) = SliceMap::new(length as usize, root as u8, cuts) else {
        return LiveState::default();
    };
    let source = unsafe { slice::from_raw_parts(pcm.cast::<[f32; 2]>(), length as usize) };
    let Ok(mut sampler) = Sampler::new(source, map, fade as u16) else {
        return LiveState::default();
    };
    let queued = unsafe { slice::from_raw_parts(hits, pending as usize) };
    live.events.clear();
    if (preview as u32) < count && (pending as usize) < MAX_HITS {
        live.events.push(Hit::Live(Event {
            offset: 0,
            key: (root + preview as u32) as u8,
            velocity: 100,
        }));
    }
    let mut offset = 0;
    for h in queued {
        if h.frame >= frames {
            break;
        }
        if h.key > 127 || h.velocity > 127 {
            continue;
        }
        offset = offset.max(h.frame);
        let event = Event {
            offset,
            key: h.key as u8,
            velocity: h.velocity as u8,
        };
        live.events.push(if h.sequenced != 0 {
            Hit::Sequence(event)
        } else if h.velocity == 0 {
            Hit::Stop(offset)
        } else {
            Hit::Live(event)
        });
    }
    let output = &mut live.scratch[..n];
    let l = unsafe { slice::from_raw_parts_mut(left, n) };
    let r = unsafe { slice::from_raw_parts_mut(right, n) };
    for (i, s) in output.iter_mut().enumerate() {
        *s = [l[i], r[i]];
    }
    sampler.swap_playback(&mut live.playback);
    let before = sampler.triggers().0;
    let result = sampler.render(output, &live.events, choke);
    sampler.swap_playback(&mut live.playback);
    let Ok(state) = result else {
        return LiveState::default();
    };
    let (total, last) = live.playback.triggers();
    for (i, s) in output.iter().enumerate() {
        l[i] = s[0];
        r[i] = s[1];
    }
    LiveState {
        mask: state.mask,
        voices: state.voices as u32,
        cursor: state.cursor as u32,
        tails: state.tails as u32,
        triggers: total.wrapping_sub(before) as u32,
        last_slice: last as u32,
    }
}
