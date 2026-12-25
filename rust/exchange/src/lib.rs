//! Single producer / single consumer ownership exchange for prepared snapshots.
//! On the reader only a swap takes place. Retire both ends off the audio thread.
use std::{
    cell::UnsafeCell,
    sync::{
        atomic::{
            AtomicUsize,
            Ordering::{AcqRel, Acquire},
        },
        Arc,
    },
};

const READY: usize = 4;
struct Shared<T> {
    slots: [UnsafeCell<Option<T>>; 3],
    middle: AtomicUsize,
}

// SAFETY: the non-cloneable writer and reader each own a distinct slot.
// Only the third index is in middle. An AcqRel exchange relinquishes one
// index and acquires another. No reference escapes an endpoint operation.
unsafe impl<T: Send> Sync for Shared<T> {}

pub struct Writer<T>(Arc<Shared<T>>, usize);
pub struct Reader<T>(Arc<Shared<T>>, usize);

pub fn channel<T: Send>() -> (Writer<T>, Reader<T>) {
    let shared = Arc::new(Shared {
        slots: std::array::from_fn(|_| UnsafeCell::new(None)),
        middle: AtomicUsize::new(2),
    });
    (Writer(shared.clone(), 1), Reader(shared, 0))
}

impl<T> Writer<T> {
    pub fn publish(&mut self, value: T) {
        drop(self.replace(value));
    }

    /// Transfer ownership of the retired slot to the writer's caller so
    /// destruction can happen after a multi-channel publication boundary.
    pub fn replace(&mut self, value: T) -> Option<T> {
        // SAFETY: self.1 belongs exclusively to this writer until the swap.
        let old = unsafe { (*self.0.slots[self.1].get()).replace(value) };
        self.1 = self.0.middle.swap(self.1 | READY, AcqRel) & !READY;
        old
    }
}

impl<T> Reader<T> {
    pub fn claim(&mut self, current: &mut T) -> bool {
        if self.0.middle.load(Acquire) & READY == 0 {
            return false;
        }
        // Only this endpoint clears READY. Newer writes may supersede an
        // unclaimed value, but always publish an initialized slot.
        self.1 = self.0.middle.swap(self.1, AcqRel) & !READY;
        // SAFETY: self.1 is now exclusively owned by the reader.
        let slot = unsafe { &mut *self.0.slots[self.1].get() };
        std::mem::swap(current, slot.as_mut().expect("published slot"));
        true
    }
}
