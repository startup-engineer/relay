//! Worker-side audio preparation. Both channels always use the same grain
//! boundaries and phase alignment. No playback state or callback dependencies.
use relay_engine::{
    warp::{Marker, WarpMap},
    BeatClock,
};
use std::{f64::consts::PI, slice};

type Frame = [f32; 2];

/// Compile relative (source frame, tick) pairs. Optionally translate a
/// trimmed output window back to the original source for disabling Warp.
///
/// # Safety
/// Supply count pairs, count writable output frames, and either null or a
/// separate two-element in/out window. All buffers must be disjoint.
#[no_mangle]
pub unsafe extern "C" fn relay_warp_frames(
    rate: u32,
    bpm: u32,
    pairs: *const u32,
    output: *mut u32,
    count: u32,
    window: *mut u32,
) -> bool {
    if !(8000..=192000).contains(&rate)
        || !(30..=300).contains(&bpm)
        || !(2..=4096).contains(&count)
        || pairs.is_null()
        || output.is_null()
    {
        return false;
    }
    let Some(clock) = BeatClock::new(rate as f64, bpm as u16) else {
        return false;
    };
    let pairs = unsafe { slice::from_raw_parts(pairs.cast::<[u32; 2]>(), count as usize) };
    let markers: Vec<_> = pairs
        .iter()
        .map(|&[frame, tick]| Marker {
            tick: tick.into(),
            source_frame: frame.into(),
        })
        .collect();
    let last = markers[markers.len() - 1];
    if markers[0].source_frame != 0 || clock.frame(last.tick) > u32::MAX.into() {
        return false;
    }
    let Ok(map) = WarpMap::compile(clock, 0, last.source_frame, &markers) else {
        return false;
    };
    if !window.is_null() {
        let edges = unsafe { slice::from_raw_parts_mut(window, 2) };
        let (Some(a), Some(b)) = (
            map.source_at(edges[0].into()),
            map.source_at(edges[1].into()),
        ) else {
            return false;
        };
        edges.copy_from_slice(&[a.round() as u32, b.round() as u32]);
    }
    for (i, frame) in map.output_frames().enumerate() {
        unsafe { output.add(i).write(frame as u32) };
    }
    true
}

/// Each marker is a (source, destination) frame boundary relative to the
/// supplied buffers. Validate all intervals before changing the destination.
///
/// # Safety
/// Supply initialized, disjoint interleaved stereo arrays of the indicated
/// lengths and marker_count pairs of u32. Call only from a loader worker.
#[no_mangle]
pub unsafe extern "C" fn relay_stretch(
    input: *const f32,
    input_frames: u32,
    output: *mut f32,
    output_frames: u32,
    rate: u32,
    mode: u32,
    markers: *const u32,
    marker_count: u32,
) -> bool {
    if input.is_null()
        || output.is_null()
        || markers.is_null()
        || marker_count < 2
        || mode > 2
        || !(8000..=192000).contains(&rate)
    {
        return false;
    }
    let points =
        unsafe { slice::from_raw_parts(markers.cast::<[u32; 2]>(), marker_count as usize) };
    if points[0] != [0, 0]
        || points.last() != Some(&[input_frames, output_frames])
        || points
            .windows(2)
            .any(|p| p[0][0] >= p[1][0] || p[0][1] >= p[1][1])
    {
        return false;
    }
    let input = unsafe { slice::from_raw_parts(input.cast::<Frame>(), input_frames as usize) };
    let output =
        unsafe { slice::from_raw_parts_mut(output.cast::<Frame>(), output_frames as usize) };
    for pair in points.windows(2) {
        let src = &input[pair[0][0] as usize..pair[1][0] as usize];
        let dst = &mut output[pair[0][1] as usize..pair[1][1] as usize];
        if src.len() == dst.len() {
            dst.copy_from_slice(src);
        } else if mode == 1 {
            repitch(src, dst);
        } else if mode == 2 {
            beats(src, dst, rate as usize);
        } else {
            stretch(src, dst, rate as usize);
        }
    }
    true
}

