//! Waveform analysis on the reader's stereo PCM.
//!
//! The colour overview, colour detail and three-band display use different
//! filters. Compute their shared millisecond clock once, then apply each
//! display's window and normalisation. The detail clock has 150 columns/s.
//! Traced in WaveCreator and CBeatAnalyzeThread, 7.2.19.

// Matching the analyser's one-millisecond clock matters even at 44.1 kHz.
// Each window starts at the first sample on or after its left edge.
pub(crate) mod colour;
pub(crate) mod zoom;

use super::rb_beat1::{preview, reader_sample};
use crate::audio::Decoded;
use crate::model::MeasuredWave;
use std::f64::consts::{PI, TAU};
use std::sync::Arc;

#[derive(Clone, Copy)]
pub(super) struct Pcm<'a> {
    stereo: &'a [f32],
    pub(super) frames: usize,
}

impl<'a> Pcm<'a> {
    // Keep any zero-filled tail on the original clock without allocating
    // a second copy of the track or changing the playback decoder.
    fn raw(self, start: usize, end: usize) -> impl Iterator<Item = (f32, f32)> + 'a {
        let valid = self.stereo.len() / 2;
        let a = start.min(valid);
        let b = end.min(valid);
        self.stereo[2 * a..2 * b]
            .chunks_exact(2)
            .map(|p| (p[0], p[1]))
            .chain(std::iter::repeat_n((0., 0.), (end - start) - (b - a)))
    }

    pub(super) fn range(self, start: usize, end: usize) -> impl Iterator<Item = (f32, f32)> + 'a {
        self.raw(start, end)
            .map(|(l, r)| (reader_sample(l), reader_sample(r)))
    }
}

pub(super) fn measure(dec: &Decoded, mp3: bool, sensor: bool) -> Option<MeasuredWave> {
    let (input, sr, n) = source(dec, mp3)?;
    let size = (n * 150).div_ceil(sr);
    let levels = peaks(input, sr, n);
    let (whole, gain) = overview(&levels.bands);
    let zoom = detail(&levels.bands, size, gain);
    let rgb = preview_bytes(&levels.preview);
    let rgb_detail = colour_bytes(&levels.colour, size);
    drop(levels);
    let blue_detail = blue_detail(input, sr);
    let (blue, small) = preview::compute(input, sr, sensor);
    Some(MeasuredWave {
        blue,
        small,
        blue_detail,
        rgb,
        rgb_detail,
        bands: Arc::new((zoom, whole)),
        gain,
    })
}

fn source(dec: &Decoded, mp3: bool) -> Option<(Pcm<'_>, usize, usize)> {
    let n = dec.samples.len() / 2;
    let sr = dec.sr as usize;
    if !matches!(sr, 44100 | 48000) || n < 2 {
        return None;
    }
    // FileReadMp3 feeds one MPEG-1 Layer III frame at a time. Its last
    // pending frame is silent, even though the duration includes it.
    let valid = if mp3 && dec.damaged == 0 && !dec.truncated {
        n.saturating_sub(1152)
    } else {
        n
    };
    // CBeatAnalyzeThread hands the analyser the last sample index as
    // the number of samples. WaveCreator sizes its output from the reader.
    let input = Pcm {
        stereo: &dec.samples[..2 * valid],
        frames: n - 1,
    };
    Some((input, sr, n))
}

#[derive(Clone, Copy)]
struct Filter {
    b0: f64,
    b1: f64,
    a1: f64,
    a2: f64,
    x1: f64,
    x2: f64,
    y1: f64,
    y2: f64,
}

impl Filter {
    // Two-pole Butterworth. Keep the rounding of the reciprocal and the
    // order of the products for the 16-bit peak quantiser.
    fn new(rate: f64, cutoff: f64, high: bool) -> Self {
        let (sin, cos) = ((TAU * cutoff) * rate.recip()).sin_cos();
        let alpha = sin * 2f64.sqrt().recip();
        let gain = (1. + alpha).recip();
        let (b0, b1) = if high {
            ((0.5 + 0.5 * cos) * gain, -(1. + cos) * gain)
        } else {
            ((0.5 - 0.5 * cos) * gain, (-cos).mul_add(gain, gain))
        };
        Self {
            b0,
            b1,
            a1: -2. * cos * gain,
            a2: (-alpha).mul_add(gain, gain),
            x1: 0.,
            x2: 0.,
            y1: 0.,
            y2: 0.,
        }
    }
    #[inline(always)]
    fn step(&mut self, x: f64) -> f64 {
        let input = self
            .x2
            .mul_add(self.b0, self.x1.mul_add(self.b1, x * self.b0));
        let y = input - self.y2.mul_add(self.a2, self.y1 * self.a1);
        self.x2 = self.x1;
        self.x1 = x;
        self.y2 = self.y1;
        self.y1 = y;
        y
    }
}

