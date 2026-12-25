//! Compile a bounded acyclic, post-fader send graph. Each source has a
//! single delay line shared by all of its destinations, including master.
//! The callback only clears the used part of each return and walks the plan.
use crate::{
    automation::Curve,
    mixer::{Channel, MAX_FRAMES, TRACKS},
    BeatClock, Plan,
};
use std::sync::atomic::AtomicU32;
#[path = "route_automation.rs"]
mod automation;
pub use automation::Control;
use automation::Envelope;

const MAX_CONTROL_SAMPLES: usize = 64 * 1024 * 1024 / std::mem::size_of::<f32>();

pub const MAX_LATENCY: u32 = 96_000;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Node {
    pub id: u64,
    pub latency: u32,
    pub is_return: bool,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Send {
    pub from: u32,
    pub to: u32,
    pub gain: f32,
}

type Frame = [f32; 2];
#[derive(Default)]
pub(crate) struct Delay {
    ring: Vec<Frame>,
    cursor: usize,
    valid: usize,
}
impl Delay {
    pub(crate) fn new(n: u32) -> Self {
        Self {
            ring: vec![[0.; 2]; n as usize],
            ..Self::default()
        }
    }
    pub(crate) fn reset(&mut self) {
        self.valid = 0;
    }
    pub(crate) fn inherit(&mut self, old: &mut Self) {
        if self.ring.len() == old.ring.len() {
            std::mem::swap(self, old);
        }
    }
    fn tap(&self, delay: usize, current: Frame) -> Frame {
        if delay == 0 {
            return current;
        }
        if delay > self.valid {
            return [0.; 2];
        }
        let pos = if self.cursor < delay {
            self.cursor + self.ring.len()
        } else {
            self.cursor
        };
        self.ring[pos - delay]
    }
    fn push(&mut self, frame: Frame) {
        if self.ring.is_empty() {
            return;
        }
        self.ring[self.cursor] = frame;
        self.cursor += 1;
        if self.cursor == self.ring.len() {
            self.cursor = 0;
        }
        self.valid = (self.valid + 1).min(self.ring.len());
    }
    pub(crate) fn align(&mut self, [l, r]: [&mut [f32]; 2]) {
        if self.ring.is_empty() {
            return;
        }
        for (a, b) in l.iter_mut().zip(r) {
            let delayed = self.tap(self.ring.len(), [*a, *b]);
            self.push([*a, *b]);
            [*a, *b] = delayed;
        }
    }
}
struct Faders {
    gain: Option<Envelope>,
    pan: Option<Envelope>,
    mute: Option<Envelope>,
}
impl Faders {
    #[inline]
    fn gains(&self, channel: Channel, i: usize, delay: usize) -> Frame {
        Channel {
            gain: self.gain.as_ref().map_or(channel.gain, |v| v.at(i, delay)),
            pan: self.pan.as_ref().map_or(channel.pan, |v| v.at(i, delay)),
            mute: self
                .mute
                .as_ref()
                .map_or(channel.mute, |v| v.at(i, delay) >= 0.5),
            ..channel
        }
        .gains(false)
    }
}
struct Edge {
    destination: u64,
    envelope: Option<Box<Envelope>>,
    to: usize,
    gain: f32,
    delay: usize,
    solo: u32,
}
struct Stage {
    id: u64,
    solo: u32,
    history: Delay,
    sends: Vec<Edge>,
    faders: Option<Box<Faders>>,
    automated: bool,
}
impl Stage {
    fn envelopes(&mut self) -> impl Iterator<Item = &mut Envelope> {
        self.faders
            .iter_mut()
            .flat_map(|f| [&mut f.gain, &mut f.pan, &mut f.mute])
            .filter_map(Option::as_mut)
            .chain(
                self.sends
                    .iter_mut()
                    .filter_map(|e| e.envelope.as_deref_mut()),
            )
    }

    fn inherit(&mut self, old: &mut Stage) {
        self.history.inherit(&mut old.history);
        if !self.automated || !old.automated {
            return;
        }
        if let (Some(a), Some(b)) = (&mut self.faders, &mut old.faders) {
            for (next, prior) in [
                (&mut a.gain, &mut b.gain),
                (&mut a.pan, &mut b.pan),
                (&mut a.mute, &mut b.mute),
            ] {
                if let (Some(next), Some(prior)) = (next, prior) {
                    next.inherit(prior);
                }
            }
        }
        for send in &mut self.sends {
            if let Some(next) = send.envelope.as_mut() {
                if let Some(prior) = old
                    .sends
                    .iter_mut()
                    .find(|s| s.destination == send.destination)
                    .and_then(|s| s.envelope.as_mut())
                {
                    next.inherit(prior);
                }
            }
        }
    }
}

pub struct Routes {
    control_samples: usize,
    stages: Vec<Stage>,
    inputs: Vec<Option<[Vec<f32>; 2]>>,
    order: Vec<usize>,
    latency: u32,
}
impl Routes {
    /// Called only while staging a new plan, never during playback. The
    /// returned atomic remains allocated until this plan is retired.
    pub fn automate(
        &mut self,
        from: usize,
        control: Control,
        curve: Curve,
    ) -> Option<*const AtomicU32> {
        let stage = self.stages.get_mut(from)?;
        let latency = self.latency as usize;
        let bind = |delay: usize| {
            let total = self.control_samples + MAX_FRAMES + delay;
            if total > MAX_CONTROL_SAMPLES {
                return None;
            }
            self.control_samples = total;
            Some(Envelope::new(curve, delay))
        };
        let reader = match control {
            Control::Send(target) => {
                let edge = stage.sends.iter_mut().find(|e| e.to == target)?;
                if edge.envelope.is_some() {
                    return None;
                }
                let samples = latency - stage.history.ring.len() + edge.delay;
                edge.envelope.insert(Box::new(bind(samples)?)).reader()
            }
            _ => {
                let faders = stage.faders.get_or_insert_with(|| {
                    Box::new(Faders {
                        gain: None,
                        pan: None,
                        mute: None,
                    })
                });
                let slot = match control {
                    Control::Gain => &mut faders.gain,
                    Control::Pan => &mut faders.pan,
                    Control::Mute => &mut faders.mute,
                    Control::Send(_) => unreachable!(),
                };
                if slot.is_some() {
                    return None;
                }
                slot.insert(bind(latency)?).reader()
            }
        };
        stage.automated = true;
        Some(reader)
    }

    /// An existing edge can change level without rebuilding delay lines or solo paths.
    pub fn set_send_gain(&mut self, from: usize, to: usize, gain: f32) -> bool {
        if !(gain > 0.0 && gain <= 1.0) {
            return false;
        }
        let Some(stage) = self.stages.get_mut(from) else {
            return false;
        };
        let Some(edge) = stage.sends.iter_mut().find(|edge| edge.to == to) else {
            return false;
        };
        edge.gain = gain;
        true
    }

    pub fn compile(nodes: &[Node], sends: &[Send]) -> Option<Self> {
        let count = nodes.len();
        if count > TRACKS || sends.len() > count * count {
            return None;
        }
        let mut incoming = [0u32; TRACKS];
        let mut upstream = [0u32; TRACKS];
        let mut downstream = [0u32; TRACKS];
        let mut sorted = sends.to_vec();
        sorted.sort_by_key(|s| (s.from, s.to));
        for &Send { from, to, gain } in &sorted {
            if from as usize >= count
                || !nodes.get(to as usize)?.is_return
                || !(0.0..=1.0).contains(&gain)
            {
                return None;
            }
            let mask = &mut incoming[to as usize];
            if *mask & (1 << from) != 0 {
                return None;
            }
            *mask |= 1 << from;
        }
        let mut edges = vec![Vec::new(); count];
        for send in sorted {
            edges[send.from as usize].push(send);
        }
        let mut done = 0u32;
        let mut order = Vec::with_capacity(count);
        let mut arrival = [0u32; TRACKS];
        let mut finish = [0u32; TRACKS];
        let mut latency = 0;
        while order.len() < count {
            // A cycle leaves no remaining ready node.
            let i = (0..count).find(|&i| done & (1 << i) == 0 && incoming[i] & !done == 0)?;
            if nodes[..i].iter().any(|node| node.id == nodes[i].id) {
                return None;
            }
            done |= 1 << i;
            order.push(i);
            finish[i] = arrival[i].checked_add(nodes[i].latency)?;
            if finish[i] > MAX_LATENCY {
                return None;
            }
            latency = latency.max(finish[i]);
            upstream[i] |= 1 << i;
            for send in &edges[i] {
                let target = send.to as usize;
                arrival[target] = arrival[target].max(finish[i]);
                upstream[target] |= upstream[i];
            }
        }
        for &i in order.iter().rev() {
            downstream[i] = 1 << i;
            for send in &edges[i] {
                downstream[i] |= downstream[send.to as usize];
            }
        }
        let mut stages = Vec::with_capacity(count);
        let mut inputs = Vec::with_capacity(count);
        for (i, node) in nodes.iter().enumerate() {
            let sends = edges[i]
                .iter()
                .map(|s| {
                    let to = s.to as usize;
                    Edge {
                        to,
                        destination: nodes[to].id,
                        envelope: None,
                        gain: s.gain,
                        delay: (arrival[to] - finish[i]) as usize,
                        // A soloed sender retains its returns. Soloing a return
                        // opens only its feeder paths, not their master outputs.
                        solo: upstream[i] | downstream[to],
                    }
                })
                .collect();
            stages.push(Stage {
                id: node.id,
                solo: upstream[i],
                history: Delay::new(latency - finish[i]),
                sends,
                automated: false,
                faders: None,
            });
            inputs.push(
                node.is_return
                    .then(|| [vec![0.; MAX_FRAMES], vec![0.; MAX_FRAMES]]),
            );
        }
        Some(Self {
            control_samples: 0,
            stages,
            inputs,
            order,
            latency,
        })
    }
    pub fn latency(&self) -> u32 {
        self.latency
    }
    pub fn inherit(&mut self, old: &mut Self) {
        for stage in &mut self.stages {
            if let Some(previous) = old.stages.iter_mut().find(|p| stage.id == p.id) {
                stage.inherit(previous);
            }
        }
    }
    pub fn begin(&mut self, frames: usize, panic: bool) {
        for pair in self.inputs.iter_mut().flatten() {
            for channel in pair {
                channel[..frames].fill(0.);
            }
        }
        if panic {
            for stage in &mut self.stages {
                stage.history.reset();
            }
        }
    }
    pub fn render_controls(&mut self, plan: Plan, rate: f64, n: usize, panic: bool) {
        if self.control_samples == 0 {
            return;
        }
        let Some(clock) = BeatClock::new(rate, plan.block.bpm) else {
            return;
        };
        for stage in &mut self.stages {
            if stage.automated {
                for envelope in stage.envelopes() {
                    envelope.render(clock, plan, n, panic);
                }
            }
        }
    }
    pub fn order(&self) -> &[usize] {
        &self.order
    }
    pub fn input(&self, index: usize) -> Option<[&[f32]; 2]> {
        self.inputs[index]
            .as_ref()
            .map(|[l, r]| [l.as_slice(), r.as_slice()])
    }
    pub fn mix(
        &mut self,
        index: usize,
        source: Option<[&[f32]; 2]>,
        gains: Frame,
        solo: u32,
        output: [&mut [f32]; 2],
    ) -> Frame {
        self.sum::<false>(index, source, gains, Channel::default(), solo, output)
    }

    pub fn mix_channel(
        &mut self,
        index: usize,
        source: Option<[&[f32]; 2]>,
        channel: Channel,
        solo: u32,
        output: [&mut [f32]; 2],
    ) -> Frame {
        let gains = channel.gains(false);
        if !self.stages[index].automated {
            return self.mix(index, source, gains, solo, output);
        }
        let frames = output[0].len();
        let peaks = self.sum::<true>(index, source, gains, channel, solo, output);
        for env in self.stages[index].envelopes() {
            env.finish(frames);
        }
        peaks
    }

    fn sum<const AUTOMATED: bool>(
        &mut self,
        index: usize,
        source: Option<[&[f32]; 2]>,
        gains: Frame,
        channel: Channel,
        solo: u32,
        [left, right]: [&mut [f32]; 2],
    ) -> Frame {
        let stage = &mut self.stages[index];
        let direct = solo == 0 || solo & stage.solo != 0;
        let mut peaks = [0f32; 2];
        let history = &mut stage.history;
        let latency = self.latency as usize;
        let finish = latency - history.ring.len();
        let levels = |i, delay| {
            if AUTOMATED {
                if let Some(faders) = &stage.faders {
                    return faders.gains(channel, i, delay);
                }
            }
            gains
        };
        for (i, (l, r)) in left.iter_mut().zip(right).enumerate() {
            let frame = source.map_or([0., 0.], |[a, b]| [a[i], b[i]]);
            for send in &stage.sends {
                if solo != 0 && solo & send.solo == 0 {
                    continue;
                }
                let value = history.tap(send.delay, frame);
                if let Some(input) = &mut self.inputs[send.to] {
                    // The tap contains audio from this many frames ago. Use
                    // the matching automation, including on the return path.
                    let delay = finish + send.delay;
                    let gains = levels(i, delay);
                    let gain = if AUTOMATED {
                        send.envelope.as_ref().map_or(send.gain, |v| v.at(i, delay))
                    } else {
                        send.gain
                    };
                    for c in 0..2 {
                        input[c][i] += value[c] * gains[c] * gain;
                    }
                }
            }
            if direct {
                let [a, b] = history.tap(history.ring.len(), frame);
                let gains = levels(i, latency);
                let a = a * gains[0];
                let b = b * gains[1];
                *l += a;
                *r += b;
                peaks[0] = peaks[0].max(a.abs());
                peaks[1] = peaks[1].max(b.abs());
            }
            history.push(frame);
        }
        peaks
    }
}