// Hann-windowed sinc. A lower cutoff when speeding up suppresses aliases.
// Precompute a polyphase table per ratio for long, repeated reads.
fn repitch(src: &[Frame], dst: &mut [Frame]) {
    const R: isize = 16;
    const PHASES: usize = 512;
    let step = src.len() as f64 / dst.len() as f64;
    let cutoff = 1.0 / step.max(1.);
    let mut table = Vec::with_capacity(PHASES);
    for phase in 0..PHASES {
        let mut row = [0f32; 2 * R as usize];
        let mut sum = 0.;
        for (i, w) in row.iter_mut().enumerate() {
            let x = PI * ((i as isize + 1 - R) as f64 - phase as f64 / PHASES as f64);
            let kernel = if x == 0. {
                cutoff
            } else {
                (x * cutoff).sin() / x
            };
            *w = (kernel * (1. + (x / R as f64).cos())) as f32;
            sum += *w;
        }
        for w in &mut row {
            *w /= sum;
        }
        table.push(row);
    }
    for (t, out) in dst.iter_mut().enumerate() {
        let at = (t as f64 * step * PHASES as f64).round() as usize;
        let start = (at / PHASES) as isize + 1 - R;
        *out = [0., 0.];
        for (i, &w) in table[at % PHASES].iter().enumerate() {
            let frame = src[(start + i as isize).clamp(0, src.len() as isize - 1) as usize];
            out[0] += w * frame[0];
            out[1] += w * frame[1];
        }
    }
}

// Detect attacks against a short history of energy, then pin each onset
// to its mapped frame. A sharp attack gets played once, at native speed.
fn beats(src: &[Frame], dst: &mut [Frame], rate: usize) {
    let block = rate / 500;
    let mut baseline = 0.;
    let mut from = 0;
    let mut to = 0;
    let energy = |f: &Frame| f[0] * f[0] + f[1] * f[1];
    for (i, chunk) in src.chunks(block).enumerate() {
        let power = chunk.iter().map(energy).sum::<f32>() / chunk.len() as f32;
        if power > 8. * baseline + 1e-9 && i * block >= from + rate / 40 {
            let attack = i * block
                + chunk
                    .iter()
                    .position(|f| energy(f) > power * 0.5)
                    .unwrap_or(0);
            let mapped = (attack * dst.len() + src.len() / 2) / src.len();
            if mapped > to && mapped < dst.len() {
                stretch(&src[from..attack], &mut dst[to..mapped], rate);
                from = attack;
                to = mapped;
            }
        }
        baseline = baseline * 0.90 + power * 0.10;
    }
    stretch(&src[from..], &mut dst[to..], rate);
}

// WSOLA. Derive the nominal analysis position from absolute synthesis
// progress each time so local phase adjustments cannot accumulate drift.
fn stretch(src: &[Frame], dst: &mut [Frame], rate: usize) {
    if src.len() == dst.len() {
        dst.copy_from_slice(src);
        return;
    }
    let hop = (rate / 80).min(src.len() / 4).min(dst.len() / 4);
    if hop < 2 {
        for (i, out) in dst.iter_mut().enumerate() {
            *out = src[i.min(src.len() - 1)];
        }
        return;
    }
    let window = 2 * hop;
    dst[..window].copy_from_slice(&src[..window]);
    let end = dst.len() - window;
    let mut pos = 0;
    while pos < end {
        let next = (pos + hop).min(end);
        let overlap = window - (next - pos);
        let last = src.len() - window;
        let nominal = (next * last + end / 2) / end;
        let at = if next == end {
            last
        } else {
            // Keep the first attack out of subsequent grains.
            let lo = nominal.saturating_sub(hop).max(hop);
            let hi = (nominal + hop).min(last);
            best_match(src, &dst[next..next + overlap], lo, hi, nominal)
        };
        for (i, out) in dst[next..next + overlap].iter_mut().enumerate() {
            let u = (i + 1) as f32 / (overlap + 1) as f32;
            let w = u * u * (3. - 2. * u);
            let sample = src[at + i];
            out[0] += w * (sample[0] - out[0]);
            out[1] += w * (sample[1] - out[1]);
        }
        dst[next + overlap..next + window].copy_from_slice(&src[at + overlap..at + window]);
        pos = next;
    }
}

