//! Enlarged Blue and RGB waveforms. WaveView::createWaveInfo uses
//! signed peaks, and fixWaveColor blends the Blue layers by band ratio.
//! Positions are offsets from the baseline, positive towards the top.

use super::{reduce, rgb};
use std::sync::OnceLock;

type Tint = [f32; 3];
pub(crate) type Peaks = [i16; 5];

#[derive(Clone, Copy, Default, Debug)]
pub(crate) struct Layer {
    pub(crate) top: f32,
    pub(crate) bottom: f32,
    pub(crate) edge: [u8; 4],
    pub(crate) centre: [u8; 4],
}

pub(crate) fn column(samples: &[Peaks], first: usize, end: usize) -> Peaks {
    if first >= samples.len() {
        return [0; 5];
    }
    reduce(samples, first, end.clamp(first + 1, samples.len()), 2)
}

// Each of the four ramps advances in single-decibel increments.
// The additions round at each step, which matters before byte conversion.
fn ramps() -> &'static [[Tint; 61]; 4] {
    static RAMPS: OnceLock<[[Tint; 61]; 4]> = OnceLock::new();
    RAMPS.get_or_init(|| {
        let mut tables = [[[0.; 3]; 61]; 4];
        for (table, (base, steps)) in tables.iter_mut().zip([
            (
                [51., 134., 206.],
                [
                    [0.9, -4.5, -1.4],
                    [0.7, -1.8, 0.6],
                    [0.3, -1., 3.6],
                    [1., -0.1, 2.1],
                    [0.; 3],
                ],
            ),
            (
                [255.; 3],
                [
                    [-3.5, 0., 0.],
                    [-12.8, -12.2, 0.],
                    [-2.3, -3.9, -3.7],
                    [-0.4, -0.7, -0.9],
                    [-0.1, 0.7, 0.3],
                ],
            ),
            (
                [51., 134., 206.],
                [
                    [-1.5, 2.2, -1.9],
                    [-0.1, 3., 1.3],
                    [-0.2, 1.1, 0.5],
                    [-0.1, 0.7, 0.4],
                    [-0.45, 0.2625, 0.0875],
                ],
            ),
            (
                [255.; 3],
                [
                    [-17., 0., 0.],
                    [-2.3, -4.5, -4.5],
                    [-3.9, -4.5, 0.],
                    [0.; 3],
                    [0.; 3],
                ],
            ),
        ]) {
            table[0] = base;
            for i in 0..60 {
                let delta = steps[(i / 10).min(4)];
                table[i + 1] = std::array::from_fn(|k| table[i][k] + delta[k]);
            }
        }
        for shade in &mut tables[3][30..] {
            shade[0] = 23.;
        }
        tables
    })
}

fn db(a: f32, b: f32) -> usize {
    if a <= 0. || b <= 0. {
        0
    } else {
        ((a / b).log10() * 20.).round_ties_even().clamp(0., 60.) as usize
    }
}

fn high(mid: f32, treble: f32) -> Tint {
    let d = (mid / treble).log10() * 20.;
    let ramp = &ramps()[3];
    let idx = |v: f32| {
        if v.is_nan() {
            60
        } else {
            v.round_ties_even().clamp(0., 60.) as usize
        }
    };
    let [_, g, b] = ramp[idx(d)];
    [ramp[idx(d + 5.)][0], g, b]
}

#[derive(Default)]
struct Smoother {
    last: Option<Tint>,
    flash: Tint,
    remaining: u32,
}

impl Smoother {
    fn next(&mut self, target: Tint, light: Tint, smooth: bool, slope: f32, hold: f32) -> Tint {
        let [r, g, b] = light;
        let bright = r >= 220. && g >= 220. && b >= 220.;
        let colour = if bright {
            self.flash = [r, b, g];
            self.remaining =
                (((r - 220.).powi(2) + (b - 220.).powi(2) + (g - 220.).powi(2)) * hold) as u32;
            target
        } else if let Some(last) = self.last.filter(|_| smooth) {
            let distance = (target[0] - last[0]).abs();
            let k = distance.min(slope) / distance.max(f32::EPSILON);
            std::array::from_fn(|i| (target[i] - last[i]).mul_add(k, last[i]))
        } else {
            target
        };
        self.last = Some(colour);
        if self.remaining > 0 {
            self.remaining -= 1;
            self.flash
        } else {
            colour
        }
    }
}

