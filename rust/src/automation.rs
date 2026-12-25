//! Arrangement automation. A lane belongs to a track. Resolve target IDs and
//! validate plug-in ranges on the control thread before publishing the curve.
use crate::{
    project::{Device, Project},
    BeatClock, Plan,
};
use std::{collections::BTreeMap, sync::Arc};

#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Target {
    Gain,
    Pan,
    Send { return_id: String },
    Instrument { parameter: u32 },
    Insert { device_id: [u8; 16], parameter: u32 },
}

impl Target {
    /// Structural validation only. The AU host owns parameter availability
    /// and the route compiler owns cycle checks.
    pub fn exists(&self, project: &Project, track_id: &str) -> bool {
        let Some(track) = project.tracks().iter().find(|t| t.id == track_id) else {
            return false;
        };
        match self {
            Self::Gain | Self::Pan => true,
            Self::Send { return_id } => {
                return_id != track_id
                    && project
                        .tracks()
                        .iter()
                        .any(|t| t.id == *return_id && matches!(t.device, Device::Return))
            }
            Self::Instrument { .. } => matches!(track.device, Device::Instrument),
            Self::Insert { device_id, .. } => track.inserts.iter().any(|fx| fx.id == *device_id),
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub enum Edit {
    Add(Point),
    Replace { tick: u32, point: Point },
    Delete(u32),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Shape {
    Hold,
    Linear,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Point {
    pub tick: u32,
    pub value: f64,
    /// Interpolation from this point to the next.
    pub shape: Shape,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    Missing,
    Occupied,
    Empty,
    Order,
    Value,
    Range,
}

/// Cheap to share across document drafts. Delete a lane to use its manual value.
#[derive(Clone, Debug)]
pub struct Curve {
    points: Arc<[Point]>,
    min: f64,
    max: f64,
}

impl Curve {
    pub fn new(points: Vec<Point>, min: f64, max: f64) -> Result<Self, Error> {
        if points.is_empty() {
            return Err(Error::Empty);
        }
        if !(min as f32).is_finite() || !(max as f32).is_finite() || min >= max {
            return Err(Error::Range);
        }
        if points.iter().any(|p| !(min..=max).contains(&p.value)) {
            return Err(Error::Value);
        }
        if points.windows(2).any(|p| p[0].tick >= p[1].tick) {
            return Err(Error::Order);
        }
        Ok(Self {
            points: points.into(),
            min,
            max,
        })
    }

    pub fn points(&self) -> &[Point] {
        &self.points
    }

    /// Resolve edits in order on a private draft. Retain the original curve
    /// for undo. A collision or stale point rejects the entire batch.
    pub fn edited(&self, edits: &[Edit]) -> Result<Self, Error> {
        if edits.is_empty() {
            return Ok(self.clone());
        }
        // A batch of moves in a long lane must not shift a vector per point.
        let mut draft: BTreeMap<_, _> = self.points.iter().map(|p| (p.tick, *p)).collect();
        for edit in edits {
            if let Edit::Delete(tick) | Edit::Replace { tick, .. } = *edit {
                draft.remove(&tick).ok_or(Error::Missing)?;
            }
            if let Edit::Add(point) | Edit::Replace { point, .. } = *edit {
                if !(self.min..=self.max).contains(&point.value) {
                    return Err(Error::Value);
                }
                if draft.insert(point.tick, point).is_some() {
                    return Err(Error::Occupied);
                }
            }
        }
        Self::new(draft.into_values().collect(), self.min, self.max)
    }

    /// A seek and a sequential block use exactly the same absolute frame math.
    /// Keep endpoint values outside the curve. A paused transport holds position.
    pub fn render(&self, clock: BeatClock, plan: Plan, mut out: &mut [f32]) {
        let mut frame = plan.block.start;
        if !plan.block.running && !out.is_empty() {
            self.contiguous(clock, frame, &mut out[..1]);
            let held = out[0];
            out.fill(held);
            return;
        }
        let window = plan.window;
        let looping = window.start < window.end && frame < window.end;
        while !out.is_empty() {
            let n = if looping {
                out.len().min((window.end - frame) as usize)
            } else {
                out.len()
            };
            let (part, rest) = out.split_at_mut(n);
            self.contiguous(clock, frame, part);
            out = rest;
            frame = window.start;
        }
    }

    fn contiguous(&self, clock: BeatClock, mut frame: u64, mut out: &mut [f32]) {
        let at = |p: &Point| clock.frame(u64::from(p.tick));
        let mut next = self.points.partition_point(|p| at(p) <= frame);
        while let Some(right) = self.points.get(next) {
            let end = at(right);
            let count = out.len().min((end - frame) as usize);
            let (span, rest) = out.split_at_mut(count);
            if next == 0 {
                span.fill(right.value as f32);
            } else {
                let left = self.points[next - 1];
                match left.shape {
                    Shape::Hold => span.fill(left.value as f32),
                    Shape::Linear => {
                        let start = at(&left);
                        let slope = (right.value - left.value) / (end - start) as f64;
                        for (i, value) in span.iter_mut().enumerate() {
                            *value =
                                (left.value + slope * ((frame - start) as f64 + i as f64)) as f32;
                        }
                    }
                }
            }
            if rest.is_empty() {
                return;
            }
            frame = end;
            next += 1;
            out = rest;
        }
        out.fill(self.points[next - 1].value as f32);
    }
}
