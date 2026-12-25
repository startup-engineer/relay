//! A post-fader signal may have several differently delayed taps. Read each
//! control at the same musical time as its audio, including across loop wraps.
use crate::{automation::Curve, mixer::MAX_FRAMES, BeatClock, Plan};
use std::sync::{
    atomic::{AtomicU32, Ordering},
    Arc,
};

pub enum Control {
    Gain,
    Pan,
    Mute,
    Send(usize),
}

/// Only the render thread mutates the envelope. The control thread borrows
/// the separately allocated atomic for as long as this route plan lives.
pub(super) struct Envelope {
    curve: Curve,
    current: Arc<AtomicU32>,
    page: Vec<f32>,
    past: Vec<f32>,
    cursor: usize,
    valid: usize,
}

impl Envelope {
    pub fn new(curve: Curve, delay: usize) -> Self {
        Self {
            curve,
            current: Arc::new(AtomicU32::new(f32::NAN.to_bits())),
            page: vec![0.; MAX_FRAMES],
            past: vec![0.; delay],
            cursor: 0,
            valid: 0,
        }
    }

    pub fn reader(&self) -> *const AtomicU32 {
        Arc::as_ptr(&self.current)
    }

    pub fn render(&mut self, clock: BeatClock, plan: Plan, n: usize, panic: bool) {
        if panic {
            self.valid = 0;
        }
        self.curve.render(clock, plan, &mut self.page[..n]);
        if n > 0 {
            self.current
                .store(self.page[n - 1].to_bits(), Ordering::Relaxed);
        }
    }

    #[inline]
    pub fn at(&self, i: usize, delay: usize) -> f32 {
        if i >= delay {
            return self.page[i - delay];
        }
        let offset = delay - i;
        if offset > self.valid {
            return self.page[0];
        }
        let tail = if self.cursor < offset {
            self.past.len()
        } else {
            0
        };
        self.past[tail + self.cursor - offset]
    }

    pub fn finish(&mut self, frames: usize) {
        let len = self.past.len();
        if len == 0 {
            return;
        }
        let n = frames.min(len);
        let data = &self.page[frames - n..frames];
        let first = n.min(len - self.cursor);
        self.past[self.cursor..self.cursor + first].copy_from_slice(&data[..first]);
        self.past[..n - first].copy_from_slice(&data[first..]);
        self.cursor = (self.cursor + n) % len;
        self.valid = len.min(self.valid + n);
    }

    pub fn inherit(&mut self, previous: &mut Self) {
        if self.past.len() == previous.past.len() {
            std::mem::swap(&mut self.past, &mut previous.past);
            self.cursor = previous.cursor;
            self.valid = previous.valid;
        }
    }
}