#[derive(Default)]
struct Levels {
    bands: Vec<[i16; 3]>,
    preview: Vec<[i16; 6]>,
    colour: Vec<[i16; 5]>,
    blue: Vec<[i16; 5]>,
}

#[inline]
fn mix<const LIVE: bool>(left: f32, right: f32) -> f64 {
    // WaveZoom reads floating-point samples straight from the player.
    // WaveCreator uses the integer file reader, including its divisor.
    let sample = |x: f32| {
        if LIVE {
            x as f64
        } else {
            reader_sample(x) as f64 * (1. / 32767.)
        }
    };
    let l = sample(left);
    let r = sample(right);
    if (l.abs() - r.abs()).abs() >= 0.001 {
        (l + r) * 0.5
    } else if l.abs() > r.abs() {
        l
    } else {
        r
    }
}

fn peaks(stereo: Pcm, sr: usize, n: usize) -> Levels {
    filter::<false>(stereo, sr, n)
}

fn filter<const LIVE: bool>(stereo: Pcm, sr: usize, n: usize) -> Levels {
    let lp = |hz| Filter::new(sr as f64, hz, false);
    let hp = |hz| Filter::new(sr as f64, hz, true);
    let mut mono = lp(400.);
    let [mut p0, mut p1, mut p2, mut p3, mut p4, mut p5, mut p6, mut p7] = [
        lp(200.),
        lp(200.),
        hp(200.),
        hp(200.),
        lp(2000.),
        lp(2000.),
        hp(2000.),
        hp(2000.),
    ];
    let [mut c0, mut c1, mut c2, mut c3] = [lp(100.), hp(300.), lp(3000.), hp(1500.)];
    let [mut t0, mut t1, mut t2, mut t3, mut t4] =
        [lp(300.), hp(250.), lp(1200.), hp(3000.), lp(9000.)];

    let ms = (n * 1000).div_ceil(sr);
    let mut result = Levels {
        bands: Vec::with_capacity(ms),
        preview: Vec::with_capacity(ms),
        colour: Vec::with_capacity(ms),
        blue: Vec::with_capacity(if LIVE { ms } else { 0 }),
    };
    let mut start = 0;
    // The file analyser emits only full windows. For the player also
    // keep the valid part of a short last window, never old buffer data.
    let ticks = if LIVE {
        (stereo.frames * 1000).div_ceil(sr)
    } else {
        stereo.frames * 1000 / sr
    };
    for i in 1..=ticks {
        let end = (i * sr).div_ceil(1000).min(stereo.frames);
        let mut p = [0.0f64; 4];
        let mut c = [0.0f64; 3];
        let mut t = [0.0f64; 3];
        let mut wins = [0u32; 3];
        let (mut max, mut min) = (f64::NEG_INFINITY, f64::INFINITY);
        // Mixing once per millisecond lets the two filter banks run
        // separately. Each hot loop can keep its own history in registers.
        // The reader clock never exceeds 48 samples per millisecond.
        let mut buffer = [0.; 48];
        let samples = &mut buffer[..(end - start)];
        for (value, (left, right)) in samples.iter_mut().zip(stereo.raw(start, end)) {
            let x = mix::<LIVE>(left, right);
            max = max.max(x);
            min = min.min(x);
            *value = x;
        }
        for &x in samples.iter() {
            let lo = p1.step(p0.step(x));
            let mid = p5.step(p4.step(p3.step(p2.step(x))));
            let hi = p7.step(p6.step(x));
            p[0] = p[0].max(mono.step(x).abs());
            p[1] = p[1].max(lo.abs());
            p[2] = p[2].max(mid.abs());
            p[3] = p[3].max(hi.abs());
            let top = lo.max(mid).max(hi);
            // The winner is the signed maximum. Ties go to bass,
            // then treble. The remainder necessarily belongs to mid.
            wins[0] += (top == lo) as u32;
            wins[2] += ((top == hi) & (top != lo)) as u32;
        }
        for &x in samples.iter() {
            c[0] = c[0].max(c0.step(x).abs());
            c[1] = c[1].max(c2.step(c1.step(x)).abs());
            c[2] = c[2].max(c3.step(x).abs());
            t[0] = t[0].max(t0.step(x).abs());
            t[1] = t[1].max(t2.step(t1.step(x)).abs());
            t[2] = t[2].max(t4.step(t3.step(x)).abs());
        }
        wins[1] = (end - start) as u32 - wins[0] - wins[2];
        let weighted = |band: usize| {
            let peak = p[1 + band];
            if peak >= 1. {
                i16::MAX
            } else {
                (peak * 32768. * wins[band] as f64 / (end - start) as f64) as i16
            }
        };
        let q = |x: f64| (x * 32768.) as i16;
        result.bands.push(t.map(q));
        result.preview.push([
            q(max),
            q(min),
            q(p[0]),
            weighted(0),
            weighted(1),
            weighted(2),
        ]);
        result
            .colour
            .push([q(max), q(min), q(c[0]), q(c[1]), q(c[2])]);
        if LIVE {
            // The enlarged Blue display uses the unweighted peaks of
            // the 200/2000 Hz crossover. The overview weights by time.
            result
                .blue
                .push([q(max), q(min), q(p[1]), q(p[2]), q(p[3])]);
        }
        start = end;
    }
    result.bands.resize(ms, [0; 3]);
    result.preview.resize(ms, [0; 6]);
    result.colour.resize(ms, [0; 5]);
    if LIVE {
        result.blue.resize(ms, [0; 5]);
    }
    result
}

