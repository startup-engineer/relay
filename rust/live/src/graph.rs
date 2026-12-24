//! Rust owns prepared host resources. Only the control thread can retire them.
//! The resource pointer is opaque: all access to its fields stays in the host.
use relay_engine::graph::Graph;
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

/// # Safety
/// Output has space for TRACKS pointers. Borrowed tracks are valid for this
/// callback only. The host render claim excludes move, remove and destruction.
#[no_mangle]
pub unsafe extern "C" fn relay_graph_snapshot(graph: &Graph<Node>, out: *mut *mut c_void) -> u32 {
    let mut count = 0;
    for node in graph.nodes() {
        unsafe {
            out.add(count).write(node.track.as_ptr());
        }
        count += 1;
    }
    count as u32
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
