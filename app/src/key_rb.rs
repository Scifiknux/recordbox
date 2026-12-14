//! Key detection modelled on the reference application's analyser (see
//! `checks/key-detector-trace.md` for the trace this follows).
//!
//! Signal path: left-weighted mono mix → 8th-order low-pass and ÷8 decimation (per two-second
//! block) → percussive suppression in a 512-point STFT → reference-pitch search (434–446 Hz) →
//! 72-bin constant-Q magnitudes (A0 … G#6, Hann, hop 2048) → 12 pitch-class energies → rank
//! tables for major/minor candidates → the same analysis on every two-beat (or four/eight-beat)
//! segment of the beat grid → a vote over the segments.

use super::key_rules as rules;

/// One beat of the grid: number within the bar (1–4) and time in milliseconds.
#[derive(Clone, Copy, Debug)]
pub struct GridBeat {
    pub num: u16,
    pub ms: u32,
}

/// Result of one analysis, with the intermediate decisions kept for comparison runs.
#[derive(Clone, Debug, Default)]
pub struct Trace {
    /// Reference pitch of A4 in Hz.
    pub tune: f32,
    /// Best and second-best key of the whole track (A-based index, +12 for minor).
    pub whole: (i32, i32),
    /// Best and second-best key of each beat segment.
    pub segs: Vec<(i32, i32)>,
    /// Final key (A-based index, +12 for minor), or -1.
    pub key: i32,
    pub step: usize,
}

// ------------------------------------------------------------------------------------------
// Small helpers
// ------------------------------------------------------------------------------------------

/// Hann window without the zero end points: w[i] = 0.5 − 0.5·cos(2π(i+1)/(n+1)).
fn hann(n: usize) -> Vec<f32> {
    let step = std::f64::consts::TAU / (n + 1) as f64;
    (1..=n).map(|i| (0.5 - (i as f64 * step).cos() * 0.5) as f32).collect()
}

/// Dot product of `x` with the cosine and sine parts of a kernel.
#[inline]
fn dot2(x: &[f32], c: &[f32], s: &[f32]) -> (f32, f32) {
    let n = c.len().min(s.len()).min(x.len());
    let (x, c, s) = (&x[..n], &c[..n], &s[..n]);
    let mut ac = [0f32; 16];
    let mut as_ = [0f32; 16];
    let chunks = n / 16;
    #[cfg(all(target_arch = "aarch64", target_feature = "neon"))]
    // SAFETY: NEON is part of arm64 on Apple silicon. chunks only covers
    // whole 16-float blocks shared by all inputs. Unaligned loads are OK.
    unsafe {
        use std::arch::aarch64::*;
        let mut re = [vdupq_n_f32(0.); 4];
        let mut im = re;
        for b in 0..chunks {
            for j in 0..4 {
                let k = b * 16 + 4 * j;
                let data = vld1q_f32(x.as_ptr().add(k));
                re[j] = vfmaq_f32(re[j], data, vld1q_f32(c.as_ptr().add(k)));
                im[j] = vfmaq_f32(im[j], data, vld1q_f32(s.as_ptr().add(k)));
            }
        }
        for j in 0..4 {
            vst1q_f32(ac.as_mut_ptr().add(4 * j), re[j]);
            vst1q_f32(as_.as_mut_ptr().add(4 * j), im[j]);
        }
    }
    #[cfg(not(all(target_arch = "aarch64", target_feature = "neon")))]
    for b in 0..chunks {
        for j in 0..16 {
            let k = 16 * b + j;
            ac[j] = c[k].mul_add(x[k], ac[j]);
            as_[j] = s[k].mul_add(x[k], as_[j]);
        }
    }
    let fold = |a: &[f32; 16]| -> f32 {
        let mut v = [0f32; 4];
        for j in 0..4 {
            v[j] = a[12 + j] + (a[8 + j] + (a[4 + j] + a[j]));
        }
        (v[0] + v[1]) + (v[2] + v[3])
    };
    let (mut rc, mut rs) = (fold(&ac), fold(&as_));
    for i in chunks * 16..n {
        rc = c[i].mul_add(x[i], rc);
        rs = s[i].mul_add(x[i], rs);
    }
    (rc, rs)
}

