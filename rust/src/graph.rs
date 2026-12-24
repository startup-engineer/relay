//! Ordered render nodes. One control writer may append while a callback reads
//! an earlier prefix. Reordering and retirement require exclusive graph access.
use crate::mixer::TRACKS;
use std::sync::{
    atomic::{
        AtomicUsize,
        Ordering::{Acquire, Release},
    },
    OnceLock,
};

pub struct Graph<T> {
    slots: [OnceLock<T>; TRACKS],
    count: AtomicUsize,
}

impl<T> Default for Graph<T> {
    fn default() -> Self {
        Self {
            slots: std::array::from_fn(|_| OnceLock::new()),
            count: AtomicUsize::new(0),
        }
    }
}

impl<T> Graph<T> {
    pub fn len(&self) -> usize {
        self.count.load(Acquire)
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Transfer ownership only after preparation. Failure returns the node.
    pub fn append(&self, node: T) -> Result<(), T> {
        let index = self.len();
        let Some(slot) = self.slots.get(index) else {
            return Err(node);
        };
        slot.set(node)?;
        self.count.store(index + 1, Release);
        Ok(())
    }

    pub fn get(&self, index: usize) -> Option<&T> {
        self.slots[..self.len()].get(index)?.get()
    }

    /// Freeze the prefix once per block, even if a track is added mid-block.
    pub fn nodes(&self) -> impl Iterator<Item = &T> {
        self.slots[..self.len()].iter().filter_map(OnceLock::get)
    }

    pub fn move_track(&mut self, from: usize, to: usize) -> bool {
        if from.max(to) >= self.len() {
            return false;
        }
        if from < to {
            self.slots[from..=to].rotate_left(1);
        } else if from > to {
            self.slots[to..=from].rotate_right(1);
        }
        true
    }

    /// The caller holds the retired node until after releasing the render barrier.
    pub fn remove(&mut self, index: usize) -> Option<T> {
        let n = self.len();
        if index >= n {
            return None;
        }
        let retired = self.slots[index].take();
        self.slots[index..n].rotate_left(1);
        *self.count.get_mut() = n - 1;
        retired
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn append_does_not_change_an_open_block() {
        let graph = Graph::default();
        graph.append(0).unwrap();
        std::thread::scope(|scope| {
            let block = graph.nodes();
            scope
                .spawn(|| {
                    for i in 1..TRACKS {
                        graph.append(i).unwrap();
                    }
                })
                .join()
                .unwrap();
            assert!(block.copied().eq([0]));
        });
        assert!(graph.nodes().copied().eq(0..TRACKS));
        assert_eq!(graph.append(99), Err(99));
    }

    #[test]
    fn stable_identity_and_deferred_retirement() {
        let mut graph = Graph::default();
        for i in 0..4 {
            graph.append(Box::new(i)).unwrap();
        }
        let identity = &**graph.get(1).unwrap() as *const i32;
        assert!(!graph.move_track(1, 4));
        assert_eq!(graph.remove(4), None);
        assert!(graph.move_track(1, 3));
        assert!(graph.move_track(2, 0));
        assert!(graph.nodes().map(|v| **v).eq([3, 0, 2, 1]));
        let old = graph.remove(3).unwrap();
        graph.remove(0);
        graph.append(Box::new(5)).unwrap();
        assert!(graph.nodes().map(|v| **v).eq([0, 2, 5]));
        drop(graph);
        assert_eq!(identity, &*old as *const i32);
        assert_eq!(*old, 1);
    }
}
