//! Offline stereo mixer. Track order defines the summation order.
mod meter;
use crate::{
    sampler::{Hit, Sampler, State},
    Block,
};
pub use meter::Meter;

pub const TRACKS: usize = 32;
pub const MAX_FRAMES: usize = 8192;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    Capacity,
    InvalidChannel(usize),
    InvalidHits(usize),
}

#[derive(Debug, Copy, Clone, PartialEq)]
pub struct Channel {
    pub gain: f32,
    pub pan: f32,
    pub mute: bool,
    pub solo: bool,
}

impl Default for Channel {
    fn default() -> Self {
        Self {
            gain: 0.6,
            pan: 0.,
            mute: false,
            solo: false,
        }
    }
}

impl Channel {
    pub(crate) fn valid(self) -> bool {
        (0.0..=1.0).contains(&self.gain) && (-1.0..=1.0).contains(&self.pan)
    }
    pub fn gains(self, any_solo: bool) -> [f32; 2] {
        if self.mute || (any_solo && !self.solo) {
            return [0.; 2];
        }
        [
            self.gain * (1. - self.pan.max(0.)),
            self.gain * (1. + self.pan.min(0.)),
        ]
    }
}

/// Persistent one-shot state, source playback, fader and peak history for a track.
pub struct Track<'a> {
    pub sampler: Sampler<'a>,
    pub channel: Channel,
    pub source_enabled: bool,
    pub choke: bool,
    state: State,
    interval_peak: [f32; 2],
    block_peak: f32,
    meter: Option<meter::Writer>,
}

impl<'a> Track<'a> {
    pub fn new(sampler: Sampler<'a>) -> Self {
        Self {
            sampler,
            channel: Channel::default(),
            source_enabled: false,
            choke: false,
            state: State::default(),
            interval_peak: [0.; 2],
            block_peak: 0.,
            meter: None,
        }
    }

    /// Create a track with an independent display meter outside the audio callback.
    pub fn metered(sampler: Sampler<'a>) -> (Self, Meter) {
        let (writer, reader) = meter::channel();
        let mut track = Self::new(sampler);
        track.meter = Some(writer);
        (track, reader)
    }

    pub fn state(&self) -> &State {
        &self.state
    }
    pub fn block_peak(&self) -> f32 {
        self.block_peak
    }

    /// Offline meter handoff. Take the maximum since the previous drain.
    pub fn drain_peaks(&mut self) -> [f32; 2] {
        std::mem::take(&mut self.interval_peak)
    }

    fn sum(&mut self, source: &[[f32; 2]], output: &mut [[f32; 2]], any_solo: bool) {
        let gains = self.channel.gains(any_solo);
        let mut peak = [0f32; 2];
        for (src, dst) in source.iter().zip(output) {
            for c in 0..2 {
                let sample = src[c] * gains[c];
                dst[c] += sample;
                peak[c] = peak[c].max(sample.abs());
            }
        }
        self.block_peak = peak[0].max(peak[1]);
        if let Some(writer) = &mut self.meter {
            writer.publish(peak);
        }
        for (interval, value) in self.interval_peak.iter_mut().zip(peak) {
            *interval = interval.max(value);
        }
    }
}

pub struct Mixer {
    scratch: Box<[[f32; 2]]>,
    master: Option<meter::Writer>,
}

impl Default for Mixer {
    /// Allocate once before entering the render loop.
    fn default() -> Self {
        Self {
            master: None,
            scratch: vec![[0.; 2]; MAX_FRAMES].into_boxed_slice(),
        }
    }
}

impl Mixer {
    /// Create a mixer with a pre-clamp stereo master meter.
    pub fn metered() -> (Self, Meter) {
        let (writer, reader) = meter::channel();
        (
            Self {
                master: Some(writer),
                ..Self::default()
            },
            reader,
        )
    }

    /// Render every track against the same transport block, including muted
    /// tracks so that voice positions stay current. Return the pre-clamp peak.
    pub fn render(
        &mut self,
        block: &Block,
        tracks: &mut [Track<'_>],
        hits: &[&[Hit]],
        output: &mut [[f32; 2]],
    ) -> Result<f32, Error> {
        if tracks.len() > TRACKS || hits.len() != tracks.len() || output.len() > MAX_FRAMES {
            return Err(Error::Capacity);
        }
        // Preflight the entire batch before advancing even the first voice.
        let mut any_solo = false;
        for (i, (track, events)) in tracks.iter().zip(hits).enumerate() {
            let channel = track.channel;
            if !channel.valid() {
                return Err(Error::InvalidChannel(i));
            }
            Sampler::validate(output.len(), events).map_err(|_| Error::InvalidHits(i))?;
            any_solo |= channel.solo;
        }
        output.fill([0.; 2]);
        for (track, events) in tracks.iter_mut().zip(hits) {
            self.mix_track(&(*block).into(), track, events, any_solo, output);
        }
        Ok(self.finish(output))
    }

    /// Call only after validating all channels and events for the block.
    pub(crate) fn mix_track(
        &mut self,
        plan: &crate::Plan,
        track: &mut Track<'_>,
        events: &[Hit],
        any_solo: bool,
        output: &mut [[f32; 2]],
    ) {
        let scratch = &mut self.scratch[..output.len()];
        track.state =
            track
                .sampler
                .render_prepared(plan, track.source_enabled, scratch, events, track.choke);
        track.sum(scratch, output, any_solo);
    }

    pub(crate) fn finish(&mut self, output: &mut [[f32; 2]]) -> f32 {
        let mut peak = [0f32; 2];
        for frame in output {
            for c in 0..2 {
                peak[c] = peak[c].max(frame[c].abs());
                frame[c] = frame[c].clamp(-1., 1.);
            }
        }
        if let Some(writer) = &mut self.master {
            writer.publish(peak);
        }
        peak[0].max(peak[1])
    }
}
