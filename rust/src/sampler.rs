//! Finite source and one-shot playback of borrowed, decoded stereo samples.
use crate::{clip::Event, Block};

pub const MAX_SLICES: usize = 32;
pub const MAX_HITS: usize = 6144;
pub const MAX_VOICES: usize = 16;

#[derive(Debug, PartialEq, Eq)]
pub enum Error {
    InvalidMap,
    InvalidBlock,
}

/// Maps normalized cuts to distinct frame boundaries during setup.
pub struct SliceMap {
    root: u8,
    count: usize,
    edges: [usize; MAX_SLICES + 1],
}

impl SliceMap {
    pub fn new(frames: usize, root: u8, cuts: &[f64]) -> Result<Self, Error> {
        if !(2..=MAX_SLICES + 1).contains(&cuts.len())
            || usize::from(root) + cuts.len() - 1 > 128
            || cuts[0] != 0.0
            || cuts[cuts.len() - 1] != 1.0
            || frames > u32::MAX as usize
        {
            return Err(Error::InvalidMap);
        }
        let mut edges = [0; MAX_SLICES + 1];
        for (i, &cut) in cuts.iter().enumerate().skip(1) {
            if !(0.0..=1.0).contains(&cut) {
                return Err(Error::InvalidMap);
            }
            edges[i] = (cut * frames as f64).round() as usize;
            if edges[i] <= edges[i - 1] {
                return Err(Error::InvalidMap);
            }
        }
        Ok(Self {
            root,
            count: cuts.len() - 1,
            edges,
        })
    }

    pub fn divide(frames: usize, root: u8, count: usize) -> Result<Self, Error> {
        if !(1..=MAX_SLICES).contains(&count) {
            return Err(Error::InvalidMap);
        }
        let mut cuts = [0.0; MAX_SLICES + 1];
        for (i, cut) in cuts[..=count].iter_mut().enumerate() {
            *cut = i as f64 / count as f64;
        }
        Self::new(frames, root, &cuts[..=count])
    }

    pub fn boundaries(&self) -> &[usize] {
        &self.edges[..=self.count]
    }
}

#[derive(Clone, Copy, Default, PartialEq, Eq)]
enum Gate {
    #[default]
    Live,
    Sequence,
    Replay,
}

#[derive(Clone, Copy, Default)]
struct Voice {
    begin: usize,
    pos: usize,
    end: usize,
    slice: usize,
    gain: f32,
    serial: u64,
    release: usize,
    gate: Gate,
}

impl Voice {
    fn active(&self) -> bool {
        self.pos < self.end
    }

    fn fade_out(&mut self, fade: usize) {
        if self.release == 0 {
            if fade == 0 {
                self.pos = self.end;
            } else {
                self.release = fade;
            }
        }
    }

    fn mix(&mut self, source: &[[f32; 2]], output: &mut [[f32; 2]], fade: usize) {
        let mut n = output.len().min(self.end - self.pos);
        if self.release > 0 {
            n = n.min(self.release);
        }
        let ramp = fade.min((self.end - self.begin) / 2);
        // Most spans are entirely between fades. A fixed gain and two contiguous
        // slices let the compiler vectorize without testing the envelope per frame.
        if self.release == 0 && self.pos >= self.begin + ramp && self.pos + n <= self.end - ramp {
            for (dst, src) in output[..n].iter_mut().zip(&source[self.pos..self.pos + n]) {
                dst[0] += src[0] * self.gain;
                dst[1] += src[1] * self.gain;
            }
            self.pos += n;
            return;
        }
        for (i, frame) in output[..n].iter_mut().enumerate() {
            let p = self.pos + i;
            let dist = (p - self.begin).min(self.end - 1 - p);
            let mut gain = self.gain;
            if dist < ramp {
                gain *= (dist + 1) as f32 / (ramp + 1) as f32;
            }
            if self.release > 0 {
                gain *= (self.release - i) as f32 / (fade + 1) as f32;
            }
            frame[0] += source[p][0] * gain;
            frame[1] += source[p][1] * gain;
        }
        self.pos += n;
        if self.release > 0 {
            self.release -= n;
            if self.release == 0 {
                self.pos = self.end;
            }
        }
    }
}

#[derive(Clone, Copy)]
pub enum Hit {
    Live(Event),
    Sequence(Event),
    Replay(Event),
    Stop(u32),
}

