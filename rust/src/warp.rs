//! Clip-local musical anchors compiled to absolute playback frames.
//! Source coordinates always refer to the original file, before rate conversion.
use crate::BeatClock;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Marker {
    pub tick: u64,
    pub source_frame: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MapError {
    MissingEndpoints,
    OutsideSource,
    NonIncreasing,
    TimelineOverflow,
}

#[derive(Debug)]
pub struct WarpMap {
    // (absolute output frame, original source frame), including the exclusive end.
    points: Vec<(u64, u64)>,
}

impl WarpMap {
    /// Prepare off the render thread. A trim can start partway into the file.
    pub fn compile(
        clock: BeatClock,
        start_tick: u64,
        source_frames: u64,
        markers: &[Marker],
    ) -> Result<Self, MapError> {
        if markers.len() < 2 || markers[0].tick != 0 {
            return Err(MapError::MissingEndpoints);
        }
        let mut points = Vec::with_capacity(markers.len());
        for m in markers {
            if m.source_frame > source_frames {
                return Err(MapError::OutsideSource);
            }
            let tick = start_tick
                .checked_add(m.tick)
                .ok_or(MapError::TimelineOverflow)?;
            let frame = clock.frame(tick);
            if frame == u64::MAX {
                return Err(MapError::TimelineOverflow);
            }
            if let Some(&(prev, source)) = points.last() {
                if frame <= prev || m.source_frame <= source {
                    return Err(MapError::NonIncreasing);
                }
            }
            points.push((frame, m.source_frame));
        }
        Ok(Self { points })
    }

    pub fn output_frames(&self) -> impl Iterator<Item = u64> + '_ {
        self.points.iter().map(|&(frame, _)| frame)
    }

    /// Random access for seeks and waveform geometry. The terminal anchor
    /// is a valid boundary, never a sample to read.
    pub fn source_at(&self, frame: u64) -> Option<f64> {
        Self::interpolate(&self.points, frame, |(output, source)| (output, source))
    }

    pub fn output_at(&self, source_frame: u64) -> Option<f64> {
        Self::interpolate(&self.points, source_frame, |(output, source)| {
            (source, output)
        })
    }

    fn interpolate(
        points: &[(u64, u64)],
        x: u64,
        axes: impl Fn((u64, u64)) -> (u64, u64),
    ) -> Option<f64> {
        let i = points.partition_point(|&p| axes(p).0 < x);
        let (x1, y1) = axes(*points.get(i)?);
        if x == x1 {
            return Some(y1 as f64);
        }
        let (x0, y0) = axes(points[i.checked_sub(1)?]);
        Some(y0 as f64 + (x - x0) as f64 * (y1 - y0) as f64 / (x1 - x0) as f64)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::PPQ;
    fn m(tick: u64, source_frame: u64) -> Marker {
        Marker { tick, source_frame }
    }

    #[test]
    fn trimmed_stereo_loop_has_exact_boundaries_and_invertible_segments() {
        let clock = BeatClock::new(48000., 120).unwrap();
        let map = WarpMap::compile(
            clock,
            PPQ,
            48000,
            &[m(0, 8000), m(PPQ, 16000), m(2 * PPQ, 48000)],
        )
        .unwrap();
        assert_eq!(map.source_at(23999), None);
        assert_eq!(map.source_at(72001), None);
        assert_eq!(map.output_at(7999), None);
        for (frame, source) in [
            (24000, 8000),
            (36000, 12000),
            (48000, 16000),
            (60000, 32000),
            (72000, 48000),
        ] {
            assert_eq!(map.source_at(frame), Some(source as f64));
            assert_eq!(map.output_at(source), Some(frame as f64));
        }
    }

    #[test]
    fn tempo_and_rate_changes_round_absolute_ticks_once() {
        let markers = [m(0, 0), m(PPQ, 22050), m(2 * PPQ, 44100)];
        for (rate, bpm) in [(44100., 137), (48000., 129), (96000., 93)] {
            let clock = BeatClock::new(rate, bpm).unwrap();
            let start = PPQ * 1001 + 79;
            let map = WarpMap::compile(clock, start, 44100, &markers).unwrap();
            for marker in markers {
                assert_eq!(
                    map.source_at(clock.frame(start + marker.tick)),
                    Some(marker.source_frame as f64)
                );
            }
        }
    }

    #[test]
    fn rejects_invalid_edits() {
        let build = |markers: &[Marker]| {
            WarpMap::compile(BeatClock::new(48000., 120).unwrap(), 0, 100, markers).unwrap_err()
        };
        assert_eq!(build(&[]), MapError::MissingEndpoints);
        assert_eq!(build(&[m(1, 0), m(2, 2)]), MapError::MissingEndpoints);
        assert_eq!(build(&[m(0, 0), m(2, 101)]), MapError::OutsideSource);
        assert_eq!(build(&[m(0, 0), m(0, 3)]), MapError::NonIncreasing);
        assert_eq!(build(&[m(0, 4), m(2, 3)]), MapError::NonIncreasing);
        assert_eq!(
            build(&[m(0, 0), m(u64::MAX, 3)]),
            MapError::TimelineOverflow
        );
    }
}