/// Fixed-size, unnormalised, split-complex transform for the percussion
/// filter. The same twiddles and addition order are used on both passes.
const FFT_LEN: usize = 512;
// Evaluate independent windows together, one lane per time step. Only
// the envelope and overlap-add need to respect chronological order.
const WINDOWS: usize = 16;
type Frame = [f32; WINDOWS];
struct Fft {
    swaps: Vec<(usize, usize)>,
    cos: [f32; FFT_LEN],
    sin: [f32; FFT_LEN],
}

impl Fft {
    fn new() -> Self {
        let swaps = (0..FFT_LEN).filter_map(|i| {
            let j = i.reverse_bits() >> (usize::BITS - FFT_LEN.trailing_zeros());
            (i < j).then_some((i, j))
        }).collect();
        let mut table = Self { swaps, cos: [0.; FFT_LEN], sin: [0.; FFT_LEN] };
        // Generate one quadrant by the second-difference recurrence used by
        // the analyser. Evaluating sin for every angle rounds differently.
        const Q: usize = FFT_LEN / 4;
        let mut quadrant = [0f32; Q + 1];
        let h = (std::f64::consts::PI / FFT_LEN as f64).sin() as f32;
        let mut dc = (h * h) * 2.0;
        let k = dc * 2.0;
        let mut ds = ((2.0 - dc as f64) * dc as f64).sqrt() as f32;
        let (mut c, mut s) = (1.0f32, 0.0f32);
        quadrant[Q] = 1.0;
        quadrant[Q / 2] = std::f32::consts::FRAC_1_SQRT_2;
        for i in 1..Q / 2 {
            c -= dc;
            dc = c.mul_add(k, dc);
            s += ds;
            ds = (-s).mul_add(k, ds);
            quadrant[i] = s;
            quadrant[Q - i] = c;
        }
        let sine = |i: usize| {
            if i <= Q { quadrant[i] } else if i < 2 * Q { quadrant[2 * Q - i] } else { -quadrant[i - 2 * Q] }
        };
        // Pack each stage contiguously so neighbouring bins can run together.
        let mut half = 1;
        while half < FFT_LEN {
            let stride = FFT_LEN / (2 * half);
            for k in 0..half {
                table.cos[half + k] = sine(k * stride + FFT_LEN / 4);
                table.sin[half + k] = sine(k * stride);
            }
            half *= 2;
        }
        table
    }

    #[inline(always)]
    fn stage<const HALF: usize, const INVERSE: bool>(&self, re: &mut [Frame; FFT_LEN], im: &mut [Frame; FFT_LEN]) {
        for base in (0..FFT_LEN).step_by(2 * HALF) {
            for k in 0..HALF {
                let c = self.cos[HALF + k];
                let s = self.sin[HALF + k];
                let i = base + k;
                for lane in 0..WINDOWS {
                    let (xr, xi) = (re[i + HALF][lane], im[i + HALF][lane]);
                    let (tr, ti) = if INVERSE {
                        (xr.mul_add(c, -xi * s), xi.mul_add(c, xr * s))
                    } else {
                        (xr.mul_add(c, xi * s), xi.mul_add(c, -xr * s))
                    };
                    re[i + HALF][lane] = re[i][lane] - tr;
                    re[i][lane] += tr;
                    im[i + HALF][lane] = im[i][lane] - ti;
                    im[i][lane] += ti;
                }
            }
        }
    }

    fn run<const INVERSE: bool>(&self, re: &mut [Frame; FFT_LEN], im: &mut [Frame; FFT_LEN]) {
        for &(i, j) in &self.swaps {
            re.swap(i, j);
            im.swap(i, j);
        }
        self.stage::<1, INVERSE>(re, im);
        self.stage::<2, INVERSE>(re, im);
        self.stage::<4, INVERSE>(re, im);
        self.stage::<8, INVERSE>(re, im);
        self.stage::<16, INVERSE>(re, im);
        self.stage::<32, INVERSE>(re, im);
        self.stage::<64, INVERSE>(re, im);
        self.stage::<128, INVERSE>(re, im);
        self.stage::<256, INVERSE>(re, im);
    }
}

/// Indices of `v` ordered by descending value; equal values keep ascending index order.
fn rank_desc(v: &[f32]) -> Vec<usize> {
    let mut idx: Vec<usize> = (0..v.len()).collect();
    idx.sort_by(|&a, &b| v[b].partial_cmp(&v[a]).unwrap_or(std::cmp::Ordering::Equal).then(a.cmp(&b)));
    idx
}