impl Hit {
    pub(crate) fn offset(&self) -> usize {
        (match self {
            Self::Live(e) | Self::Sequence(e) | Self::Replay(e) => e.offset,
            Self::Stop(frame) => *frame,
        }) as usize
    }
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct State {
    pub mask: u32,
    pub voices: usize,
    pub cursor: usize,
    pub tails: bool,
}

/// Voice state that can persist while the host lends PCM for one block at a time.
#[derive(Default)]
pub struct Playback {
    voices: [Voice; MAX_VOICES],
    choke: bool,
    serial: u64,
    last_slice: usize,
    frames: usize,
}

impl Playback {
    pub fn triggers(&self) -> (u64, usize) {
        (self.serial, self.last_slice)
    }
}

pub struct Sampler<'a> {
    source_cursor: usize,
    source: &'a [[f32; 2]],
    map: SliceMap,
    fade: usize,
    playback: Playback,
}

impl<'a> Sampler<'a> {
    pub fn new(source: &'a [[f32; 2]], map: SliceMap, fade: u16) -> Result<Self, Error> {
        if map.edges[map.count] != source.len() {
            return Err(Error::InvalidMap);
        }
        Ok(Self {
            source,
            map,
            playback: Playback {
                frames: source.len(),
                ..Playback::default()
            },
            fade: fade.into(),
            source_cursor: 0,
        })
    }

    pub fn triggers(&self) -> (u64, usize) {
        self.playback.triggers()
    }

    fn voices(&mut self) -> VoiceBlock<'_> {
        VoiceBlock {
            source: self.source,
            map: &self.map,
            fade: self.fade,
            playback: &mut self.playback,
        }
    }

    /// Add to caller-owned stereo frames. Reject malformed batches before modifying state.
    pub fn render(
        &mut self,
        output: &mut [[f32; 2]],
        hits: &[Hit],
        choke: bool,
    ) -> Result<State, Error> {
        self.voices().render(output, hits, choke)
    }

    /// Next source frame of the finite source. Pause retains it, rewind resets it.
    pub fn source_cursor(&self) -> usize {
        self.source_cursor
    }

    /// Fill one track's scratch buffer from transport time, then overlay hits.
    /// Pausing transport does not silence live keyboard voices.
    pub fn render_track(
        &mut self,
        block: &Block,
        source_enabled: bool,
        output: &mut [[f32; 2]],
        hits: &[Hit],
        choke: bool,
    ) -> Result<State, Error> {
        Self::validate(output.len(), hits)?;
        Ok(self.render_prepared(&(*block).into(), source_enabled, output, hits, choke))
    }

    // Either validated as one complete batch, or merged in offset order by Session.
    pub(crate) fn render_prepared(
        &mut self,
        plan: &crate::Plan,
        source_enabled: bool,
        output: &mut [[f32; 2]],
        hits: &[Hit],
        choke: bool,
    ) -> State {
        debug_assert!(Self::validate(output.len(), hits).is_ok());
        let block = &plan.block;
        if block.rewind {
            self.playback.voices.fill(Voice::default());
            self.source_cursor = 0;
        }
        if block.running && source_enabled {
            let mut frame = block.start;
            let mut remaining = &mut output[..];
            while !remaining.is_empty() {
                let to_boundary = plan
                    .window
                    .end
                    .checked_sub(frame)
                    .filter(|n| *n > 0)
                    .unwrap_or(u64::MAX);
                let count = remaining.len().min(to_boundary as usize);
                let (dst, rest) = remaining.split_at_mut(count);
                let offset = frame.min(self.source.len() as u64) as usize;
                let available = count.min(self.source.len() - offset);
                dst[..available].copy_from_slice(&self.source[offset..offset + available]);
                dst[available..].fill([0.; 2]);
                remaining = rest;
                frame = if count as u64 == to_boundary {
                    plan.window.start
                } else {
                    frame.saturating_add(count as u64)
                };
            }
            let position = frame.min(self.source.len() as u64) as usize;
            self.source_cursor = position;
        } else {
            output.fill([0.; 2]);
        }
        self.voices().mix_hits(output, hits, choke)
    }

    pub(crate) fn validate(frames: usize, hits: &[Hit]) -> Result<(), Error> {
        if hits.len() > MAX_HITS
            || hits.iter().any(|h| h.offset() >= frames)
            || hits.windows(2).any(|w| w[0].offset() > w[1].offset())
        {
            return Err(Error::InvalidBlock);
        }
        Ok(())
    }
}

