//! C ABI for Relay's MIDI scheduler. No callback invokes a foreign closure.
//! Both endpoints are constructed and retired outside MIDI and audio callbacks.
#![deny(unsafe_op_in_unsafe_fn)]
use relay_engine::session::{midi::Clock, MAX_LIVE};
use std::{
    cmp::Ordering,
    collections::BinaryHeap,
    sync::{
        atomic::{
            AtomicBool, AtomicU64,
            Ordering::{Acquire, Relaxed, Release},
        },
        Arc,
    },
};

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Event {
    time: u64,
    word: u32,
    source: u32,
    sequence: u64,
    target: u64,
}
impl Event {
    fn key(&self) -> (u64, u64) {
        (self.time, self.sequence)
    }
}
impl PartialEq for Event {
    fn eq(&self, other: &Self) -> bool {
        self.key() == other.key()
    }
}
impl Eq for Event {}
impl PartialOrd for Event {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for Event {
    fn cmp(&self, other: &Self) -> Ordering {
        other.key().cmp(&self.key())
    }
}

#[derive(Default)]
struct Slot {
    time: AtomicU64,
    payload: AtomicU64,
    target: AtomicU64,
}

/// Incoming ring. Only one writer can reserve a slot. Other producers fail
/// immediately and tell the native router to request panic recovery.
pub struct Producer {
    slots: Box<[Slot]>,
    writing: AtomicBool,
    head: AtomicU64,
    consumed: AtomicU64,
}

impl Producer {
    fn new() -> Self {
        Self {
            slots: (0..MAX_LIVE).map(|_| Slot::default()).collect(),
            writing: false.into(),
            head: 0.into(),
            consumed: 0.into(),
        }
    }
    fn push(&self, word: u32, time: u64, source: u32, target: u64) -> bool {
        if self.writing.swap(true, Acquire) {
            return false;
        }
        let h = self.head.load(Relaxed);
        // Count future events in the heap against the same budget as the ring.
        let room = h.wrapping_sub(self.consumed.load(Acquire)) < MAX_LIVE as u64;
        if room {
            let slot = &self.slots[h as usize % MAX_LIVE];
            slot.time.store(time, Relaxed);
            slot.payload
                .store(u64::from(source) << 32 | u64::from(word), Relaxed);
            slot.target.store(target, Relaxed);
            self.head.store(h.wrapping_add(1), Release);
        }
        self.writing.store(false, Release);
        room
    }
}

#[repr(C)]
pub struct Delivery {
    event: Event,
    frame: u32,
}

#[repr(C)]
pub struct Batch {
    events: *const Delivery,
    count: usize,
}

/// The audio consumer is the only owner of the timestamp heap and output batch.
pub struct Consumer {
    input: Arc<Producer>,
    read: u64,
    pending: BinaryHeap<Event>,
    ready: Vec<Delivery>,
}

impl Consumer {
    fn new() -> Self {
        Self {
            input: Arc::new(Producer::new()),
            read: 0,
            pending: BinaryHeap::with_capacity(MAX_LIVE),
            ready: Vec::with_capacity(MAX_LIVE),
        }
    }

    fn discard(&mut self) {
        self.read = self.input.head.load(Acquire);
        self.pending.clear();
        self.ready.clear();
        self.input.consumed.store(self.read, Release);
    }

    fn dispatch(&mut self, start: u64, frames_per_tick: f64, frames: u32) -> &[Delivery] {
        self.ready.clear();
        let end = self.input.head.load(Acquire);
        while self.read != end {
            let slot = &self.input.slots[self.read as usize % MAX_LIVE];
            let payload = slot.payload.load(Relaxed);
            self.pending.push(Event {
                time: slot.time.load(Relaxed),
                word: payload as u32,
                source: (payload >> 32) as u32,
                target: slot.target.load(Relaxed),
                sequence: self.read,
            });
            self.read = self.read.wrapping_add(1);
        }
        while let Some(next) = self.pending.peek() {
            let frame = Clock::frame(next.time, start, frames_per_tick);
            if frame >= f64::from(frames) {
                break;
            }
            if let Some(event) = self.pending.pop() {
                self.ready.push(Delivery {
                    event,
                    frame: frame as u32,
                });
            }
        }
        if !self.ready.is_empty() {
            self.input
                .consumed
                .store(self.read.wrapping_sub(self.pending.len() as u64), Release);
        }
        &self.ready
    }
}

#[repr(C)]
pub struct Handles {
    producer: *const Producer,
    consumer: *mut Consumer,
}

#[no_mangle]
pub extern "C" fn relay_midi_create() -> Handles {
    let consumer = Box::new(Consumer::new());
    Handles {
        producer: Arc::as_ptr(&consumer.input),
        consumer: Box::into_raw(consumer),
    }
}

/// # Safety
/// Pass the original consumer handle exactly once after all callbacks have
/// stopped. This also invalidates the associated producer and batch pointers.
#[no_mangle]
pub unsafe extern "C" fn relay_midi_destroy(consumer: *mut Consumer) {
    // SAFETY: The caller returns the exclusively owned box from relay_midi_create.
    drop(unsafe { Box::from_raw(consumer) });
}

#[no_mangle]
pub extern "C" fn relay_midi_push(
    input: &Producer,
    word: u32,
    time: u64,
    source: u32,
    target: u64,
) -> bool {
    input.push(word, time, source, target)
}

#[no_mangle]
pub extern "C" fn relay_midi_discard(consumer: &mut Consumer) {
    consumer.discard()
}

/// Returned storage is borrowed until the next dispatch, discard or destroy.
#[no_mangle]
pub extern "C" fn relay_midi_dispatch(
    consumer: &mut Consumer,
    start: u64,
    frames_per_tick: f64,
    frames: u32,
) -> Batch {
    let ready = consumer.dispatch(start, frames_per_tick, frames);
    Batch {
        events: ready.as_ptr(),
        count: ready.len(),
    }
}

#[no_mangle]
pub extern "C" fn relay_midi_start(
    clock: &mut Clock,
    presentation: u64,
    now: u64,
    frames: u32,
) -> u64 {
    clock.start(presentation, now, frames)
}

#[cfg(test)]
mod tests;