const COLUMNS: usize = 1200;

#[inline]
fn span(i: usize, total: usize, columns: usize) -> (usize, usize) {
    // The source clock advances by columns ticks for each input. If two
    // columns finish in the same tick, both receive the same sample.
    let end = ((i + 1) * total).div_ceil(columns);
    let start = (i * total).div_ceil(columns).min(end - 1);
    (start, end)
}

fn balance([l, m, h]: [f64; 3]) -> [f64; 3] {
    match (l > 0., m > 0., h > 0.) {
        (true, true, true) => {
            let products = [m * h, l * h, l * m];
            let scale = products.into_iter().reduce(f64::min).unwrap().recip();
            products.map(|v| v * scale)
        }
        (true, true, false) => [m / l.min(m), l / l.min(m), 1.],
        (true, false, true) => [h / l.min(h), 1., l / l.min(h)],
        (false, true, true) => [1., h / m.min(h), m / m.min(h)],
        _ => [1.; 3],
    }
}

fn overview(bands: &[[i16; 3]]) -> (Vec<[u8; 3]>, [u16; 3]) {
    let ms = bands.len();
    let seconds = ms / 1000;
    let lookback = [seconds, 2 * seconds / 3, ms / 3000];
    let mut avg = Vec::<[f64; 3]>::with_capacity(COLUMNS);
    let mut partial = [[0.; 3]; 8];
    for i in 0..COLUMNS {
        let (start, end) = span(i, ms, COLUMNS);
        let values = std::array::from_fn(|k| {
            let first = start.saturating_sub(lookback[k]);
            let total: u64 = bands[first..end].iter().map(|a| a[k] as u64).sum();
            let value = total as f64 / (end - start + lookback[k]) as f64;
            partial[i % 8][k] += value;
            value
        });
        avg.push(values);
    }
    let sums = std::array::from_fn(|k| {
        let pair = |j: usize| {
            ((partial[j][k] + partial[j + 2][k]) + partial[j + 4][k]) + partial[j + 6][k]
        };
        pair(0) + pair(1)
    });
    let mut gains = balance(sums);
    let mut peak = 0f64;
    for &[l, m, h] in &avg {
        peak = peak.max(h.mul_add(gains[2], m.mul_add(gains[1], l * gains[0])));
    }
    if peak > 0. {
        gains = gains.map(|g| g * 32768. * peak.recip());
    }
    let mut maxima = [0f64; 3];
    for frame in bands {
        for k in 0..3 {
            maxima[k] = maxima[k].max(frame[k] as f64);
        }
    }
    maxima[2] = (1. - (maxima[2] * (PI / 32768.)).cos()) * 16384.;
    let cap = [3., 3., 5.];
    let normal = std::array::from_fn(|k| {
        let g = gains[k].min(32768. / maxima[k]);
        (g.clamp(0.8, cap[k]) * 100.) as u16
    });
    let whole = avg
        .into_iter()
        .map(|frame| {
            std::array::from_fn(|k| (frame[k] * (gains[k].clamp(0.8, cap[k]) / 256.)) as i32 as u8)
        })
        .collect();
    (whole, normal)
}