// ------------------------------------------------------------------------------------------
// Stage 1: mono mix, low-pass and decimation by 8
// ------------------------------------------------------------------------------------------

const LP_A: [f32; 8] = [6.3903646, -18.000338, 29.171099, -29.731375, 19.505632, -8.0409956, 1.9036689, -0.19810002];
const LP_B: [f32; 5] = [1.7625537e-7, 1.4100430e-6, 4.9351506e-6, 9.8703013e-6, 1.2337876e-5];

/// 8th-order low-pass over one block (state starts at rest), keeping every 8th output sample.
/// The recursion is badly conditioned, so the order of operations follows the original.
fn lowpass_decimate(block: &[f32], out: &mut [f32]) {
    let a: [f64; 8] = std::array::from_fn(|i| LP_A[i] as f64);
    let b: [f64; 5] = std::array::from_fn(|i| LP_B[i] as f64);
    let mut w = [0f64; 8]; // w[0] newest
    let mut k = 0;
    for (i, &x) in block.iter().enumerate() {
        let mut acc = w[0] * a[0];
        for j in 1..8 {
            acc = w[j].mul_add(a[j], acc);
        }
        let wn = (acc + x as f64) as f32;
        let tail = (wn * LP_B[0]) as f64;
        let mut y = w[3] * b[4];
        y = (w[4] + w[2]).mul_add(b[3], y);
        y = (w[5] + w[1]).mul_add(b[2], y);
        y = w[7].mul_add(b[0], y);
        y = (w[6] + w[0]).mul_add(b[1], y);
        y += tail;
        for j in (1..8).rev() {
            w[j] = w[j - 1];
        }
        w[0] = wn as f64;
        if i % 8 == 7 && k < out.len() {
            out[k] = y as f32;
            k += 1;
        }
    }
}

/// The analyser's input signal: 0.99·L + 0.01·R, low-passed and decimated by 8 block by block,
/// the filter starting afresh in each block. The blocks are what `CBeatAnalyzeThread::analyze`
/// reads per `getStreamAt` call: 2·sr frames (traced: the read size is `sr << 1` at 0x1001539dc,
/// the sample buffers hold 2·sr floats). Returns `total/8` samples, or 3,600,000 when that is
/// more than 0xA4CB80 (as the original sizes its buffer); the tail the blocks do not reach stays
/// zero.
pub fn decimate(left: &[f32], right: Option<&[f32]>, sr: u32) -> Vec<f32> {
    decimate_blocks(left.len(), sr, |done, mono, wl, wr| {
        match right {
            Some(r) => {
                for (i, out) in mono.iter_mut().enumerate() {
                    *out = r[done + i].mul_add(wr, left[done + i] * wl);
                }
            }
            None => mono.copy_from_slice(&left[done..done + mono.len()]),
        }
    })
}

/// Share the exact block boundaries and filter state between the diagnostic
/// planar inputs and the app's interleaved PCM reader.
pub(super) fn decimate_blocks(total: usize, sr: u32, mut fill: impl FnMut(usize, &mut [f32], f32, f32)) -> Vec<f32> {
    let ndec = if total / 8 > 0xA4CB80 { 3_600_000 } else { total / 8 };
    let mut dec = vec![0f32; ndec];
    // PREPDECK_KEY_BLOCK=1: one-second blocks, as this port had them before (for comparisons).
    let secs = if std::env::var("PREPDECK_KEY_BLOCK").map(|v| v == "1").unwrap_or(false) { 1 } else { 2 };
    let block = (secs * sr as usize).max(8);
    // The right gain is the f32 complement of the left gain. Rounding each
    // gain independently changes the input to the recursive filter.
    let wl = if total < 30 * sr as usize { 0.999f32 } else { 0.99f32 };
    let wr = 1.0 - wl;
    let mut mono = vec![0f32; block];
    let (mut pos, mut done) = (0usize, 0usize);
    while done < total && pos < ndec {
        let n = (total - done).min(block);
        fill(done, &mut mono[..n], wl, wr);
        let dn = (n / 8).min(ndec - pos);
        lowpass_decimate(&mono[..n], &mut dec[pos..pos + dn]);
        pos += n / 8;
        done += n;
    }
    dec
}

// ------------------------------------------------------------------------------------------
// Stage 2: percussive suppression
// ------------------------------------------------------------------------------------------

