//! Blue waveform previews (LoudViewMaker in BeatAnalyzer 1 and 2).
//! Each 1/75 s block contributes to a 400-column peak/envelope display
//! and a separate 100-dot display. Dots use a four-sample detector with
//! a different noise floor. Both ignore the partially collected last bin.

use super::sensor::Biquad;
use crate::analysis::rb_wave::Pcm;

const WIDTH: usize = 400;
const SMALL: usize = 100;

/// The display waits for the following onset before committing a peak.
/// The last unconfirmed peak retains the value saved at the previous
/// block boundary. Using the final maximum here changes column 398.
struct Onsets {
    peak: f32,
    pending: f32,
    elapsed: usize,
    active: bool,
    energy: f32,
    clock: f32,
    last: usize,
    column: usize,
    bars: [f32; WIDTH],
}
impl Default for Onsets {
    fn default() -> Self {
        Self {
            pending: 0.,
            peak: 0.01,
            elapsed: 0,
            active: false,
            energy: 0.,
            clock: 0.,
            last: 0,
            column: 0,
            bars: [0.; WIDTH],
        }
    }
}

#[derive(Default)]
struct Dot {
    peak: f32,
    elapsed: usize,
    active: bool,
    energy: u64,
    column: usize,
}
struct Timing {
    attack: usize,
    release: usize,
    decay: usize,
    width: f32,
    inv: f32,
    step: usize,
    small: usize,
}

fn detects(level: f32, sample: f32, floor: f32, ratio: f32) -> bool {
    if level > floor {
        sample >= level * ratio
    } else {
        sample >= floor
    }
}

impl Onsets {
    fn advance(&mut self, block: usize, settings: &Timing) {
        self.clock += (block - self.last) as f32;
        self.last = block;
        while self.column < WIDTH && self.clock >= settings.width {
            let level = self.energy * 7500. * settings.inv;
            self.bars[self.column] = level;
            self.bars[self.column + 1] = level;
            self.energy = 0.;
            self.column += 2;
            self.clock -= settings.width;
        }
    }

    fn feed(&mut self, signal: &[f32], block: usize, end: bool, ratio: f32, t: &Timing) -> bool {
        let previous = self.peak;
        let mut attack = false;
        let mut decay = 0;
        // Until the next attack becomes eligible, the peak can only rise.
        // Still commit the column at stream end.
        if self.active && self.elapsed + signal.len() < t.attack {
            self.peak = signal.iter().copied().fold(self.peak, f32::max);
            self.elapsed += signal.len();
        } else {
            for &x in signal {
                self.elapsed += 1;
                if !self.active {
                    if x > 0.01 {
                        self.active = true;
                        self.pending = x;
                        self.peak = x;
                        self.elapsed = 0;
                        attack = true;
                    }
                } else if !detects(self.peak, x, 0.01, ratio) {
                    if self.elapsed > t.release {
                        decay += 1;
                        if decay >= t.decay {
                            self.peak = (self.peak * 0.9938303).max(0.01);
                            decay = 0;
                        }
                    }
                } else if self.elapsed >= t.attack {
                    self.advance(block, t);
                    self.pending = previous;
                    self.energy += self.peak.trunc();
                    self.peak = x;
                    self.elapsed = 0;
                    decay = 0;
                    attack = true;
                } else {
                    self.peak = self.peak.max(x);
                }
            }
        }
        if end {
            self.advance(block, t);
            if self.active {
                self.energy += self.pending.trunc();
            }
            if self.column < WIDTH {
                self.bars[self.column] = self.energy;
            }
        }
        attack
    }
}

impl Dot {
    fn feed(
        &mut self,
        signal: &[f32],
        block: usize,
        end: bool,
        t: &Timing,
        bars: &mut [u64; SMALL],
    ) {
        let col = if end {
            SMALL
        } else {
            (block / t.small).min(SMALL - 1)
        };
        if col > self.column {
            bars[self.column] = self.energy * 75 / (2 * t.small) as u64;
            self.energy = 0;
            self.column = col;
        }
        let mut decay = 0usize;
        let mut found = None;
        if self.active && self.elapsed + signal.len() < t.attack {
            self.peak = signal.iter().copied().fold(self.peak, f32::max);
            self.elapsed += signal.len();
            return;
        }
        // The two possible block sizes (588 and 640) are multiples
        // of four. Only the last block can have a partial group.
        for four in signal.chunks(4) {
            self.elapsed += four.len();
            let sample = match four {
                &[a, b, c, d] => a.max(b).max(c.max(d)),
                rest if end && signal.len() < t.step => rest.iter().copied().fold(0., f32::max),
                _ => continue,
            };
            if !self.active {
                if sample > 327.68 {
                    self.peak = sample;
                    self.elapsed = 0;
                    self.active = true;
                    found = Some(sample);
                }
            } else if !detects(self.peak, sample, 327.68, 0.75) {
                if self.elapsed > t.release {
                    decay += 4;
                    if decay >= t.decay {
                        self.peak = (self.peak * 0.9938303).max(327.68);
                        decay = 0;
                    }
                }
            } else if self.elapsed >= t.attack {
                found.get_or_insert(self.peak);
                self.elapsed = 0;
                decay = 0;
                self.peak = sample;
            } else {
                self.peak = self.peak.max(sample);
            }
        }
        if col < SMALL && block >= 51 {
            if let Some(peak) = found {
                self.energy += peak as u64;
            }
        }
    }
}

