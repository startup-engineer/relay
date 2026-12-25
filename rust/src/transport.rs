use std::sync::{
    atomic::{AtomicU64, Ordering::SeqCst},
    Arc,
};

const MAX_FRAME: u64 = (1 << 36) - 1;
// At most two wraps per 8192-frame device callback.
const MIN_LOOP: u64 = 4096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u64)]
pub enum Mode {
    Stopped = 0,
    Playing = 1,
    Paused = 2,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(C)]
pub struct Window {
    pub start: u64,
    pub end: u64,
}

impl Window {
    pub(crate) fn valid(self) -> bool {
        self.end <= MAX_FRAME && self.end.saturating_sub(self.start) >= MIN_LOOP
    }

    pub(crate) fn map(self, frame: u64) -> u64 {
        if self.end != 0 && frame >= self.end {
            self.start + (frame - self.end) % (self.end - self.start)
        } else {
            frame
        }
    }
}

// Publish a complete immutable request. Even a retrigger at the same position
// changes the epoch. A loop edit alone never moves the cursor.
#[derive(Clone, Copy)]
struct Request {
    epoch: u64,
    origin: u64,
    mode: Mode,
    bpm: u16,
    window: Window,
}

#[derive(Default)]
struct Shared {
    published_epoch: AtomicU64,
    sequence: AtomicU64,
    host_time: AtomicU64,
    run_start: AtomicU64,
    elapsed: AtomicU64,
    frames: AtomicU64,
    window_start: AtomicU64,
    window_end: AtomicU64,
    end: AtomicU64,
}

pub struct Controller {
    shared: Arc<Shared>,
    writer: relay_exchange::Writer<Request>,
    request: Request,
}

pub struct RenderCursor {
    shared: Arc<Shared>,
    reader: relay_exchange::Reader<Request>,
    request: Request,
    cursor: u64,
    elapsed: u64,
    wrapped: bool,
    was_running: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Block {
    pub start: u64,
    pub running: bool,
    pub rewind: bool,
    pub bpm: u16,
}

/// A single device callback. An exact end-of-block wrap releases sequence
/// notes at offset zero of the next callback, without silencing live input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Plan {
    pub block: Block,
    pub window: Window,
    pub wrapped: bool,
}

impl From<Block> for Plan {
    fn from(block: Block) -> Self {
        Self {
            block,
            window: Window::default(),
            wrapped: false,
        }
    }
}

/// Allocate once, outside the callback. Keep both endpoints alive until output stops.
pub fn transport() -> (Controller, RenderCursor) {
    let shared = Arc::new(Shared::default());
    let (writer, reader) = relay_exchange::channel();
    let request = Request {
        epoch: 0,
        origin: 0,
        mode: Mode::Stopped,
        bpm: 120,
        window: Window::default(),
    };
    (
        Controller {
            shared: shared.clone(),
            writer,
            request,
        },
        RenderCursor {
            shared,
            reader,
            request,
            cursor: 0,
            elapsed: 0,
            wrapped: false,
            was_running: false,
        },
    )
}

impl Controller {
    pub fn bpm(&self) -> u16 {
        self.request.bpm
    }
    pub fn mode(&self) -> Mode {
        self.request.mode
    }

    fn set_mode(&mut self, mode: Mode) {
        self.request.mode = mode;
        self.writer.publish(self.request);
    }

    pub fn play(&mut self) {
        self.set_mode(Mode::Playing);
    }

    pub fn play_from(&mut self, frame: u64) -> bool {
        self.relocate(frame, Mode::Playing)
    }

    pub fn set_loop(&mut self, start: u64, end: u64) -> bool {
        let window = Window { start, end };
        if !window.valid() {
            return false;
        }
        self.request.window = window;
        self.writer.publish(self.request);
        true
    }

    pub fn play_loop(&mut self, start: u64, end: u64) -> bool {
        let window = Window { start, end };
        if !window.valid() {
            return false;
        }
        self.request.window = window;
        self.play_from(start)
    }

    pub fn clear_loop(&mut self) {
        self.request.window = Window::default();
        self.writer.publish(self.request);
    }

    pub fn pause(&mut self) {
        if self.mode() == Mode::Playing {
            self.set_mode(Mode::Paused);
        }
    }

    fn relocate(&mut self, frame: u64, mode: Mode) -> bool {
        if frame > MAX_FRAME {
            return false;
        }
        self.request.epoch = self.request.epoch.wrapping_add(1);
        self.request.origin = frame;
        self.set_mode(mode);
        true
    }

    pub fn seek(&mut self, frame: u64) -> bool {
        self.relocate(frame, self.mode())
    }
    pub fn stop(&mut self) {
        self.relocate(0, Mode::Stopped);
    }