/// STFT gate: keeps only bins that stand out of their ±half-octave neighbourhood, limits the
/// lowest 20 bins to their slow envelope (kick drums), and resynthesises by overlap-add.
pub fn cut_beats(x: &[f32], rate: f32) -> Vec<f32> {
    let n = x.len();
    let nfft = FFT_LEN;
    let half = nfft / 2;
    let hop = if rate * 30.0 <= n as f32 { 128usize } else { 64 };
    let mut out = vec![0f32; n];
    if n <= nfft {
        return out;
    }
    let frames = (n - nfft) / hop;
    let lo: Vec<usize> = (0..half).map(|k| (k as f32 * 0.70711) as usize).collect();
    let hi: Vec<usize> = (0..half)
        .map(|k| {
            let h = (k as f32 * 1.4142) as usize;
            if half <= h {
                half - 1
            } else {
                h
            }
        })
        .collect();
    let wgt: Vec<f32> = (0..half)
        .map(|k| {
            let l = (k as f32 + 1.0).log10();
            if hi[k] != lo[k] {
                l / (hi[k] as f32 - lo[k] as f32)
            } else {
                l
            }
        })
        .collect();
    let win = hann(nfft);
    let fft = Fft::new();
    // Only the lowest 20 bins have state across windows. Resynthesise
    // within a batch, keeping only 16 windows of phase and magnitude
    // instead of allocating three matrices the length of the track.
    let mut re = [[0f32; WINDOWS]; FFT_LEN];
    let mut im = [[0f32; WINDOWS]; FFT_LEN];
    let mut mag = [[0f32; WINDOWS]; FFT_LEN / 2];
    let mut sums = [[0f32; WINDOWS]; FFT_LEN / 2];
    let mut env = [0f32; 20];
    let b = ((((nfft / hop) as f32 * 5.0) / rate) as f64 * -std::f64::consts::TAU).exp() as f32;
    let a = (1.0 - b as f64) as f32;
    let norm = 1.0 / (nfft as f32 * nfft as f32);
    let gain = hop as f32 * (8.0 / 3.0);
    for f in (0..frames).step_by(WINDOWS) {
        let active = (frames - f).min(WINDOWS);
        // Pad a short final batch with its last complete input. Only
        // active lanes advance the envelope or add to the output.
        let samples: [&[f32]; WINDOWS] = std::array::from_fn(|j| {
            let o = (f + j.min(active - 1)) * hop;
            &x[o..o + nfft]
        });
        for i in 0..nfft {
            for j in 0..WINDOWS {
                re[i][j] = win[i] * samples[j][i];
            }
        }
        im.fill([0.; WINDOWS]);
        fft.run::<false>(&mut re, &mut im);
        for k in 0..half {
            for j in 0..WINDOWS {
                let (r, i) = (re[k][j], im[k][j]);
                mag[k][j] = i.mul_add(i, r * r).sqrt();
                let (mut t, mut h) = (0f32, 1f32);
                if r.abs() > f32::EPSILON {
                    t = i / r;
                    h = t.mul_add(t, 1.0).sqrt();
                }
                im[k][j] = if r >= 0.0 { t } else { -t } / h;
                re[k][j] = if r < 0.0 { -1.0 } else { 1.0 } / h;
            }
        }
        // Each lane sums its original bin neighbourhood left to right.
        for k in 4..half {
            let mut s = [0f32; WINDOWS];
            for row in &mag[lo[k]..=hi[k]] {
                for j in 0..WINDOWS {
                    s[j] += row[j];
                }
            }
            sums[k] = s;
        }
        for k in 4..half {
            for j in 0..WINDOWS {
                if mag[k][j] < wgt[k] * sums[k][j] {
                    mag[k][j] = 0.0;
                }
            }
        }
        for k in 0..20 {
            for m in &mut mag[k][..active] {
                let y = m.mul_add(a, env[k]);
                env[k] = y * b;
                if *m > y {
                    *m = y;
                }
            }
        }
        for k in 0..half {
            for j in 0..WINDOWS {
                re[k][j] *= mag[k][j];
                im[k][j] *= mag[k][j];
            }
            if k > 0 {
                re[nfft - k] = re[k];
                im[nfft - k] = im[k].map(|v| -v);
            }
        }
        re[half] = [0.; WINDOWS];
        im[half] = [0.; WINDOWS];
        fft.run::<true>(&mut re, &mut im);
        for j in 0..active {
            let o = (f + j) * hop;
            let dest = &mut out[o..o + nfft];
            for i in 0..nfft {
                dest[i] += ((gain * re[i][j]) * win[i]) * norm;
            }
        }
    }
    out
}

