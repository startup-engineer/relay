//! The render graph exclusively borrows the active routing plan for a block.
use relay_engine::routing::{Node, Routes, Send};
use std::slice;

/// # Safety
/// Both arrays are borrowed only during construction, on the control thread.
#[no_mangle]
pub unsafe extern "C" fn relay_routes_create(
    nodes: *const Node,
    count: usize,
    sends: *const Send,
    edges: usize,
) -> *mut Routes {
    let nodes = unsafe { slice::from_raw_parts(nodes, count) };
    let sends = if edges == 0 {
        &[]
    } else {
        unsafe { slice::from_raw_parts(sends, edges) }
    };
    Routes::compile(nodes, sends).map_or(std::ptr::null_mut(), |plan| Box::into_raw(Box::new(plan)))
}

/// # Safety
/// Return the original plan once on the control thread after retirement.
#[no_mangle]
pub unsafe extern "C" fn relay_routes_destroy(routes: *mut Routes) {
    drop(unsafe { Box::from_raw(routes) });
}

#[no_mangle]
pub extern "C" fn relay_routes_inherit(next: &mut Routes, old: &mut Routes) {
    next.inherit(old);
}

#[no_mangle]
pub extern "C" fn relay_routes_set_gain(routes: &mut Routes, from: u32, to: u32, gain: f32) -> bool {
    routes.set_send_gain(from as usize, to as usize, gain)
}

#[no_mangle]
pub extern "C" fn relay_routes_latency(routes: &Routes) -> u32 {
    routes.latency()
}
