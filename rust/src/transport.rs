use std::sync::{
    atomic::{AtomicU64, Ordering::SeqCst},
    Arc,
};

// A single command word makes a tempo edit and the accompanying rewind indivisible.
const MODE_MASK: u64 = 3;
const EPOCH: u64 = 1 << 11;
const BPM_MASK: u64 = (EPOCH - 1) >> 2;
// Low 11 bits hold mode/tempo, then 36 bits of target and a 17-bit
// serial so even a repeat seek to the same frame resets the cursor.
const SERIAL: u64 = EPOCH << 36;
const MAX_FRAME: u64 = SERIAL / EPOCH - 1;

fn origin(word: u64) -> u64 {
    word / EPOCH & MAX_FRAME
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u64)]
pub enum Mode {
    Stopped = 0,
    Playing = 1,
    Paused = 2,
}

impl Mode {
    fn from_request(word: u64) -> Self {
        match word & MODE_MASK {
            1 => Self::Playing,
            2 => Self::Paused,
            _ => Self::Stopped,
        }
    }
}

#[derive(Default)]
struct Shared {
    request: AtomicU64,
    published_epoch: AtomicU64,
    sequence: AtomicU64,
    host_time: AtomicU64,
    first: AtomicU64,
    run_start: AtomicU64,
    end: AtomicU64,
}

pub struct Controller(Arc<Shared>);

pub struct RenderCursor {
    shared: Arc<Shared>,
    epoch: u64,
    cursor: u64,
    was_running: bool,
}

#[derive(Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Block {
    pub start: u64,
    pub running: bool,
    pub rewind: bool,
    pub bpm: u16,
}

/// Allocate once, outside the callback. Keep both endpoints alive until output stops.
pub fn transport() -> (Controller, RenderCursor) {
    let shared = Arc::new(Shared {
        request: AtomicU64::new(120 << 2),
        ..Shared::default()
    });
    (
        Controller(shared.clone()),
        RenderCursor {
            shared,
            epoch: 0,
            cursor: 0,
            was_running: false,
        },
    )
}

impl Controller {
    pub fn bpm(&self) -> u16 {
        ((self.0.request.load(SeqCst) >> 2) & BPM_MASK) as u16
    }

    pub fn mode(&self) -> Mode {
        Mode::from_request(self.0.request.load(SeqCst))
    }

    fn set_mode(&mut self, mode: Mode) {
        let word = self.0.request.load(SeqCst);
        self.0
            .request
            .store((word & !MODE_MASK) | mode as u64, SeqCst);
    }

    pub fn play(&mut self) {
        self.set_mode(Mode::Playing);
    }

    /// Publish the restart position and playing mode in one command. The
    /// render thread must never observe a paused seek between the two.
    pub fn play_from(&mut self, frame: u64) -> bool {
        if frame > MAX_FRAME {
            return false;
        }
        self.relocate(frame, self.bpm(), Mode::Playing);
        true
    }

    pub fn pause(&mut self) {
        if self.mode() == Mode::Playing {
            self.set_mode(Mode::Paused);
        }
    }

    fn relocate(&mut self, frame: u64, bpm: u16, mode: Mode) {
        let word = self.0.request.load(SeqCst);
        let serial = (word & !(SERIAL - 1)).wrapping_add(SERIAL);
        let next = serial | (frame * EPOCH) | (u64::from(bpm) << 2) | mode as u64;
        self.0.request.store(next, SeqCst);
    }

    pub fn seek(&mut self, frame: u64) -> bool {
        if frame > MAX_FRAME {
            return false;
        }
        self.relocate(frame, self.bpm(), self.mode());
        true
    }

    pub fn stop(&mut self) {
        self.relocate(0, self.bpm(), Mode::Stopped);
    }

    pub fn set_tempo(&mut self, bpm: u16) -> bool {
        if !(30..=300).contains(&bpm) {
            return false;
        }
        let word = self.0.request.load(SeqCst);
        if (word >> 2) & BPM_MASK != u64::from(bpm) {
            self.relocate(0, bpm, Mode::Stopped);
        }
        true
    }

    fn rewind_pending(&self) -> bool {
        self.0.published_epoch.load(SeqCst) != self.0.request.load(SeqCst) / EPOCH
    }

    pub fn position(&self) -> u64 {
        if self.rewind_pending() {
            return origin(self.0.request.load(SeqCst));
        }
        self.0.end.load(SeqCst)
    }

    /// UI-only bounded retry. A stalled device cannot move the playhead past rendered audio.
    pub fn display_frame(&self, target: u64, frames_per_host_tick: f64) -> f64 {
        for _ in 0..3 {
            let stamp = self.0.sequence.load(SeqCst);
            if stamp & 1 != 0 {
                continue;
            }
            let host = self.0.host_time.load(SeqCst);
            let first = self.0.first.load(SeqCst);
            let run_start = self.0.run_start.load(SeqCst);
            let end = self.0.end.load(SeqCst);
            let pending = self.rewind_pending();
            if self.0.sequence.load(SeqCst) != stamp {
                continue;
            }
            if pending {
                return origin(self.0.request.load(SeqCst)) as f64;
            }
            if host == 0 || target == 0 || first == end {
                return end as f64;
            }
            let delta = i128::from(target) - i128::from(host);
            return (first as f64 + delta as f64 * frames_per_host_tick)
                .clamp(run_start as f64, end as f64);
        }
        self.position() as f64
    }
}

impl RenderCursor {
    /// The sole writer of presentation data. No allocation, locking or retry.
    pub fn advance(&mut self, frames: u32, presentation: u64) -> Block {
        let shared = &self.shared;
        let request = shared.request.load(SeqCst);
        let epoch = request / EPOCH;
        let rewind = epoch != self.epoch;
        if rewind {
            self.epoch = epoch;
            self.cursor = origin(request);
        }
        let block = Block {
            start: self.cursor,
            running: Mode::from_request(request) == Mode::Playing,
            rewind,
            bpm: ((request >> 2) & BPM_MASK) as u16,
        };
        let resumed = block.running && !self.was_running;
        self.was_running = block.running;
        // Keep the last playing anchor while buffered audio drains on pause.
        if !block.running && !rewind {
            return block;
        }
        if block.running {
            self.cursor = self.cursor.saturating_add(u64::from(frames));
        }
        shared.sequence.fetch_add(1, SeqCst);
        // A future presentation timestamp may extrapolate into an earlier
        // block of this run, but never into a preceding run.
        if rewind || resumed {
            shared.run_start.store(block.start, SeqCst);
        }
        shared.first.store(block.start, SeqCst);
        shared.host_time.store(presentation, SeqCst);
        shared.end.store(self.cursor, SeqCst);
        if rewind {
            shared.published_epoch.store(epoch, SeqCst);
        }
        shared.sequence.fetch_add(1, SeqCst);
        block
    }
}