/// When a new peak overtakes the decaying envelope, it supersedes
/// everything before it. The next moving window can reuse that state
/// while the peak is still in range. On a long decay with no new
/// peaks, restart at the exact left edge of the requested history.
#[derive(Default, Clone, Copy)]
struct Envelope {
    value: f64,
    last_peak: usize,
    end: usize,
}

impl Envelope {
    #[inline(always)]
    fn at(
        &mut self,
        frames: &[[i16; 3]],
        first: usize,
        end: usize,
        band: usize,
        release: f64,
    ) -> f64 {
        if first > self.last_peak || end < self.end {
            self.end = first;
            self.value = 0.;
            self.last_peak = first;
        }
        for (i, frame) in frames[self.end..end].iter().enumerate() {
            let sample = frame[band] as f64;
            if sample >= self.value {
                self.value = sample;
                self.last_peak = self.end + i;
            } else {
                self.value = (self.value - sample).mul_add(release, sample);
            }
        }
        self.end = end;
        self.value as f32 as f64
    }
}

fn detail(bands: &[[i16; 3]], size: usize, scale: [u16; 3]) -> Vec<[u8; 3]> {
    let gain = scale.map(|g| (g as f32 * 0.01) as f64);
    let mut envelopes = [Envelope::default(); 3];
    (0..size)
        .map(|i| {
            let (start, end) = span(i, bands.len(), size);
            let [lo, mid, hi] = std::array::from_fn(|k| {
                envelopes[k].at(
                    bands,
                    start.saturating_sub(300 - 100 * k),
                    end,
                    k,
                    [0.99, 0.98, 0.97][k],
                )
            });
            [
                (lo * gain[0] / 256.) as i32 as u8,
                (mid * gain[1] / 256.) as i32 as u8,
                ((1. - (hi * (PI / 32768.)).cos()) * 64. * gain[2]) as i32 as u8,
            ]
        })
        .collect()
}

// Collapse a one-millisecond grid into columns. Low frequencies and
// mids look either side of a bucket so a full cycle can contribute.
fn reduce<const N: usize>(data: &[[i16; N]], start: usize, end: usize, low: usize) -> [i16; N] {
    let mut out = [0; N];
    out[0] = i16::MIN;
    out[1] = i16::MAX;
    for v in &data[start..end] {
        out[0] = out[0].max(v[0]);
        out[1] = out[1].min(v[1]);
        for j in 2..N {
            out[j] = out[j].max(v[j]);
        }
    }
    for &(j, pad) in &[(low, 12), (low + 1, 1)] {
        for v in &data[start.saturating_sub(pad)..start] {
            out[j] = out[j].max(v[j]);
        }
        for v in &data[end..data.len().min(end + pad)] {
            out[j] = out[j].max(v[j]);
        }
    }
    out
}

fn whole_wave(data: &[[i16; 6]]) -> Vec<[f32; 6]> {
    (0..COLUMNS)
        .map(|i| {
            let (start, end) = span(i, data.len(), COLUMNS);
            reduce(data, start, end, 3).map(f32::from)
        })
        .collect()
}

fn rgb([_, _, lo, mid, hi]: [i16; 5]) -> [u8; 3] {
    let max = lo.max(mid).max(hi);
    if max == 0 {
        return [255; 3];
    }
    let scale = 1. / max as f32;
    let [mut r, mut g, b0] = [lo, mid, hi].map(|v| v as f32 * 255. * scale);
    let b = b0.min(255.);
    if b < 64. {
        let prod = g * (1. / 765.) * r;
        let correction = (-b / 64.).mul_add(prod, prod);
        r -= correction;
        g -= correction;
    }
    let green = (g * (-0.3 / 128.)).mul_add(r.max(b).min(128.), g);
    [r as u8, green as u8, (b * 1.3) as u8]
}

