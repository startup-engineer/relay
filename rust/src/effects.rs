//! Ordered stereo inserts. The caller lends one pair of ping-pong buffers per
//! render worker. The plan owns only render state, never plug-in lifetimes.
use crate::routing::{Delay, MAX_LATENCY};
const MAX_INSERTS: usize = 32;
const RAMP: u32 = 64;

pub type Stereo<'a> = [&'a mut [f32]; 2];
struct Stage<D> {
    device: D,
    bypass: bool,
    wet: u32,
    dry: Delay,
}

pub struct Chain<D> {
    stages: Vec<Stage<D>>,
}

impl<D> Chain<D> {
    /// Allocate compensation storage only during preparation.
    pub fn prepare(devices: impl IntoIterator<Item = (D, bool, u32)>) -> Option<Self> {
        let mut stages = Vec::new();
        let mut total = 0u32;
        for (device, bypass, latency) in devices {
            total = total.checked_add(latency)?;
            if total > MAX_LATENCY || stages.len() == MAX_INSERTS {
                return None;
            }
            stages.push(Stage {
                device,
                dry: Delay::new(latency),
                bypass,
                wet: if bypass { 0 } else { RAMP },
            });
        }
        Some(Self { stages })
    }

    /// Exclusive publication. Reordering an existing processor mid-ramp
    /// must not jump its gain or restart its transition.
    pub fn inherit(&mut self, old: &mut Self, same: impl Fn(&D, &D) -> bool) {
        for stage in &mut self.stages {
            if let Some(previous) = old
                .stages
                .iter_mut()
                .find(|s| same(&s.device, &stage.device))
            {
                stage.wet = previous.wet;
                stage.dry.inherit(&mut previous.dry);
            }
        }
    }

    /// Input is in the first pair. Return which pair now holds the result
    /// and the number of failures. A failed stage cannot leak partial output.
    pub fn process<'a>(
        &mut self,
        mut input: Stereo<'a>,
        mut output: Stereo<'a>,
        panic: bool,
        mut run: impl FnMut(&mut D, [&[f32]; 2], Stereo) -> bool,
    ) -> (bool, u32) {
        let mut flipped = false;
        let mut errors = 0;
        for stage in &mut self.stages {
            // Keep bypassed processors running to preserve their clocks and tails.
            let [out_l, out_r] = &mut output;
            let ok = run(&mut stage.device, [input[0], input[1]], [out_l, out_r]);
            // A failed AU may already have written part of its wet result.
            // Advance the dry path on every block, even at unity wet gain.
            if panic {
                stage.dry.reset();
            }
            let [a, b] = &mut input;
            stage.dry.align([a, b]);
            if !ok {
                errors += 1;
                continue;
            }
            let target = if stage.bypass { 0 } else { RAMP };
            let ramp = target.abs_diff(stage.wet) as usize;
            if ramp == 0 && stage.bypass {
                continue;
            }
            let n = input[0].len();
            for i in 0..ramp.min(n) {
                if stage.bypass {
                    stage.wet -= 1;
                } else {
                    stage.wet += 1;
                }
                let gain = stage.wet as f32 / RAMP as f32;
                for c in 0..2 {
                    let dry = input[c][i];
                    output[c][i] = dry + gain * (output[c][i] - dry);
                }
            }
            if stage.bypass && n > ramp {
                for c in 0..2 {
                    output[c][ramp..].copy_from_slice(&input[c][ramp..]);
                }
            }
            std::mem::swap(&mut input, &mut output);
            flipped = !flipped;
        }
        (flipped, errors)
    }
}