// ------------------------------------------------------------------------------------------
// Stage 3: reference pitch
// ------------------------------------------------------------------------------------------

/// Complex sinusoid kernels at semitone steps from `f0`, each Hann-windowed over two periods
/// of its distance to the next semitone (constant Q ≈ 33.6).
struct Kernels {
    stride: usize,
    len: Vec<usize>,
    norm: Vec<f32>,
    cos: Vec<f32>,
    sin: Vec<f32>,
}

fn kernels(freqs: &[f32], rate: f32) -> Kernels {
    let bins = freqs.len() - 1;
    let two = rate + rate;
    let l0f = (two / (freqs[1] - freqs[0])).trunc();
    let l0 = l0f as usize;
    let inv = 1.0 / rate;
    let t: Vec<f32> = (0..l0).map(|i| (i as f32 + 1.0) * inv).collect();
    let mut k = Kernels { stride: l0, len: vec![0; bins], norm: vec![0.0; bins], cos: vec![0.0; bins * l0], sin: vec![0.0; bins * l0] };
    for b in 0..bins {
        let lf = if b == 0 { l0f } else { (two / (freqs[b + 1] - freqs[b])).trunc() };
        let l = (lf as usize).min(l0);
        let w = hann(l);
        let ang = freqs[b] * std::f32::consts::TAU;
        for i in 0..l {
            let (s, c) = (ang * t[i]).sin_cos();
            k.cos[b * l0 + i] = c * w[i];
            k.sin[b * l0 + i] = s * w[i];
        }
        k.len[b] = l;
        k.norm[b] = if b == 0 { 1.0 } else { l0f / lf };
    }
    k
}

// Each pitch is evaluated at an f32 multiple of 1/12, as for the key bank.
fn semitone(k: usize) -> f32 {
    (k as f32 * (1.0 / 12.0)).exp2()
}

/// Score of one reference pitch: the strongest of 24 semitone bins is added up over all frames
/// in which the same bin was also the strongest in the previous frame.
fn tuning_score(x: &[f32], rate: f32, reference: f32, hop: usize, last_best: &mut usize) -> f32 {
    let mut freqs = vec![reference; 25];
    for k in 1..25 {
        freqs[k] = semitone(k) * reference;
    }
    // The first kernel's length uses the rounded semitone ratio.
    let two = rate + rate;
    let l0 = (two / (reference * (semitone(1) - 1.0))) as usize;
    let mut ks = kernels(&freqs, rate);
    if ks.stride != l0 {
        // Rebuild with the exact first length (differs by at most one sample).
        freqs[1] = reference + two / l0 as f32;
        let exact = semitone(1) * reference;
        ks = kernels_with_first(&freqs, rate, l0, exact, reference);
    }
    let n = x.len();
    if n <= l0 {
        return 0.0;
    }
    let limit = n - l0;
    let mut score = 0f32;
    let mut m = 0usize;
    loop {
        let mut prev = *last_best;
        let mut best = 0usize;
        let mut top = f32::MIN_POSITIVE;
        for b in 0..24 {
            let l = ks.len[b];
            let o = b * ks.stride;
            let (c, s) = dot2(&x[m..m + l], &ks.cos[o..o + l], &ks.sin[o..o + l]);
            let e = ks.norm[b] * s.mul_add(s, c * c).sqrt();
            if top < e {
                best = b;
                if m == 0 {
                    prev = b;
                }
            }
            top = top.max(e);
        }
        *last_best = best;
        if best == prev {
            score += top;
        }
        m += hop;
        if m >= limit {
            break;
        }
    }
    score
}

