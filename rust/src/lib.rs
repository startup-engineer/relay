//! Relay's 4/4 clock and block transport. No device or plug-in dependencies.

pub mod automation;
pub mod clip;
pub mod graph;
pub mod midi_take;
pub mod mixer;
pub mod project;
pub mod sampler;
pub mod session;
pub mod warp;
mod transport;
pub use transport::{transport, Block, Controller, Mode, Plan, RenderCursor, Window};

pub const PPQ: u64 = 960;
pub const BAR: u64 = 4 * PPQ;

#[derive(Clone, Copy, Debug)]
pub struct BeatClock {
    frames_per_tick: f64,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Position {
    pub bar: u64,
    pub beat: u64,
    pub tick: u64,
}

impl BeatClock {
    /// Require at least one sample per tick so the inverse is unambiguous.
    pub fn new(rate: f64, bpm: u16) -> Option<Self> {
        let frames_per_tick = rate * 60.0 / (f64::from(bpm) * PPQ as f64);
        ((30..=300).contains(&bpm) && frames_per_tick.is_finite() && frames_per_tick >= 1.0)
            .then_some(Self { frames_per_tick })
    }

    /// Round once at the absolute event time to avoid cumulative drift.
    pub fn frame(self, tick: u64) -> u64 {
        (tick as f64 * self.frames_per_tick).round() as u64
    }

    fn floor_tick(self, frame: u64) -> u64 {
        (frame as f64 / self.frames_per_tick) as u64
    }

    /// First event tick belonging to this frame or later.
    pub fn lower(self, frame: u64) -> u64 {
        let t = self.floor_tick(frame);
        t.saturating_add(u64::from(self.frame(t) < frame))
    }

    /// Combine exclusive ends without rounding an audio edge out to a grid tick.
    /// The tick is the first event boundary at or after the exact end frame.
    pub fn song_end(self, audio_frames: u64, musical_ticks: u64) -> (u64, u64) {
        let frame = audio_frames.max(self.frame(musical_ticks));
        (frame, self.lower(frame))
    }

    pub fn position(self, frame: u64) -> Position {
        let t = self.floor_tick(frame);
        let next = t.saturating_add(1);
        let t = if self.frame(next) <= frame { next } else { t };
        Position {
            bar: 1 + t / BAR,
            beat: 1 + t % BAR / PPQ,
            tick: t % PPQ,
        }
    }

    pub fn snap(tick: u64, grid: u32) -> u64 {
        let grid = u64::from(grid);
        if grid == 0 {
            return tick;
        }
        tick.saturating_add(grid / 2) / grid * grid
    }
}
pub mod effects;
pub mod routing;