/// Borrow the existing voices in place for one block of decoded PCM.
pub struct VoiceBlock<'a> {
    source: &'a [[f32; 2]],
    map: &'a SliceMap,
    fade: usize,
    playback: &'a mut Playback,
}

impl Playback {
    pub fn bind<'a>(
        &'a mut self,
        source: &'a [[f32; 2]],
        map: &'a SliceMap,
        fade: u16,
    ) -> Result<VoiceBlock<'a>, Error> {
        if map.edges[map.count] != source.len() {
            return Err(Error::InvalidMap);
        }
        if self.frames != source.len() {
            *self = Playback {
                frames: source.len(),
                ..Playback::default()
            };
        }
        Ok(VoiceBlock {
            source,
            map,
            fade: fade.into(),
            playback: self,
        })
    }
}

impl VoiceBlock<'_> {
    pub fn triggers(&self) -> (u64, usize) {
        self.playback.triggers()
    }

    /// Add to caller-owned stereo frames. Reject malformed batches before modifying state.
    pub fn render(
        &mut self,
        output: &mut [[f32; 2]],
        hits: &[Hit],
        choke: bool,
    ) -> Result<State, Error> {
        Sampler::validate(output.len(), hits)?;
        Ok(self.mix_hits(output, hits, choke))
    }

    fn release_others(&mut self, keep: Option<u64>) {
        for v in &mut self.playback.voices {
            if v.active() && Some(v.serial) != keep && v.release == 0 {
                // Simultaneous hits haven't emitted a sample to fade yet.
                v.fade_out(if v.pos == v.begin { 0 } else { self.fade });
            }
        }
    }

    fn hit(&mut self, hit: &Hit) {
        let (event, gate) = match hit {
            Hit::Live(e) => (e, Gate::Live),
            Hit::Sequence(e) => (e, Gate::Sequence),
            Hit::Replay(e) => (e, Gate::Replay),
            Hit::Stop(_) => {
                self.playback.voices.fill(Voice::default());
                return;
            }
        };
        let Some(index) = event.key.checked_sub(self.map.root) else {
            return;
        };
        let slice = usize::from(index);
        if slice >= self.map.count || event.velocity > 127 {
            return;
        }
        if event.velocity == 0 {
            if gate != Gate::Live {
                for v in &mut self.playback.voices {
                    if v.active() && v.gate == gate && v.slice == slice {
                        v.fade_out(self.fade);
                    }
                }
            }
            return;
        }
        if self.playback.choke {
            self.release_others(None);
        }
        let mut slot = 0;
        for (i, v) in self.playback.voices.iter().enumerate() {
            if !v.active() {
                slot = i;
                break;
            }
            if v.serial < self.playback.voices[slot].serial {
                slot = i;
            }
        }
        self.playback.serial = self.playback.serial.wrapping_add(1);
        self.playback.last_slice = slice;
        let begin = self.map.edges[slice];
        self.playback.voices[slot] = Voice {
            begin,
            pos: begin,
            end: self.map.edges[slice + 1],
            slice,
            gain: f32::from(event.velocity) / 127.0,
            serial: self.playback.serial,
            release: 0,
            gate,
        };
    }

    fn mix(&mut self, span: &mut [[f32; 2]]) {
        if span.is_empty() {
            return;
        }
        for v in &mut self.playback.voices {
            if v.active() {
                v.mix(self.source, span, self.fade);
            }
        }
    }

    fn mix_hits(&mut self, output: &mut [[f32; 2]], hits: &[Hit], choke: bool) -> State {
        if choke && !self.playback.choke {
            let keep = self
                .playback
                .voices
                .iter()
                .filter(|v| v.active() && v.release == 0)
                .map(|v| v.serial)
                .max();
            self.release_others(keep);
        }
        self.playback.choke = choke;
        let mut frame = 0;
        for hit in hits {
            let next = hit.offset();
            self.mix(&mut output[frame..next]);
            self.hit(hit);
            frame = next;
        }
        self.mix(&mut output[frame..]);
        let mut state = State::default();
        let mut newest = 0;
        for v in &self.playback.voices {
            if !v.active() {
                continue;
            }
            if v.release > 0 {
                state.tails = true;
                continue;
            }
            state.voices += 1;
            state.mask |= 1 << v.slice;
            if v.serial > newest {
                newest = v.serial;
                state.cursor = v.pos;
            }
        }
        state
    }
}
