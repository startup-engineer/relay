//! Fixed-capacity playback graph for prepared sampler tracks.
use crate::{
    clip::{clip_channel, Clip, ClipPublisher, Event, PublishedPlayer, MAX_NOTES},
    mixer::{Channel, Error, Mixer, Track, MAX_FRAMES, TRACKS},
    sampler::{Hit, MAX_HITS},
    transport, Controller, RenderCursor,
};

pub const MAX_LIVE: usize = 2048;
// At 8 kHz and 300 BPM the shortest loop lasts 6,400 frames.
// A block touches at most three cycles plus 128 pending releases.
const _: () = assert!(MAX_FRAMES <= 2 * 6400 && MAX_LIVE + 3 * 2 * MAX_NOTES + 128 <= MAX_HITS);

struct Lane {
    player: PublishedPlayer,
    hits: Vec<Hit>,
}

pub struct Session<'a> {
    rate: f64,
    cursor: RenderCursor,
    mixer: Mixer,
    tracks: Vec<Track<'a>>,
    lanes: Vec<Lane>,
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
                tracks: Vec::with_capacity(TRACKS),
                lanes: Vec::with_capacity(TRACKS),
            },
        ))
    }

    /// Setup only. Reserve all scratch space before rendering.
    pub fn add(&mut self, track: Track<'a>, clip: Clip) -> Result<ClipPublisher, Error> {
        if self.tracks.len() == TRACKS {
            return Err(Error::Capacity);
        }
        let (publisher, player) = clip_channel(clip);
        self.tracks.push(track);
        self.lanes.push(Lane {
            player,
            hits: Vec::with_capacity(MAX_HITS),
        });
        Ok(publisher)
    }

    pub fn tracks(&self) -> &[Track<'a>] {
        &self.tracks
    }
    /// Between callbacks, update controls without reordering the clip-to-track bindings.
    pub fn channel_mut(&mut self, index: usize) -> Option<&mut Channel> {
        self.tracks.get_mut(index).map(|track| &mut track.channel)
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
        if frames == 0 || frames > MAX_FRAMES || live.len() != self.tracks.len() {
            return Err(Error::Capacity);
        }
        for (i, (track, events)) in self.tracks.iter().zip(live).enumerate() {
            if !track.channel.valid() {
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
        let mut batches: [&[Hit]; TRACKS] = [&[]; TRACKS];
        for (i, (lane, events)) in self.lanes.iter_mut().zip(live).enumerate() {
            let hits = &mut lane.hits;
            hits.clear();
            let mut schedule = lane.player.begin(&block, self.rate, false, |event| {
                hits.push(Hit::Sequence(event))
            });
            for &event in *events {
                // Native engine dispatches sequence edges before same-frame live input.
                schedule.until(event.offset + 1, |edge| hits.push(Hit::Sequence(edge)));
                hits.push(Hit::Live(event));
            }
            schedule.until(frames as u32, |event| hits.push(Hit::Sequence(event)));
            batches[i] = hits;
        }
        self.mixer
            .render(&block, &mut self.tracks, &batches[..live.len()], output)
    }
}