    pub fn set_tempo(&mut self, bpm: u16) -> bool {
        if !(30..=300).contains(&bpm) {
            return false;
        }
        if self.request.bpm != bpm {
            self.request.bpm = bpm;
            self.stop();
        }
        true
    }

    fn rewind_pending(&self) -> bool {
        self.shared.published_epoch.load(SeqCst) != self.request.epoch
    }

    pub fn position(&self) -> u64 {
        if self.rewind_pending() {
            return self.request.origin;
        }
        self.shared.end.load(SeqCst)
    }

    /// Extrapolate on a continuous run clock before folding into the loop.
    /// This also handles a future device timestamp on the far side of a wrap.
    pub fn display_frame(&self, target: u64, frames_per_host_tick: f64) -> f64 {
        let s = &self.shared;
        for _ in 0..3 {
            let stamp = s.sequence.load(SeqCst);
            if stamp & 1 != 0 {
                continue;
            }
            let host = s.host_time.load(SeqCst);
            let start = s.run_start.load(SeqCst);
            let elapsed = s.elapsed.load(SeqCst);
            let frames = s.frames.load(SeqCst);
            let end = s.end.load(SeqCst);
            let window = Window {
                start: s.window_start.load(SeqCst),
                end: s.window_end.load(SeqCst),
            };
            let pending = self.rewind_pending();
            if s.sequence.load(SeqCst) != stamp {
                continue;
            }
            if pending {
                return self.request.origin as f64;
            }
            if host == 0 || target == 0 || frames == 0 {
                return end as f64;
            }
            let delta = i128::from(target) - i128::from(host);
            let frame = start as f64
                + (elapsed as f64 + delta as f64 * frames_per_host_tick)
                    .clamp(0., elapsed.saturating_add(frames) as f64);
            return window.map(frame as u64) as f64 + frame.fract();
        }
        self.position() as f64
    }
}

impl RenderCursor {
    pub fn advance(&mut self, frames: u32, presentation: u64) -> Block {
        self.plan(frames, presentation).block
    }

    /// The sole writer of presentation data. No allocation, locking or retry.
    pub fn plan(&mut self, frames: u32, presentation: u64) -> Plan {
        self.plan_when(frames, presentation, |_| true)
    }

    /// At start or seek, allow the media graph to defer the first block
    /// without consuming transport time. Already-running playback never
    /// waits for disk. The host must bound retries for unavailable media.
    pub fn plan_when(
        &mut self,
        frames: u32,
        presentation: u64,
        ready: impl FnOnce(&Plan) -> bool,
    ) -> Plan {
        let old = self.request;
        self.reader.claim(&mut self.request);
        let request = self.request;
        let rewind = old.epoch != request.epoch;
        if rewind {
            self.cursor = request.origin;
            self.wrapped = false;
        }
        let block = Block {
            start: self.cursor,
            running: request.mode == Mode::Playing,
            rewind,
            bpm: request.bpm,
        };
        // A seek beyond the loop plays freely. A seek before it plays the lead-in.
        let window = if block.running && block.start < request.window.end {
            request.window
        } else {
            Window::default()
        };
        let mut plan = Plan {
            block,
            window,
            wrapped: self.wrapped,
        };
        let anchor = rewind || !self.was_running || old.window != request.window;
        if block.running && (rewind || !self.was_running) && !ready(&plan) {
            plan.block.running = false;
            plan.window = Window::default();
        }
        let block = plan.block;
        let window = plan.window;
        self.was_running = block.running;
        // Keep the last playing anchor while buffered audio drains on pause.
        if !block.running && !rewind {
            return plan;
        }
        let frames = if block.running { u64::from(frames) } else { 0 };
        let next = self.cursor.saturating_add(frames);
        self.cursor = window.map(next);
        self.wrapped = next != self.cursor && self.cursor == window.start;
        let shared = &self.shared;
        shared.sequence.fetch_add(1, SeqCst);
        if anchor {
            self.elapsed = 0;
            shared.run_start.store(block.start, SeqCst);
            shared.window_start.store(window.start, SeqCst);
            shared.window_end.store(window.end, SeqCst);
        }
        shared.elapsed.store(self.elapsed, SeqCst);
        shared.frames.store(frames, SeqCst);
        self.elapsed = self.elapsed.saturating_add(frames);
        shared.host_time.store(presentation, SeqCst);
        shared.end.store(self.cursor, SeqCst);
        if rewind {
            shared.published_epoch.store(request.epoch, SeqCst);
        }
        shared.sequence.fetch_add(1, SeqCst);
        plan
    }
}