pub(crate) struct Blue {
    outer: Smoother,
    inner: Smoother,
    smooth: bool,
    slope: f32,
    hold: f32,
}

impl Blue {
    pub(crate) fn new(columns: usize, samples: usize) -> Self {
        // The original scales these two rates to the width of one
        // waveform tile and its source frame count.
        let ratio = columns as f32 * 44.1 / samples.max(1) as f32;
        Self {
            outer: Smoother::default(),
            inner: Smoother::default(),
            smooth: false,
            slope: (215. / (ratio * 100.).trunc().max(1.)).trunc(),
            hold: (ratio * 40.).trunc() * (12. / 44100.),
        }
    }

    fn colours(&mut self, peaks: &[Peaks], i: usize) -> [[u8; 4]; 3] {
        let [_, _, l, m, h] = peaks[i].map(f32::from);
        let table = ramps();
        let d = db(m, l);
        let outer = if l > m {
            table[0][db(l, m)]
        } else {
            table[2][d]
        };
        let inner = if l > m && m > h {
            outer
        } else if l > m && h > m {
            table[1][db(l, h)]
        } else if m >= l && m >= h && l + h > 0. {
            // This branch samples the mid channel at the decibel index
            // within the tile. A narrow tile may have fewer columns.
            let reference = peaks.get(d).map_or(m, |v| f32::from(v[3]));
            let bright = high(reference, h);
            let inv = 1. / (l + h);
            std::array::from_fn(|k| (outer[k] * l + bright[k] * h) * inv)
        } else {
            high(m, h)
        };
        let a = self
            .outer
            .next(outer, outer, self.smooth, self.slope, self.hold);
        let b = self
            .inner
            .next(high(m, h), inner, self.smooth, self.slope, self.hold);
        self.smooth |= inner.iter().any(|v| *v < 220.);
        let c = std::array::from_fn(|k| (a[k] + b[k]) * 0.5);
        [a, c, b].map(|v| [v[0] as u8, v[1] as u8, v[2] as u8, 255])
    }
}

/// Render from the outside in. A Blue column has two coloured
/// gradients and a solid core. RGB fades only at the two ends.
pub(crate) fn layers(
    peaks: &[Peaks],
    i: usize,
    full: f32,
    half: bool,
    down: bool,
    blue: Option<&mut Blue>,
) -> [Layer; 3] {
    let [pos, neg, l, m, h] = peaks[i].map(f32::from);
    let upper = (32768. + pos) / 65536.;
    let lower = (32768. + neg) / 65536.;
    let (top, bottom) = if half {
        let v = (32768. + pos.abs().max(neg.abs())) / 65536.;
        let height = ((v + v) - 1.) * (full - 1.) + 1.;
        if down {
            (0., -height)
        } else {
            (height, -1.)
        }
    } else {
        (
            (upper - 0.5) * (full - 1.) + 1.,
            (lower - 0.5) * (full - 1.) - 1.,
        )
    };
    let mut out = [Layer::default(); 3];
    if let Some(blue) = blue {
        let [outer, mid, core] = blue.colours(peaks, i);
        out[0] = Layer {
            top,
            bottom,
            edge: outer,
            centre: mid,
        };
        let total = l + m + h;
        if total > 0. {
            let half = (top - bottom) * 0.5;
            let inv = 1. / total;
            let inset1 = half - half * (m * inv + h * inv);
            let inset2 = half - half * (h * inv);
            out[1] = Layer {
                top: top - inset1,
                bottom: bottom + inset1,
                edge: mid,
                centre: core,
            };
            out[2] = Layer {
                top: top - inset2,
                bottom: bottom + inset2,
                edge: core,
                centre: core,
            };
        } else {
            // No inner height. The colours still influence adjacent
            // samples when WaveView resizes the tile.
            out[1].top = -1.;
            out[2].top = -1.;
            out[1].edge = mid;
            out[1].centre = core;
            out[2].edge = core;
            out[2].centre = core;
        }
    } else {
        let [r, g, b] = rgb(peaks[i]);
        out[0] = Layer {
            top,
            bottom,
            edge: [r, g, b, 128],
            centre: [r, g, b, 255],
        };
    }
    out
}

#[cfg(test)]
mod tests;