// Preserve the four groups of four accumulators and the order in
// which the original combines them before assigning a height.
fn signal_sum(mut sum: f32, input: &[f32]) -> f32 {
    let mut chunks = input.chunks_exact(16);
    let mut lanes = [0f32; 16];
    lanes[0] = sum;
    for chunk in &mut chunks {
        for k in 0..16 {
            lanes[k] += chunk[k].abs();
        }
    }
    let fold = |j: usize| lanes[j] + lanes[j + 4] + lanes[j + 8] + lanes[j + 12];
    sum = (fold(0) + fold(1)) + (fold(2) + fold(3));
    for &x in chunks.remainder() {
        sum += x.abs();
    }
    sum
}

fn height(amp: f32) -> u8 {
    let v = amp / 32768.;
    let steps = [
        1.55, 1.2, 0.94, 0.79, 0.71, 0.65, 0.59, 0.53, 0.485, 0.455, 0.425, 0.395, 0.365, 0.335,
        0.305, 0.275, 0.245, 0.215, 0.185, 0.155, 0.125, 0.095, 0.067,
    ];
    2 + steps.iter().filter(|&&s| v >= s).count() as u8
}
fn whiteness([low, mid, high]: [i32; 3]) -> u8 {
    if low < 14 {
        if mid - high < 4 {
            5
        } else {
            4
        }
    } else if mid < high {
        if low <= high {
            3
        } else {
            2
        }
    } else {
        (low <= mid) as u8
    }
}
fn dot_height(lo: u64, mid: u64) -> u8 {
    if lo == 0 {
        return if mid == 0 { 1 } else { 2 };
    }
    let cuts = [
        1303, 1641, 2066, 2601, 3275, 4124, 5192, 6537, 8229, 10361, 13044, 16421, 20674,
    ];
    2 + cuts.iter().filter(|&&v| lo > v).count() as u8
}

pub(in crate::analysis) fn compute(
    samples: Pcm,
    sr: usize,
    sensor: bool,
) -> ([u8; 400], [u8; 100]) {
    let rate = sr as f32;
    let q = std::f32::consts::FRAC_1_SQRT_2;
    // Joint beat + waveform analysis receives mid and high bands from
    // BeatSensor. Waveform-only analysis builds its own filters.
    let edge = if sensor { 7900. } else { 6000. };
    let [mut lo1, mut lo2] = [Biquad::bandpass_q(150., rate, 0.9); 2];
    let [mut m1, mut m3] = [Biquad::highpass(283., rate, q); 2];
    let [mut m2, mut m4] = [Biquad::lowpass(edge, rate, q); 2];
    let [mut h1, mut h2] = [Biquad::highpass(edge, rate, q); 2];
    let step = sr / 75;
    let n = samples.frames;
    let blocks = (n as f32 / step as f32).ceil();
    let t = Timing {
        attack: (sr as f64 * 0.32).ceil() as usize,
        release: (sr as f64 * 1.714) as usize,
        decay: sr * 512 / 44100,
        width: blocks * 0.005,
        inv: blocks.recip(),
        step,
        small: (n / step / 100).max(1),
    };
    let mut onset: [Onsets; 3] = Default::default();
    let mut short: [Dot; 2] = Default::default();
    let mut small = [[0u64; SMALL]; 2];
    let mut envelope = [0f32; WIDTH];
    let mut current = 0;
    let mut sum = 0.;
    let mut frames = 0;
    let mut previous_attack = false;
    let mut previous_col = 0;
    let mut input = vec![0.; step];
    let mut signals = [vec![0.; step], vec![0.; step], vec![0.; step]];
    for (i, start) in (0..n).step_by(step).enumerate() {
        let block = i + 1;
        let end = block * step >= n;
        let len = (n - start).min(step);
        for (j, (left, right)) in samples.range(start, start + len).enumerate() {
            let sample = (left + right) * 0.5;
            input[j] = sample;
        }
        for (j, &sample) in input[..len].iter().enumerate() {
            let x = sample as f64;
            signals[0][j] = (lo2.step(lo1.step(x)) as f32).abs();
            signals[1][j] = (m4.step(m3.step(m2.step(m1.step(x)))) as f32).abs();
            signals[2][j] = (h2.step(h1.step(x)) as f32).abs();
        }
        let mut attack = false;
        for k in 0..3 {
            let hit = onset[k].feed(
                &signals[k][..len],
                block,
                end,
                if k == 2 { 0.66 } else { 0.75 },
                &t,
            );
            if k == 0 {
                attack = hit;
            }
            if k < 2 {
                short[k].feed(&signals[k][..len], block, end, &t, &mut small[k]);
            }
        }
        sum = signal_sum(sum, &input[..len]);
        frames += 1;
        let col = if end {
            WIDTH
        } else {
            ((block as f32 * 400. * t.inv) as usize).min(WIDTH - 1)
        };
        if col > current {
            envelope[current] = envelope[current] * 15000. * t.inv;
            current = col;
        }
        if current < WIDTH && (frames >= 9 || attack) {
            let mut value = sum / (step * frames) as f32;
            if previous_attack {
                if previous_col != current {
                    value = value * 15000. * t.inv;
                }
                envelope[previous_col] += value;
            } else {
                envelope[current] += value;
                previous_col = current;
            }
            previous_attack = attack;
            sum = 0.;
            frames = 0;
        }
    }
    let large = std::array::from_fn(|i| {
        let db = |v: f32| ((v as f64 / 32768.).log10() * 20. + 30.5).clamp(0., 30.) as i32;
        let [lo, mid, hi] = [onset[0].bars[i], onset[1].bars[i], onset[2].bars[i]];
        let colour = whiteness([db(lo * 0.5), db(mid * 0.25), db(hi)]);
        let amp = envelope[i] * (lo * 0.75 / 32768. + 0.25).min(1.);
        height(amp) | (colour << 5)
    });
    let dots = std::array::from_fn(|i| dot_height(small[0][i], small[1][i]));
    (large, dots)
}