fn rgb_bits(col: [i16; 5]) -> u16 {
    let rgb = rgb(col);
    let peak = *rgb.iter().max().unwrap();
    let [r, g, b] = rgb.map(|v| {
        if peak < 32 && peak == v {
            1
        } else {
            (v >> 5) as u16
        }
    });
    r | (g << 3) | (b << 6)
}

fn colour_wave(data: &[[i16; 5]], size: usize) -> Vec<u16> {
    let mut peak = 0i16;
    let pixels: Vec<_> = (0..size)
        .map(|i| {
            let (start, end) = span(i, data.len(), size);
            for v in &data[start..end - 1] {
                peak = peak.max(v[0].saturating_abs()).max(v[1].saturating_abs());
            }
            let col = reduce(data, start, end, 2);
            let height = col[0].saturating_abs().max(col[1].saturating_abs());
            (rgb_bits(col), height)
        })
        .collect();
    let scale = (peak.max(1) as f64).recip();
    pixels
        .into_iter()
        .map(|(rgb, height)| {
            let level = (height as f64 * 32767. * scale).trunc();
            let bits = if peak > 0 {
                (level * level * 2.9327451233027466e-8) as u64 & 31
            } else {
                0
            };
            rgb | ((bits as u16) << 9)
        })
        .collect()
}

fn preview_bytes(data: &[[i16; 6]]) -> Vec<[u8; 6]> {
    whole_wave(data)
        .into_iter()
        .map(|frame| frame.map(|v| (v / 256.) as i16 as u8))
        .collect()
}

fn colour_bytes(data: &[[i16; 5]], size: usize) -> Vec<[u8; 2]> {
    colour_wave(data, size)
        .into_iter()
        .map(|v| {
            (((v & 7) << 13) | ((v & 56) << 7) | ((v & 448) << 1) | ((v & 0x3e00) >> 7))
                .to_be_bytes()
        })
        .collect()
}

// The blue detail uses the peak of integer mono, with the colour set by
// the low-pass peak relative to that full-range peak.
fn blue_detail(stereo: Pcm, sr: usize) -> Vec<u8> {
    let t = (150. * PI / sr as f64).tan();
    let a = t * std::f64::consts::SQRT_2;
    let square = t * t;
    let norm = (1. + a + square).recip();
    let a1 = (2. * square - 2.) * norm;
    let a2 = (1. - a + square) * norm;
    let b0 = square * norm;
    let mut x1 = 0f64;
    let mut x2 = 0f64;
    let mut y1 = 0f64;
    let mut y2 = 0f64;
    let mut top = 0u32;
    let mut peaks = Vec::with_capacity(stereo.frames.div_ceil(sr / 150));
    let hop = sr / 150;
    for start in (0..stereo.frames).step_by(hop) {
        let mut peak = 0u32;
        let mut bass = 0u32;
        for (left, right) in stereo.range(start, (start + hop).min(stereo.frames)) {
            let x = ((left as i32 + right as i32) / 2) as f64;
            let input = x2.mul_add(b0, x1.mul_add(2. * b0, x * b0));
            let y = (-y2).mul_add(a2, (-y1).mul_add(a1, input));
            x2 = x1;
            x1 = x;
            y2 = y1;
            y1 = y;
            peak = peak.max((x as i32).unsigned_abs().min(32767));
            bass = bass.max((y as i32).unsigned_abs().min(32767));
        }
        top = top.max(peak);
        let white = if peak == 0 {
            7
        } else {
            7 - (8 * bass / peak).min(7)
        };
        peaks.push((peak, white));
    }
    let ratio = 32767. / top.max(1) as f64;
    let tail = peaks.len().saturating_sub(1) / 4 * 4;
    peaks
        .into_iter()
        .enumerate()
        .map(|(i, (peak, white))| {
            let v = if i < tail {
                peak as f64 * ratio
            } else {
                peak as f64 * 32767. * (top.max(1) as f64).recip()
            };
            let level = v.trunc();
            (level * level * 2.9327451233027466e-8) as u8 | ((white as u8) << 5)
        })
        .collect()
}

#[cfg(test)]
mod tests;
