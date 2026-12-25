//! Rust owns prepared host resources. Only the control thread can retire them.
//! The resource pointer is opaque: all access to its fields stays in the host.
use relay_engine::{graph::Graph, mixer::Channel, routing::Routes};
use std::slice;
use std::{ffi::c_void, mem::ManuallyDrop, ptr::NonNull};

type Dispose = extern "C" fn(*mut c_void);

pub struct Node {
    track: NonNull<c_void>,
    dispose: Dispose,
}

impl Drop for Node {
    fn drop(&mut self) {
        (self.dispose)(self.track.as_ptr());
    }
}

#[no_mangle]
pub extern "C" fn relay_graph_create() -> *mut Graph<Node> {
    Box::into_raw(Box::default())
}

/// # Safety
/// Return the original graph once on the control thread after retirement.
#[no_mangle]
pub unsafe extern "C" fn relay_graph_destroy(graph: *mut Graph<Node>) {
    drop(unsafe { Box::from_raw(graph) });
}

#[no_mangle]
pub extern "C" fn relay_graph_count(graph: &Graph<Node>) -> u32 {
    graph.len() as u32
}

#[no_mangle]
pub extern "C" fn relay_graph_track(graph: &Graph<Node>, index: u32) -> *mut c_void {
    graph
        .get(index as usize)
        .map_or(std::ptr::null_mut(), |n| n.track.as_ptr())
}

/// # Safety
/// One writer. On success the caller relinquishes ownership and dispose must
/// destroy exactly this track. Failure leaves ownership with the caller.
#[no_mangle]
pub unsafe extern "C" fn relay_graph_append(
    graph: &Graph<Node>,
    track: *mut c_void,
    dispose: Dispose,
) -> bool {
    let Some(track) = NonNull::new(track) else {
        return false;
    };
    match graph.append(Node { track, dispose }) {
        Ok(()) => true,
        Err(node) => {
            std::mem::forget(node);
            false
        }
    }
}

#[no_mangle]
pub extern "C" fn relay_graph_move(graph: &mut Graph<Node>, from: u32, to: u32) -> bool {
    graph.move_track(from as usize, to as usize)
}

// Transfer ownership back to the control thread for destruction outside the barrier.
#[no_mangle]
pub extern "C" fn relay_graph_remove(graph: &mut Graph<Node>, index: u32) -> *mut c_void {
    graph
        .remove(index as usize)
        .map_or(std::ptr::null_mut(), |node| {
            ManuallyDrop::new(node).track.as_ptr()
        })
}

// Host callbacks are synchronous. Prepare delivers live MIDI and returns one
// solo bit per track. Sources must run even when muted to advance device state.
type Prepare = extern "C" fn(*mut c_void, *const *mut c_void, u32) -> u32;
type Source = extern "C" fn(*mut c_void, *mut c_void, *const f32, *const f32) -> Signal;
type Meter = extern "C" fn(*mut c_void, crate::Peaks);

#[repr(C)]
pub struct Signal {
    left: *const f32,
    right: *const f32,
    gain: f32,
    pan: f32,
    mute: bool,
}

/// # Safety
/// The output planes are disjoint, writable for frames samples, and live for
/// this call. Each source lends two disjoint-from-output planes until the next
/// source call, or returns null for silence. The panic flag is updated by
/// prepare. Return inputs may only be read inside source, which must never
/// return them as outputs. No callback may unwind or reenter.
#[no_mangle]
pub unsafe extern "C" fn relay_graph_render(
    graph: &Graph<Node>,
    routes: Option<&mut Routes>,
    transport: &relay_engine::Plan,
    rate: f64,
    panic: *const bool,
    context: *mut c_void,
    frames: usize,
    left: *mut f32,
    right: *mut f32,
    prepare: Prepare,
    source: Source,
    meter: Meter,
) -> crate::Peaks {
    if frames > relay_engine::mixer::MAX_FRAMES || left.is_null() || right.is_null() {
        return crate::Peaks::default();
    }
    unsafe {
        left.write_bytes(0, frames);
        right.write_bytes(0, frames);
    }
    let mut tracks = [std::ptr::null_mut(); relay_engine::mixer::TRACKS];
    let mut count = 0;
    for node in graph.nodes() {
        tracks[count] = node.track.as_ptr();
        count += 1;
    }
    let solos = prepare(context, tracks.as_ptr(), count as u32);
    if let Some(plan) = routes {
        if plan.order().len() != count {
            return crate::Peaks::default();
        }
        let panic = unsafe { *panic };
        plan.begin(frames, panic);
        plan.render_controls(*transport, rate, frames, panic);
        let master_l = unsafe { slice::from_raw_parts_mut(left, frames) };
        let master_r = unsafe { slice::from_raw_parts_mut(right, frames) };
        for i in 0..count {
            let index = plan.order()[i];
            let track = tracks[index];
            let [l, r] = plan
                .input(index)
                .map_or([std::ptr::null(); 2], |[l, r]| [l.as_ptr(), r.as_ptr()]);
            let signal = source(context, track, l, r);
            let samples = if signal.left.is_null() || signal.right.is_null() {
                None
            } else {
                Some(unsafe {
                    [
                        slice::from_raw_parts(signal.left, frames),
                        slice::from_raw_parts(signal.right, frames),
                    ]
                })
            };
            let channel = Channel {
                gain: signal.gain,
                pan: signal.pan,
                mute: signal.mute,
                ..Channel::default()
            };
            let [left, right] =
                plan.mix_channel(index, samples, channel, solos, [master_l, master_r]);
            meter(track, crate::Peaks { left, right });
        }
        return unsafe { crate::relay_master(left, right, frames) };
    }
    for (index, &track) in tracks[..count].iter().enumerate() {
        let signal = source(context, track, std::ptr::null(), std::ptr::null());
        if signal.left.is_null() || signal.right.is_null() {
            continue;
        }
        let gain = if !signal.mute && (solos == 0 || solos & (1 << index) != 0) {
            signal.gain
        } else {
            0.
        };
        let peaks = unsafe {
            crate::relay_sum(
                signal.left,
                signal.right,
                left,
                right,
                frames,
                gain,
                signal.pan,
            )
        };
        meter(track, peaks);
    }
    unsafe { crate::relay_master(left, right, frames) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use relay_engine::mixer::TRACKS;

    #[test]
    fn ownership_transfers_only_on_success() {
        extern "C" fn dispose(track: *mut c_void) {
            // One stable counter per synthetic track.
            unsafe {
                *track.cast::<u32>() += 1;
            }
        }
        let mut counts = [0u32; TRACKS + 1];
        let mut graph = Graph::default();
        for (i, n) in counts.iter_mut().enumerate() {
            let ok = unsafe { relay_graph_append(&graph, std::ptr::from_mut(n).cast(), dispose) };
            assert_eq!(ok, i < TRACKS);
        }
        assert!(relay_graph_move(&mut graph, 0, 2));
        let retired = relay_graph_remove(&mut graph, 2);
        assert_eq!(retired, counts.as_mut_ptr().cast());
        assert!(relay_graph_remove(&mut graph, TRACKS as u32).is_null());
        assert!(counts.iter().all(|n| *n == 0));
        drop(graph);
        assert_eq!(counts[0], 0);
        assert_eq!(counts[TRACKS], 0);
        dispose(retired);
        assert!(counts[..TRACKS].iter().all(|n| *n == 1));
    }
}