// Coarse stereo normalized correlation followed by sample-accurate refinement.
// Compare both channels independently so anti-phase stereo cannot cancel.
fn best_match(src: &[Frame], tail: &[Frame], lo: usize, hi: usize, nominal: usize) -> usize {
    let step = (tail.len() / 120).max(1);
    let mut best = nominal.clamp(lo, hi);
    for stride in [step, 1] {
        let (a, b) = if stride == step {
            (lo, hi)
        } else {
            (best.saturating_sub(step).max(lo), (best + step).min(hi))
        };
        let mut score = f32::NEG_INFINITY;
        for at in (a..=b).step_by(stride) {
            let mut dot = 0.;
            let mut power = 0.;
            for i in (0..tail.len()).step_by(stride) {
                let [l, r] = src[at + i];
                dot += l * tail[i][0] + r * tail[i][1];
                power += l * l + r * r;
            }
            let value = dot / (power + 1e-20).sqrt();
            if value > score || (value == score && at.abs_diff(nominal) < best.abs_diff(nominal)) {
                score = value;
                best = at;
            }
        }
        if step == 1 {
            break;
        }
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;

    fn render(src: &[Frame], len: usize, mode: u32, markers: &[[u32; 2]]) -> Vec<Frame> {
        let mut dst = vec![[0.; 2]; len];
        assert!(unsafe {
            relay_stretch(
                src.as_ptr().cast(),
                src.len() as u32,
                dst.as_mut_ptr().cast(),
                len as u32,
                48000,
                mode,
                markers.as_ptr().cast(),
                markers.len() as u32,
            )
        });
        dst
    }

    #[test]
    fn warp_frames_round_only_at_absolute_ticks() {
        let ticks = [0, 0, 100, 960, 200, 1920, 300, 2880, 400, 3840];
        let mut frames = [0; 5];
        assert!(unsafe {
            relay_warp_frames(
                44100,
                137,
                ticks.as_ptr(),
                frames.as_mut_ptr(),
                5,
                std::ptr::null_mut(),
            )
        });
        assert_eq!(frames[4], (4. * 44100. * 60. / 137.0f64).round() as u32);
        assert!(!unsafe {
            relay_warp_frames(
                44100,
                0,
                ticks.as_ptr(),
                frames.as_mut_ptr(),
                5,
                std::ptr::null_mut(),
            )
        });
    }

    #[test]
    fn stereo_pitch_and_repitched_frequency() {
        let tone: Vec<_> = (0..48000)
            .map(|i| {
                let x = (i as f64 * 2. * PI * 440. / 48000.).sin() as f32;
                [x, -0.5 * x]
            })
            .collect();
        for len in [36000, 60000, 96000] {
            for mode in 0..=2 {
                let audio = render(&tone, len, mode, &[[0, 0], [48000, len as u32]]);
                assert!(audio
                    .iter()
                    .all(|&[l, r]| l.is_finite() && (l + 2. * r).abs() < 1e-6));
                let crossings = audio
                    .windows(2)
                    .filter(|p| p[0][0] <= 0. && p[1][0] > 0.)
                    .count();
                let hz = crossings as f64 * 48000. / len as f64;
                let expected = if mode == 1 {
                    440. * 48000. / len as f64
                } else {
                    440.
                };
                assert!((hz - expected).abs() < 2., "{mode} {len} {hz} {expected}");
            }
        }
    }

    #[test]
    fn attacks_land_once_on_the_correct_sample() {
        let mut src = vec![[0.; 2]; 48000];
        for i in [0, 12000, 24000, 36000] {
            src[i] = [0.25, -0.75];
        }
        let beats = render(&src, 48000, 2, &[[0, 0], [24000, 32000], [48000, 48000]]);
        let hits: Vec<_> = beats
            .iter()
            .enumerate()
            .filter(|(_, p)| p[0] != 0.)
            .map(|(i, p)| (i, *p))
            .collect();
        assert_eq!(hits, [0, 16000, 32000, 40000].map(|i| (i, [0.25, -0.75])));
        assert_eq!(src, render(&src, 48000, 0, &[[0, 0], [48000, 48000]]));
    }

    #[test]
    fn malformed_segments_do_not_touch_output() {
        let src = [[1.; 2]; 16];
        let mut dst = [[2.; 2]; 16];
        let invalid = [[0, 0], [4, 8], [16, 8], [16, 16]];
        assert!(!unsafe {
            relay_stretch(
                src.as_ptr().cast(),
                16,
                dst.as_mut_ptr().cast(),
                16,
                48000,
                0,
                invalid.as_ptr().cast(),
                4,
            )
        });
        assert_eq!(dst, [[2.; 2]; 16]);
        for n in 1..16 {
            for m in 1..16 {
                assert_eq!(
                    render(&src[..n], m, 0, &[[0, 0], [n as u32, m as u32]]),
                    vec![[1.; 2]; m]
                );
            }
        }
    }
}