/// As `kernels`, but with the first kernel's length given and the second frequency restored.
fn kernels_with_first(freqs: &[f32], rate: f32, l0: usize, f1: f32, f0: f32) -> Kernels {
    let mut fr = freqs.to_vec();
    fr[1] = f1;
    let bins = fr.len() - 1;
    let two = rate + rate;
    let inv = 1.0 / rate;
    let t: Vec<f32> = (0..l0).map(|i| (i as f32 + 1.0) * inv).collect();
    let mut k = Kernels { stride: l0, len: vec![0; bins], norm: vec![0.0; bins], cos: vec![0.0; bins * l0], sin: vec![0.0; bins * l0] };
    for b in 0..bins {
        let l = if b == 0 { l0 } else { ((two / (fr[b + 1] - fr[b])) as usize).min(l0) };
        let w = hann(l);
        let ang = if b == 0 { f0 } else { fr[b] } * std::f32::consts::TAU;
        for i in 0..l {
            let (s, c) = (ang * t[i]).sin_cos();
            k.cos[b * l0 + i] = c * w[i];
            k.sin[b * l0 + i] = s * w[i];
        }
        k.len[b] = l;
        k.norm[b] = if b == 0 { 1.0 } else { l0 as f32 / l as f32 };
    }
    k
}

/// Reference pitch of A4 in whole Hz, 434–446.
pub fn reference_pitch(x: &[f32], rate: f32) -> f32 {
    let long = rate * 30.0 <= x.len() as f32;
    let mut scores = [0f32; 13];
    let mut last = 0usize;
    if long {
        for c in 0..13 {
            scores[c] = tuning_score(x, rate, 434.0 + c as f32, 384, &mut last);
        }
    } else {
        // Short input: every second candidate first, then the ones next to the best.
        let mut c = 2;
        while c < 11 {
            scores[c] = tuning_score(x, rate, 434.0 + c as f32, 256, &mut last);
            c += 2;
        }
        let order = rank_desc(&scores[..12]);
        let (from, to, step) = if order[0] == 2 {
            (0, 2, 1)
        } else if order[0] == 10 {
            (11, 13, 1)
        } else {
            (order[0].min(order[1]) + 1, order[0].max(order[1]), 2)
        };
        let mut c = from;
        while c < to {
            scores[c] = tuning_score(x, rate, 434.0 + c as f32, 256, &mut last);
            c += step;
        }
    }
    let mut best = 0;
    for c in 1..13 {
        if scores[best] < scores[c] {
            best = c;
        }
    }
    434.0 + best as f32
}

// ------------------------------------------------------------------------------------------
// Stage 4: constant-Q pitch classes and key candidates
// ------------------------------------------------------------------------------------------

/// Kernel bank for one reference pitch: 72 semitones from A0 (reference/16).
pub struct Bank {
    k: Kernels,
    rate: f32,
}

pub const CQ_HOP: usize = 2048;

impl Bank {
    pub fn new(rate: f32, reference: f32) -> Bank {
        let base = reference * 0.0625;
        let mut freqs: Vec<f32> = (0..72).map(|i| semitone(i) * base).collect();
        freqs.push(reference * 4.0);
        Bank { k: kernels(&freqs, rate), rate }
    }

    /// Constant-Q analysis of `x`: squared weighted pitch-class energies (index 0 = A) and,
    /// when `keep_raw` is set, the magnitudes before normalisation and smoothing (the later
    /// rules re-analyse them in 30-second windows). `hop` is the frame step in samples.
    /// None when `x` is too short.
    pub fn chroma(&self, x: &[f32], hop: usize, keep_raw: bool) -> Option<ConstantQ> {
        let l0 = self.k.stride;
        let n = x.len();
        if n <= l0 {
            return None;
        }
        let frames = ((n as f32 - l0 as f32) / hop as f32) as usize;
        if frames == 0 {
            return None;
        }
        let centre = (l0 as f32 * 0.5) as usize;
        let mut c = vec![0f32; 72 * frames];
        let mut top = 0f32;
        for f in 0..frames {
            let mid = f * hop + centre;
            for b in 0..72 {
                let l = self.k.len[b];
                let h = (l as f32 * 0.5) as usize;
                let o = b * l0;
                let v = if mid >= h && mid - h + l <= n {
                    let (rc, rs) = dot2(&x[mid - h..mid - h + l], &self.k.cos[o..o + l], &self.k.sin[o..o + l]);
                    rc.mul_add(rc, rs * rs).sqrt() * self.k.norm[b]
                } else {
                    0.0
                };
                c[b * frames + f] = v;
                top = top.max(v);
            }
        }
        let raw = keep_raw.then(|| c.clone());
        if top.abs() >= f32::EPSILON {
            let inv = 1.0 / top;
            for v in c.iter_mut() {
                *v *= inv;
            }
        }
        // First-order low-pass at 1 Hz along time.
        let w = ((std::f64::consts::PI / (self.rate / hop as f32) as f64) as f32).tan();
        let b0 = w / (w + 1.0);
        let a1 = (w + -1.0) / (w + 1.0);
        let mut oct = [[0f32; 12]; 6];
        for b in 0..72 {
            let mut st = 0f32;
            let row = &mut c[b * frames..(b + 1) * frames];
            for value in &mut *row {
                let t = b0 * st;
                st = (-a1).mul_add(st, *value);
                *value = st.mul_add(b0, t);
            }
            oct[b / 12][b % 12] = rules::sum_lanes(row);
        }
        let chroma = rules::fold_octaves(|o, pc| oct[o][pc]);
        Some(ConstantQ { chroma, raw, frames })
    }

