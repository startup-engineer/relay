//! Fixed-capacity playback graph for prepared sampler tracks.
mod controls;
use crate::{
    clip::{clip_channel, Clip, ClipPublisher, Event, PublishedPlayer, MAX_NOTES},
    mixer::{Channel, Error, Mixer, Track, MAX_FRAMES, TRACKS},
    sampler::{Hit, MAX_HITS},
    transport, Controller, RenderCursor,
};
pub use controls::{InvalidControls, TrackController, TrackControls};

pub const MAX_LIVE: usize = 2048;
// At 8 kHz and 300 BPM the shortest loop lasts 6,400 frames.
// A block touches at most three cycles plus 128 pending releases.
const _: () = assert!(MAX_FRAMES <= 2 * 6400 && MAX_LIVE + 3 * 2 * MAX_NOTES + 128 <= MAX_HITS);

// Each scheduler stays bound to the sampler it controls.
struct Lane<'a> {
    track: Track<'a>,
    player: PublishedPlayer,
    controls: Option<controls::Reader>,
}

pub struct Session<'a> {
    rate: f64,
    cursor: RenderCursor,
    mixer: Mixer,
    lanes: Vec<Lane<'a>>,
    hits: Vec<Hit>,
}

impl<'a> Session<'a> {
    /// Create on the control thread. The controller may move independently.
    pub fn new(rate: f64, mixer: Mixer) -> Option<(Controller, Self)> {
        if !rate.is_finite() || rate < 8000. {
            return None;
        }
        let (control, cursor) = transport();
        Some((
            control,
            Self {
                rate,
                cursor,
                mixer,
                hits: Vec::with_capacity(MAX_HITS),
                lanes: Vec::with_capacity(TRACKS),
            },
        ))
    }

    /// Setup only. Reserve all scratch space before rendering.
    pub fn add(&mut self, track: Track<'a>, clip: Clip) -> Result<ClipPublisher, Error> {
        if self.lanes.len() == TRACKS {
            return Err(Error::Capacity);
        }
        let (publisher, player) = clip_channel(clip);
        self.lanes.push(Lane {
            track,
            player,
            controls: None,
        });
        Ok(publisher)
    }

    pub fn track(&self, index: usize) -> Option<&Track<'a>> {
        self.lanes.get(index).map(|lane| &lane.track)
    }
    /// Setup only. Move this track's sole writer to the control thread.
    pub fn take_controller(&mut self, index: usize) -> Option<TrackController> {
        let lane = self.lanes.get_mut(index)?;
        if lane.controls.is_some() || !lane.track.channel.valid() {
            return None;
        }
        let (writer, reader) = controls::channel(TrackControls::from_track(&lane.track));
        lane.controls = Some(reader);
        Some(writer)
    }

    /// Direct edits are available until a separate controller takes ownership.
    pub fn channel_mut(&mut self, index: usize) -> Option<&mut Channel> {
        self.lanes
            .get_mut(index)
            .filter(|lane| lane.controls.is_none())
            .map(|lane| &mut lane.track.channel)
    }

    /// One offset-sorted live event slice per track. Invalid input leaves the
    /// transport, pending clip edits and output buffer untouched.
    pub fn render(
        &mut self,
        presentation: u64,
        live: &[&[Event]],
        output: &mut [[f32; 2]],
    ) -> Result<f32, Error> {
        let frames = output.len();
        if frames == 0 || frames > MAX_FRAMES || live.len() != self.lanes.len() {
            return Err(Error::Capacity);
        }
        for (i, (lane, events)) in self.lanes.iter().zip(live).enumerate() {
            if !lane.track.channel.valid() {
                return Err(Error::InvalidChannel(i));
            }
            if events.len() > MAX_LIVE
                || events
                    .iter()
                    .any(|e| e.offset as usize >= frames || e.key > 127 || e.velocity > 127)
                || events
                    .windows(2)
                    .any(|pair| pair[0].offset > pair[1].offset)
            {
                return Err(Error::InvalidHits(i));
            }
        }
        let block = self.cursor.advance(frames as u32, presentation);
        // Snapshot all pending edits before rendering the first track.
        let mut any_solo = false;
        for lane in &mut self.lanes {
            if let Some(reader) = &mut lane.controls {
                reader.apply(&mut lane.track);
            }
            any_solo |= lane.track.channel.solo;
            lane.player.refresh();
        }
        output.fill([0.; 2]);
        // A lane is fully mixed before the next one reuses its event buffer.
        let hits = &mut self.hits;
        for (lane, events) in self.lanes.iter_mut().zip(live) {
            hits.clear();
            let mut schedule = lane
                .player
                .current()
                .begin(&block, self.rate, false, |event| {
                    hits.push(Hit::Sequence(event))
                });
            for &event in *events {
                // Native engine dispatches sequence edges before same-frame live input.
                schedule.until(event.offset + 1, |edge| hits.push(Hit::Sequence(edge)));
                hits.push(Hit::Live(event));
            }
            schedule.until(frames as u32, |event| hits.push(Hit::Sequence(event)));
            self.mixer
                .mix_track(&block, &mut lane.track, hits, any_solo, output);
        }
        Ok(self.mixer.finish(output))
    }
}