    /// Best and second-best key of `x` (`short` = shorter than 30 s), or None when too short.
    /// `whole_track` selects the frame step: a whole track shorter than 30 s is analysed
    /// with an eighth of the usual step, everything else with `CQ_HOP`.
    pub fn keys(&self, x: &[f32], short: bool, whole_track: bool) -> Option<(i32, i32)> {
        let hop = if whole_track && short { CQ_HOP / 8 } else { CQ_HOP };
        let cq = self.chroma(x, hop, !short)?;
        let raw = cq.raw.as_deref().map(|data| rules::RawMatrix { data, frames: cq.frames, rate: self.rate, hop });
        Some(rules::keys(&cq.chroma, short, raw))
    }
}

/// Result of the constant-Q stage for one buffer.
pub struct ConstantQ {
    /// Squared weighted pitch-class energies, index 0 = A.
    pub chroma: [f32; 12],
    /// `raw[bin * frames + frame]`: magnitudes before normalisation and smoothing.
    pub raw: Option<Vec<f32>>,
    pub frames: usize,
}

/// Best and second-best key from pitch-class energies alone (no window vote); see
/// `key_rules` for the stages.
#[allow(dead_code)]
pub fn candidates(chroma: &[f32; 12], short: bool) -> (i32, i32) {
    rules::keys(chroma, short, None)
}

// ------------------------------------------------------------------------------------------
// Whole analysis
// ------------------------------------------------------------------------------------------

/// Beats between segment boundaries, from tempo and duration.
fn segment_step(bpm: f32, dur: f32) -> usize {
    if bpm > 75.0 && bpm < 90.0 && dur > 240.0 && dur < 501.0 {
        4
    } else if bpm >= 90.0 && bpm < 95.0 && dur > 210.0 && dur < 501.0 {
        4
    } else if bpm >= 119.0 && bpm <= 125.0 && dur > 360.0 && dur < 501.0 {
        4
    } else if bpm >= 125.0 && bpm <= 127.0 && dur > 405.0 && dur < 501.0 {
        4
    } else if bpm > 135.0 && bpm <= 140.0 && dur > 360.0 && dur < 501.0 {
        4
    } else if (bpm <= 141.0 && dur < 501.0) || (bpm >= 151.0 && dur < 180.0) {
        2
    } else if dur >= 1200.0 {
        8
    } else {
        4
    }
}

pub fn analyze(left: &[f32], right: Option<&[f32]>, sr: u32, bpm: f32, beats: &[GridBeat]) -> Trace {
    let dec = decimate(left, right, sr);
    analyze_decimated(&dec, left.len(), sr, bpm, beats)
}

pub fn analyze_decimated(dec: &[f32], total: usize, sr: u32, bpm: f32, beats: &[GridBeat]) -> Trace {
    let mut tr = Trace { key: -1, ..Default::default() };
    let fsr = sr as f32;
    let rate = fsr * 0.125;
    let n = dec.len();
    if n == 0 || sr == 0 {
        return tr;
    }
    let pad = fsr * 0.42875 > n as f32;
    let segmented = !pad && !beats.is_empty();
    let dur = total as f32 / fsr;
    let step = segment_step(bpm, dur);
    tr.step = step;
    let mut pos: Vec<i64> = vec![];
    if let Some(b0) = beats.first() {
        let start = if (2..=4).contains(&b0.num) { 5 - b0.num as usize } else { 0 };
        let per_ms = (sr / 1000) as i64;
        let mut k = start;
        while k < beats.len() {
            pos.push(beats[k].ms as i64 * per_ms);
            k += step;
        }
    }
    let nseg = pos.len().max(2) - 1;
    let mut cut = cut_beats(dec, rate);
    if pad {
        // getKey clears the segment flag and allocates a zeroed buffer
        // rounded up to a whole number of clip lengths. Only the original
        // frames go through CutBeats, then pitch and key use the full buffer.
        let min_len = if fsr * 0.0046875 > n as f32 { fsr * 0.1875 } else { fsr * 0.42875 };
        cut.resize(n * (min_len / n as f32).ceil() as usize, 0.0);
    }
    tr.tune = reference_pitch(&cut, rate);
    let bank = Bank::new(rate, tr.tune);
    let long = rate * 30.0 <= n as f32;
    tr.whole = bank.keys(&cut, !long, true).unwrap_or((0, 0));
    let mut segs = vec![(0i32, 0i32); nseg];
    if !segmented {
        segs[0] = tr.whole;
    } else {
        let (t1, t2, t3) = (fsr * 0.5375, fsr * 0.0046875, fsr * 0.1875);
        let mut prev = 0i64;
        let mut off = 0usize;
        let mut tiled: Vec<f32> = vec![];
        for i in 0..nseg {
            if i + 1 >= pos.len() {
                break;
            }
            let len = (pos[i + 1] - prev) / 8;
            if len <= 0 || (n as i64) < 4 * len + off as i64 {
                break;
            }
            let len = len as usize;
            let seg = &cut[off..off + len];
            let lf = len as f32;
            let data: &[f32] = if t1 <= lf {
                seg
            } else {
                let reps = ((if t2 <= lf { t1 } else { t3 }) / lf).ceil() as usize;
                tiled.clear();
                for _ in 0..reps {
                    tiled.extend_from_slice(seg);
                }
                &tiled
            };
            let short = rate * 30.0 > data.len() as f32;
            if let Some(k) = bank.keys(data, short, false) {
                segs[i] = k;
            }
            off += len;
            prev = pos[i + 1];
        }
    }
    tr.key = super::key_judge::judge(tr.whole, &segs, segmented, bpm);
    tr.segs = segs;
    tr
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_kernel_products_keep_the_scalar_rounding_order() {
        let samples = |n: usize, seed: u32| {
            let mut state = seed;
            (0..n).map(|_| {
                state = state.wrapping_mul(1664525).wrapping_add(1013904223);
                state as i32 as f32 / 65536.0
            }).collect::<Vec<_>>()
        };
        let x = samples(300, 29);
        let c = samples(300, 37);
        let s = samples(300, 41);
        for n in 0..=256 {
            // Includes unaligned starts, short kernels and every possible tail.
            let x = &x[1..1 + n];
            let scalar = |kernel: &[f32]| {
                let mut a = [0f32; 16];
                let stop = n / 16 * 16;
                for i in 0..stop {
                    a[i % 16] = kernel[i].mul_add(x[i], a[i % 16]);
                }
                let lane = |j: usize| a[j + 12] + (a[j + 8] + (a[j + 4] + a[j]));
                let mut v = (lane(0) + lane(1)) + (lane(2) + lane(3));
                for i in stop..n {
                    v = kernel[i].mul_add(x[i], v);
                }
                v
            };
            assert_eq!(dot2(x, &c[2..], &s[3..]), (scalar(&c[2..]), scalar(&s[3..])));
        }
    }

    #[test]
    fn adding_a_window_preserves_earlier_overlap_and_ignores_padding() {
        for (rate, hop, start) in [(5512.5, 64, 32), (6000., 128, 1440)] {
            let end = FFT_LEN + hop * (start + WINDOWS + 1);
            let x: Vec<f32> = (0..end).map(|i| (i as f32 * 0.04).sin() + (i % 23) as f32).collect();
            let full = cut_beats(&x, rate);
            assert!(full.iter().any(|v| v.abs() > 0.001));
            for extra in 0..=WINDOWS {
                let next = hop * (start + extra);
                let shorter = cut_beats(&x[..next + FFT_LEN], rate);
                assert_eq!(shorter[..next], full[..next]);
                assert!(shorter[shorter.len() - hop..].iter().all(|v| *v == 0.));
            }
        }
    }
}
