//! Input of the Enhanced (beta) key detector (`key_nn.rs`): the spectrogram the released
//! MusicalKeyCNN (github.com/a1ex90/MusicalKeyCNN, MIT, commit 61d8fc1) computes in
//! `predict_keys.preprocess_audio`, reproduced from its Python code and from the library
//! versions it was checked against (librosa 1.0.1, torchaudio 2.11.1, python-soxr 1.1.0):
//!
//! 1. mono = mean of the channels;
//! 2. other rates than 44.1 kHz: torchaudio's `Resample` (windowed sinc, Hann window, 6 zero
//!    crossings, roll-off 0.99), ported below;
//! 3. `librosa.cqt(y, sr=44100, hop_length=8820, n_bins=105, bins_per_octave=24, fmin=65)` with
//!    librosa's defaults (filter_scale 1, norm 1, sparsity 0.01, Hann window, scale=True, zero
//!    padding, recursive octave halving with soxr's "HQ" quality);
//! 4. `log1p(abs(cqt))`, and the last two frames are dropped (`spec[:, 0:-2]`).
//!
//! librosa's halving resampler is libsoxr's HQ 2:1 converter, which for this ratio is one
//! linear-phase low-pass. It is replaced by a Kaiser-windowed sinc designed to the same
//! response (389 taps; passband to 0.4566 of the output rate, stopband from 0.5, about 126 dB):
//! measured against soxr on a two-minute track the outputs differ by at most 1.1e-6 (signal
//! peak 1.2), the size of soxr's own single-precision rounding. Nothing is copied from soxr.
//!
//! Every filter here is computed from these constants at first use; no table ships with the
//! app.

use rustfft::{num_complex::Complex, FftPlanner};
use std::borrow::Cow;
use std::sync::OnceLock;

pub const SR: u32 = 44100;
pub const HOP: usize = 8820;
pub const N_BINS: usize = 105;
const BPO: usize = 24;
const FMIN: f64 = 65.0;
/// librosa's `sparsify_rows` quantile.
const SPARSITY: f32 = 0.01;

// ------------------------------------------------------------------------------------------
// Mono at 44.1 kHz
// ------------------------------------------------------------------------------------------

/// Mono at 44.1 kHz from interleaved samples with `channels` channels at `sr`: the channels'
/// mean (as torch's `mean(dim=0)`), then torchaudio's resampler when `sr` is not 44.1 kHz.
pub fn mono_44k(samples: &[f32], channels: usize, sr: u32) -> Vec<f32> {
    let ch = channels.max(1);
    let mono: Vec<f32> = if ch == 1 {
        samples.to_vec()
    } else if ch == 2 {
        samples.chunks_exact(2).map(|c| (c[0] + c[1]) / 2.0).collect()
    } else {
        samples.chunks_exact(ch).map(|c| c.iter().sum::<f32>() / ch as f32).collect()
    };
    if sr == SR || sr == 0 {
        mono
    } else {
        resample_torchaudio(&mono, sr, SR)
    }
}

fn gcd(a: u64, b: u64) -> u64 {
    if b == 0 {
        a
    } else {
        gcd(b, a % b)
    }
}

/// torchaudio.functional.resample(waveform, orig, new) with its defaults
/// (`_get_sinc_resample_kernel` + `_apply_sinc_resample_kernel`, torchaudio 2.11.1): the kernel
/// is computed in double precision (one step in single, as torch does) and kept in single.
pub fn resample_torchaudio(x: &[f32], orig: u32, new: u32) -> Vec<f32> {
    if orig == 0 || new == 0 || x.is_empty() {
        return vec![];
    }
    let g = gcd(orig as u64, new as u64);
    let (o, n) = ((orig as u64 / g) as usize, (new as u64 / g) as usize);
    if o == n {
        return x.to_vec();
    }
    resample_ratio(x, o, n, false)
}

fn resample_ratio(x: &[f32], o: usize, n: usize, force_compact: bool) -> Vec<f32> {
    const WIDTH_ZC: f64 = 6.0;
    let base = (o.min(n) as f64) * 0.99;
    let width = (WIDTH_ZC * o as f64 / base).ceil() as usize;
    let taps = 2 * width + o;
    let len = x.len();
    let target = (n as u128 * len as u128).div_ceil(o as u128) as usize;
    // torch.arange(0, -new, -1) / new is a single-precision division.
    let phase = |i: usize| ((-(i as i64)) as f32 / n as f32) as f64;
    let coefficient = |ph: f64, j: usize| {
        let idx = (j as f64 - width as f64) / o as f64;
        let t = ((ph + idx) * base).clamp(-WIDTH_ZC, WIDTH_ZC);
        let w = (t * std::f64::consts::PI / WIDTH_ZC / 2.0).cos().powi(2);
        let tp = t * std::f64::consts::PI;
        let s = if tp == 0.0 { 1.0 } else { tp.sin() / tp };
        (s * (w * (base / o as f64))) as f32
    };
    // For relatively prime rates the dense matrix can be enormous, e.g.
    // 44,099 -> 44,100 Hz. Only the window around the sinc is nonzero.
    // Keep one phase at a time and apply it to each block in the track.
    if force_compact || taps > 1024 || n * taps > 1 << 20 {
        let mut out = vec![0f32; target];
        let mut row = Vec::new();
        for i in 0..n.min(target) {
            let ph = phase(i);
            let start = (-ph * o as f64).floor() as usize;
            let end = (start + 2 * width + 1).min(taps);
            row.clear();
            row.extend((start..end).map(|j| coefficient(ph, j)));
            for (b, sample) in out[i..].iter_mut().step_by(n).enumerate() {
                let offset = b * o + start;
                let skip = width.saturating_sub(offset);
                let head = offset.saturating_sub(width);
                if head >= len {
                    break;
                }
                *sample = x[head..].iter().zip(&row[skip..]).map(|(x, w)| x * w).sum();
            }
        }
        return out;
    }
    // Zero padding: width before, width + o after (torch.nn.functional.pad).
    let mut padded = vec![0f32; width + len + width + o];
    padded[width..width + len].copy_from_slice(x);
    let blocks = (padded.len() - taps) / o + 1;
    let mut out = vec![0f32; blocks * n];
    // out[b*n + i] = sum_j kernel[i][j] * padded[b*o + j], as matrix products over tiles of
    // blocks: C[blocks x n] = X[blocks x taps] . K^T.
    let mut kt = vec![0f32; taps * n];
    for i in 0..n {
        let ph = phase(i);
        for j in 0..taps {
            kt[j * n + i] = coefficient(ph, j);
        }
    }
    const TILE: usize = 2048;
    let mut xm = vec![0f32; TILE * taps];
    let mut b0 = 0;
    while b0 < blocks {
        let nb = TILE.min(blocks - b0);
        for b in 0..nb {
            let s = (b0 + b) * o;
            xm[b * taps..(b + 1) * taps].copy_from_slice(&padded[s..s + taps]);
        }
        crate::vocal_rb_net::sgemm(nb, n, taps, &xm, &kt, &mut out[b0 * n..(b0 + nb) * n], 0.0);
        b0 += nb;
    }
    out.truncate(target);
    out
}

// ------------------------------------------------------------------------------------------
// Octave halving (librosa.resample(y, orig_sr=2, target_sr=1, res_type="soxr_hq", scale=True))
// ------------------------------------------------------------------------------------------

/// Half length of the halving low-pass (389 taps).
const HALF_TAPS: usize = 194;
/// Cut-off (fraction of the input rate) and Kaiser beta of the halving low-pass: fitted to the
/// impulse response of soxr's HQ 2:1 converter (rms difference 7e-8 per tap).
const HALF_FC: f64 = 0.239_217_956_986;
const HALF_BETA: f64 = 12.973_817_892_8;

fn bessel_i0(x: f64) -> f64 {
    // Power series; converges quickly for the arguments used here (|x| <= 13).
    let (mut sum, mut term, q) = (1.0f64, 1.0f64, x * x / 4.0);
    let mut k = 1.0f64;
    loop {
        term *= q / (k * k);
        sum += term;
        if term < sum * 1e-17 {
            break;
        }
        k += 1.0;
    }
    sum
}

fn halving_filter() -> Vec<f64> {
    let n = 2 * HALF_TAPS + 1;
    let i0b = bessel_i0(HALF_BETA);
    let mut h: Vec<f64> = (0..n)
        .map(|i| {
            let k = i as f64 - HALF_TAPS as f64;
            let r = 2.0 * i as f64 / (n - 1) as f64 - 1.0;
            let w = bessel_i0(HALF_BETA * (1.0 - r * r).max(0.0).sqrt()) / i0b;
            let a = 2.0 * HALF_FC * k;
            let sinc = if a == 0.0 {
                1.0
            } else {
                (std::f64::consts::PI * a).sin() / (std::f64::consts::PI * a)
            };
            2.0 * HALF_FC * sinc * w
        })
        .collect();
    let s: f64 = h.iter().sum();
    for v in &mut h {
        *v /= s;
    }
    h
}

#[cfg(all(test, target_os = "macos"))]
#[link(name = "Accelerate", kind = "framework")]
extern "C" {
    fn vDSP_desamp(a: *const f32, df: isize, f: *const f32, c: *mut f32, n: usize, p: usize);
}

/// Half the rate: zero-padded linear-phase low-pass, every second sample, times sqrt(2)
/// (librosa's `scale=True`), ceil(len / 2) samples. The direct form, kept as the reference for
/// `halve_fft`, which the app uses.
#[cfg(test)]
fn halve(x: &[f32], taps: &[f32]) -> Vec<f32> {
    let out_len = x.len().div_ceil(2);
    let mut padded = vec![0f32; HALF_TAPS + x.len() + HALF_TAPS + 2];
    padded[HALF_TAPS..HALF_TAPS + x.len()].copy_from_slice(x);
    let mut out = vec![0f32; out_len];
    #[cfg(target_os = "macos")]
    unsafe {
        // C[n] = sum_p A[2n + p] F[p] (the filter is symmetric, so this is the convolution).
        vDSP_desamp(padded.as_ptr(), 2, taps.as_ptr(), out.as_mut_ptr(), out_len, taps.len());
    }
    #[cfg(not(target_os = "macos"))]
    for (n, o) in out.iter_mut().enumerate() {
        *o = padded[2 * n..2 * n + taps.len()].iter().zip(taps).map(|(a, b)| a * b).sum();
    }
    // y_hat /= np.sqrt(ratio): a float64 division, stored in single precision.
    let s = 0.5f64.sqrt();
    for v in &mut out {
        *v = (*v as f64 / s) as f32;
    }
    out
}

/// FFT size of the fast halving (overlap-save); each block gives FFT - 388 filtered samples.
const HALVE_FFT: usize = 4096;

/// The halving low-pass as a spectrum for overlap-save correlation: conj(FFT(taps padded)).
fn halving_spectrum(taps: &[f32]) -> Vec<Complex<f32>> {
    let mut g = vec![Complex::new(0f32, 0f32); HALVE_FFT];
    for (i, t) in taps.iter().enumerate() {
        g[i] = Complex::new(*t, 0.0);
    }
    FftPlanner::<f32>::new().plan_fft_forward(HALVE_FFT).process(&mut g);
    // The inverse FFT is unnormalised: fold 1 / N in here.
    g.iter().map(|c| c.conj() / HALVE_FFT as f32).collect()
}

/// `halve` computed by FFT (overlap-save, two real blocks per complex transform): the same
/// filter, about five times fewer operations; the results agree to single-precision rounding.
fn halve_fft(x: Cow<'_, [f32]>, spec: &[Complex<f32>]) -> Vec<f32> {
    let p = 2 * HALF_TAPS;
    let l = HALVE_FFT - p;
    let out_len = x.len().div_ceil(2);
    let full = 2 * out_len; // filtered samples needed (every second one is kept)
                            // Input shifted by the filter's half length, zero outside: xp[i] = x[i - HALF_TAPS].
    let fill = |x: &[f32], dst: &mut [f32], from: usize| {
        dst.fill(0.0);
        let a = from.max(HALF_TAPS);
        let b = (from + dst.len()).min(HALF_TAPS + x.len());
        if b > a {
            dst[a - from..b - from].copy_from_slice(&x[a - HALF_TAPS..b - HALF_TAPS]);
        }
    };
    let mut planner = FftPlanner::<f32>::new();
    let fwd = planner.plan_fft_forward(HALVE_FFT);
    let inv = planner.plan_fft_inverse(HALVE_FFT);
    let mut buf = vec![Complex::new(0f32, 0f32); HALVE_FFT];
    let mut scratch = vec![Complex::new(0f32, 0f32); fwd.get_inplace_scratch_len().max(inv.get_inplace_scratch_len())];
    let (mut r0, mut r1) = (vec![0f32; HALVE_FFT], vec![0f32; HALVE_FFT]);
    // Two input blocks are copied into scratch before writing a single
    // result. Each pair advances the source by 2*l, and the destination
    // by l. Since l > HALF_TAPS, no later block reads a replaced sample.
    let (source, mut out) = match x {
        Cow::Borrowed(samples) => (Some(samples), vec![0f32; out_len]),
        Cow::Owned(samples) => (None, samples),
    };
    let s2 = 0.5f64.sqrt();
    let blocks = full.div_ceil(l);
    let mut b = 0;
    while b < blocks {
        // Blocks b and b + 1 in the real and imaginary parts.
        let input = source.unwrap_or(&out);
        fill(input, &mut r0, b * l);
        if b + 1 < blocks {
            fill(input, &mut r1, (b + 1) * l);
        } else {
            r1.fill(0.0);
        }
        for ((c, re), im) in buf.iter_mut().zip(&r0).zip(&r1) {
            *c = Complex::new(*re, *im);
        }
        fwd.process_with_scratch(&mut buf, &mut scratch);
        for (c, g) in buf.iter_mut().zip(spec) {
            *c *= *g;
        }
        inv.process_with_scratch(&mut buf, &mut scratch);
        for (k, bb) in [(0usize, b), (1, b + 1)] {
            if bb >= blocks {
                break;
            }
            // Filtered sample z = bb * l + m; the even ones are the output.
            let base = bb * l;
            let mut m = base % 2;
            while m < l && base + m < full {
                let v = if k == 0 { buf[m].re } else { buf[m].im };
                out[(base + m) / 2] = (v as f64 / s2) as f32;
                m += 2;
            }
        }
        b += 2;
    }
    out.truncate(out_len);
    out
}

// ------------------------------------------------------------------------------------------
// The constant-Q filter bank (librosa 1.0.1 `vqt` with gamma = 0)
// ------------------------------------------------------------------------------------------

struct Row {
    idx: Vec<u32>,
    val: Vec<Complex<f32>>,
}

struct Octave {
    /// Which signal: 0 = 44.1 kHz, 1 = 22.05 kHz, 2 = 11.025 kHz.
    signal: usize,
    hop: usize,
    n_fft: usize,
    /// Global index of the first bin of this octave.
    first_bin: usize,
    rows: Vec<Row>,
}

struct Plan {
    octaves: Vec<Octave>,
    /// 1 / sqrt(filter length at 44.1 kHz) per bin (librosa's `scale=True`).
    inv_sqrt_len: Vec<f64>,
    #[cfg(test)]
    halving: Vec<f32>,
    halving_spec: Vec<Complex<f32>>,
}

/// librosa.interval_frequencies(105, fmin=65, intervals="equal", bins_per_octave=24).
fn frequencies() -> Vec<f64> {
    let ratios: Vec<f64> = (0..BPO).map(|j| 2f64.powf(j as f64 / BPO as f64)).collect();
    let n_oct = N_BINS.div_ceil(BPO);
    let mut f: Vec<f64> = (0..n_oct)
        .flat_map(|o| ratios.iter().map(move |r| 2f64.powi(o as i32) * r))
        .take(N_BINS)
        .collect();
    f.sort_by(|a, b| a.partial_cmp(b).unwrap());
    f.iter().map(|r| r * FMIN).collect()
}

/// filters._relative_bandwidth.
fn relative_bandwidth(freqs: &[f64]) -> Vec<f64> {
    let n = freqs.len();
    let logf: Vec<f64> = freqs.iter().map(|f| f.log2()).collect();
    let mut bpo = vec![0f64; n];
    bpo[0] = 1.0 / (logf[1] - logf[0]);
    bpo[n - 1] = 1.0 / (logf[n - 1] - logf[n - 2]);
    for i in 1..n - 1 {
        bpo[i] = 2.0 / (logf[i + 1] - logf[i - 1]);
    }
    bpo.iter().map(|b| (2f64.powf(2.0 / b) - 1.0) / (2f64.powf(2.0 / b) + 1.0)).collect()
}

/// scipy.signal.get_window("hann", m) (periodic).
fn hann_periodic(m: usize) -> Vec<f64> {
    (0..m)
        .map(|i| 0.5 - 0.5 * (2.0 * std::f64::consts::PI * i as f64 / m as f64).cos())
        .collect()
}

/// One octave's sparse frequency-domain basis (`__vqt_filter_fft`, then the rescale by
/// sqrt(sr / my_sr)).
fn octave_basis(freqs: &[f64], alpha: &[f64], my_sr: f64, planner: &mut FftPlanner<f32>) -> (usize, Vec<Row>) {
    let lengths: Vec<f64> = freqs.iter().zip(alpha).map(|(f, a)| (1.0 / a) * my_sr / f).collect();
    let max_len = lengths.iter().cloned().fold(0.0, f64::max);
    let n_fft = 2f64.powf(max_len.log2().ceil()) as usize;
    let fft = planner.plan_fft_forward(n_fft);
    let rescale = (SR as f64 / my_sr).sqrt();
    let mut rows = Vec::with_capacity(freqs.len());
    for (&ilen, &freq) in lengths.iter().zip(freqs) {
        // np.arange(-ilen // 2, ilen // 2) * 2 * pi * freq / sr
        let (a, b) = ((-ilen / 2.0).floor(), (ilen / 2.0).floor());
        let m = (b - a) as usize;
        let win = hann_periodic(m);
        let mut sig: Vec<(f64, f64)> = (0..m)
            .map(|i| {
                let ang = (a + i as f64) * 2.0 * std::f64::consts::PI * freq / my_sr;
                (ang.cos() * win[i], ang.sin() * win[i])
            })
            .collect();
        let norm: f64 = sig.iter().map(|(re, im)| re.hypot(*im)).sum();
        for v in &mut sig {
            v.0 /= norm;
            v.1 /= norm;
        }
        // pad_center, cast to complex64, times lengths / n_fft (rounded to complex64 again).
        let lpad = (n_fft - m) / 2;
        let k = ilen / n_fft as f64;
        let mut buf = vec![Complex::new(0f32, 0f32); n_fft];
        for (i, (re, im)) in sig.iter().enumerate() {
            let (r32, i32_) = (*re as f32, *im as f32);
            buf[lpad + i] = Complex::new((r32 as f64 * k) as f32, (i32_ as f64 * k) as f32);
        }
        // scipy.fft.fft on complex64 (single precision), non-negative frequencies.
        fft.process(&mut buf);
        let half = n_fft / 2 + 1;
        let coef = &buf[..half];
        // sparsify_rows: drop the smallest coefficients holding < 1 % of the row's L1 mass.
        let mags: Vec<f32> = coef.iter().map(|c| c.norm()).collect();
        let total: f32 = pairwise_sum(&mags);
        let mut sorted = mags.clone();
        sorted.sort_by(|a, b| a.partial_cmp(b).unwrap());
        let mut cum = 0f32;
        let mut thresh = sorted[0];
        for &v in &sorted {
            cum += v / total;
            if cum >= SPARSITY {
                thresh = v;
                break;
            }
        }
        let mut row = Row { idx: vec![], val: vec![] };
        for (j, c) in coef.iter().enumerate() {
            if mags[j] >= thresh {
                row.idx.push(j as u32);
                row.val.push(Complex::new((c.re as f64 * rescale) as f32, (c.im as f64 * rescale) as f32));
            }
        }
        rows.push(row);
    }
    (n_fft, rows)
}

/// numpy's pairwise summation (blocks of 8 below 128 elements), for the row norms.
fn pairwise_sum(v: &[f32]) -> f32 {
    if v.len() < 8 {
        return v.iter().fold(0f32, |a, b| a + b);
    }
    if v.len() <= 128 {
        let mut r = [0f32; 8];
        r.copy_from_slice(&v[..8]);
        let mut i = 8;
        while i + 8 <= v.len() {
            for k in 0..8 {
                r[k] += v[i + k];
            }
            i += 8;
        }
        let mut res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]));
        while i < v.len() {
            res += v[i];
            i += 1;
        }
        return res;
    }
    let mut n2 = v.len() / 2;
    n2 -= n2 % 8;
    pairwise_sum(&v[..n2]) + pairwise_sum(&v[n2..])
}

fn plan() -> &'static Plan {
    filterbank(false)
}

// Keep the original octave boundaries bit for bit. Moving the edges of
// librosa's slices would change its 105 filters even in the unshifted view.
pub const PITCH_MARGIN: usize = BPO / 2;

fn filterbank(wide: bool) -> &'static Plan {
    static P: OnceLock<Plan> = OnceLock::new();
    static WIDE: OnceLock<Plan> = OnceLock::new();
    let cache = if wide { &WIDE } else { &P };
    cache.get_or_init(|| {
        let freqs = frequencies();
        let alpha = relative_bandwidth(&freqs);
        let mut planner = FftPlanner::<f32>::new();
        let n_oct = N_BINS.div_ceil(BPO);
        let mut octaves = Vec::new();
        let (mut sr, mut hop, mut signal) = (SR as f64, HOP, 0usize);
        for i in 0..n_oct {
            // librosa's slices: the top 24 bins first, then each octave below.
            let hi = N_BINS - BPO * i;
            let lo = hi.saturating_sub(BPO);
            let (n_fft, rows) = octave_basis(&freqs[lo..hi], &alpha[lo..hi], sr, &mut planner);
            octaves.push(Octave {
                signal,
                hop,
                n_fft,
                first_bin: lo,
                rows,
            });
            // Halve when the hop is even and the next octave's top is below a fifth of the rate.
            if i + 1 < n_oct && hop % 2 == 0 && freqs[lo - 1] <= sr / 5.0 {
                hop /= 2;
                sr /= 2.0;
                signal += 1;
            }
        }
        let mut inv_sqrt_len: Vec<f64> = freqs.iter().zip(&alpha).map(|(f, a)| 1.0 / ((1.0 / a) * SR as f64 / f).sqrt()).collect();
        if wide {
            for o in &mut octaves {
                o.first_bin += PITCH_MARGIN;
            }
            // Twelve extra real filters per edge, two bins per semitone.
            // Reuse the same audio at quarter rate for low notes and at
            // full rate for high notes. The track length never changes.
            let extra = PITCH_MARGIN as i32;
            for (start, first_bin, signal) in [(-extra, 0, 2usize), (N_BINS as i32, N_BINS + PITCH_MARGIN, 0)] {
                let edge: Vec<_> = (start..start + extra)
                    .map(|j| FMIN * 2f64.powf(j as f64 / BPO as f64))
                    .collect();
                let alpha = relative_bandwidth(&edge);
                let rate = SR as f64 / (1usize << signal) as f64;
                let (n_fft, rows) = octave_basis(&edge, &alpha, rate, &mut planner);
                octaves.push(Octave { signal, hop: HOP >> signal, n_fft, first_bin, rows });
                let scales = edge.iter().zip(&alpha)
                    .map(|(f, a)| 1.0 / ((1.0 / a) * SR as f64 / f).sqrt());
                if start < 0 {
                    inv_sqrt_len.splice(..0, scales);
                } else {
                    inv_sqrt_len.extend(scales);
                }
            }
        }
        let halving: Vec<f32> = halving_filter().iter().map(|v| *v as f32).collect();
        let halving_spec = halving_spectrum(&halving);
        Plan {
            octaves,
            inv_sqrt_len,
            #[cfg(test)]
            halving,
            halving_spec,
        }
    })
}

/// log1p |CQT| of mono 44.1 kHz audio, bins × frames (row-major, `N_BINS` rows), with the last
/// two frames dropped as the released code does. None when that leaves no frame.
pub fn spectrogram<'a>(mono: impl Into<Cow<'a, [f32]>>) -> Option<(Vec<f32>, usize)> {
    spectrum(mono.into(), plan())
}

pub fn pitch_spectrogram<'a>(mono: impl Into<Cow<'a, [f32]>>) -> Option<(Vec<f32>, usize)> {
    spectrum(mono.into(), filterbank(true))
}

fn spectrum(mut mono: Cow<'_, [f32]>, p: &Plan) -> Option<(Vec<f32>, usize)> {
    // Full rate always contributes one octave. Halving rounds signal
    // length up and divides its hop exactly, so no octave can be shorter.
    let cols = 1 + mono.len() / HOP;
    if cols < 3 {
        return None;
    }
    let t_out = cols - 2;
    let mut out = vec![0f32; p.inv_sqrt_len.len() * t_out];
    let mut planner = FftPlanner::<f32>::new();
    // Octaves on the same signal with the same frame size share one STFT.
    let mut done = vec![false; p.octaves.len()];
    // Process all rows of the current rate before reducing the signal.
    // The extra high filters are stored last, but use the original rate.
    let mut order: Vec<_> = p.octaves.iter().enumerate().collect();
    order.sort_by_key(|(_, o)| o.signal);
    let mut signal = 0;
    for (oi, o) in order {
        if done[oi] {
            continue;
        }
        let group: Vec<usize> = (oi..p.octaves.len())
            .filter(|&j| !done[j] && p.octaves[j].signal == o.signal && p.octaves[j].n_fft == o.n_fft && p.octaves[j].hop == o.hop)
            .collect();
        for &j in &group {
            done[j] = true;
        }
        while signal < o.signal {
            mono = Cow::Owned(halve_fft(mono, &p.halving_spec));
            signal += 1;
        }
        let y: &[f32] = &mono;
        let n_fft = o.n_fft;
        let m = n_fft / 2;
        // A real frame of n_fft samples as an n_fft/2-point complex FFT (even samples real, odd
        // imaginary); only the bins the filters use are unpacked: X[k] = E[k] + W^k O[k].
        let fft = planner.plan_fft_forward(m);
        let mut z = vec![Complex::new(0f32, 0f32); m];
        let mut scratch = vec![Complex::new(0f32, 0f32); fft.get_inplace_scratch_len()];
        let mut used: Vec<u32> = group
            .iter()
            .flat_map(|&j| p.octaves[j].rows.iter().flat_map(|r| r.idx.iter().copied()))
            .collect();
        used.sort_unstable();
        used.dedup();
        let tw: Vec<Complex<f64>> = used
            .iter()
            .map(|&k| Complex::from_polar(1.0, -2.0 * std::f64::consts::PI * k as f64 / n_fft as f64))
            .collect();
        let mut x = vec![Complex::new(0f64, 0f64); m + 1];
        let mut frame = vec![0f32; n_fft];
        for t in 0..t_out {
            // Frame t of the signal zero-padded by n_fft / 2 on both sides (window "ones").
            let start = (t * o.hop) as isize - m as isize;
            let (a, b) = (start.max(0) as usize, ((start + n_fft as isize).max(0) as usize).min(y.len()));
            frame.fill(0.0);
            if b > a {
                let off = (a as isize - start) as usize;
                frame[off..off + (b - a)].copy_from_slice(&y[a..b]);
            }
            for (i, c) in z.iter_mut().enumerate() {
                *c = Complex::new(frame[2 * i], frame[2 * i + 1]);
            }
            fft.process_with_scratch(&mut z, &mut scratch);
            for (u, &k) in used.iter().enumerate() {
                let k = k as usize;
                let zk = z[k % m];
                let zc = z[(m - k % m) % m].conj();
                let (zk, zc) = (Complex::new(zk.re as f64, zk.im as f64), Complex::new(zc.re as f64, zc.im as f64));
                let e = (zk + zc) * 0.5;
                let od = (zk - zc) * Complex::new(0.0, -0.5);
                x[k] = e + tw[u] * od;
            }
            for &j in &group {
                let oc = &p.octaves[j];
                for (r, row) in oc.rows.iter().enumerate() {
                    let mut acc = Complex::new(0f64, 0f64);
                    for (&ix, v) in row.idx.iter().zip(&row.val) {
                        acc += Complex::new(v.re as f64, v.im as f64) * x[ix as usize];
                    }
                    let bin = oc.first_bin + r;
                    let mag = (acc.norm() * p.inv_sqrt_len[bin]) as f32;
                    out[bin * t_out + t] = mag.ln_1p();
                }
            }
        }
    }
    Some((out, t_out))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plan_shape() {
        let p = plan();
        assert_eq!(p.octaves.len(), 5);
        let shape: Vec<(usize, usize, usize, usize)> = p.octaves.iter().map(|o| (o.signal, o.hop, o.n_fft, o.first_bin)).collect();
        // Octave 0 at 44.1 kHz, octave 1 at 22.05 kHz, the rest at 11.025 kHz (2205 is odd).
        assert_eq!(
            shape,
            vec![
                (0, 8820, 4096, 81),
                (1, 4410, 4096, 57),
                (2, 2205, 4096, 33),
                (2, 2205, 8192, 9),
                (2, 2205, 8192, 0)
            ]
        );
        assert_eq!(p.octaves.iter().map(|o| o.rows.len()).sum::<usize>(), N_BINS);
        let h: f32 = p.halving.iter().sum();
        assert!((h - 1.0).abs() < 1e-5);
    }

    #[test]
    fn owned_audio_halves_in_place_and_keeps_every_filter() {
        let p = plan();
        for n in [0, 1, 2, 3707, 3708, 3709, 7415, 7416, 7417, 12345, 88201, 441017] {
            let x: Vec<f32> = (0..n).map(|i| (i as f32 * 0.173).cos()).collect();
            let borrowed = halve_fft(Cow::Borrowed(&x), &p.halving_spec);
            let owned = halve_fft(Cow::Owned(x.clone()), &p.halving_spec);
            assert_eq!(owned, borrowed);
            assert!(spectrogram(x.clone()) == spectrogram(&x));
            assert!(pitch_spectrogram(x.clone()) == pitch_spectrogram(&x));
        }
    }

    #[test]
    fn sine_peaks_at_its_bin() {
        // 440 Hz: bin 24 * log2(440 / 65) = 66.2 -> 66.
        let x: Vec<f32> = (0..44100 * 5)
            .map(|i| (2.0 * std::f32::consts::PI * 440.0 * i as f32 / 44100.0).sin() * 0.5)
            .collect();
        let (s, t) = spectrogram(&x).unwrap();
        assert_eq!(t, 1 + x.len() / HOP - 2);
        let mid = t / 2;
        let best = (0..N_BINS).max_by(|a, b| s[a * t + mid].partial_cmp(&s[b * t + mid]).unwrap()).unwrap();
        assert_eq!(best, 66);
    }

    #[test]
    fn fast_halving_matches_the_direct_filter() {
        let p = plan();
        for n in [1usize, 2, 389, 3708, 3709, 7416, 20_001, 100_000] {
            let x: Vec<f32> = (0..n)
                .map(|i| ((i * 7919 % 1013) as f32 / 1013.0 - 0.5) + (i as f32 * 0.01).sin())
                .collect();
            let a = halve(&x, &p.halving);
            let b = halve_fft(Cow::Borrowed(&x), &p.halving_spec);
            assert_eq!(a.len(), b.len());
            let d = a.iter().zip(&b).map(|(u, v)| (u - v).abs()).fold(0f32, f32::max);
            assert!(d < 2e-5, "{n} samples: differ by {d}");
        }
    }

    #[test]
    fn compact_resampling_matches_dense_including_padded_edges() {
        let x: Vec<_> = (0..2167).map(|i| ((i as f32) * 0.017).sin()).collect();
        for (o, n) in [(160, 147), (147, 160), (5, 11), (2, 1), (320, 441)] {
            let dense = resample_ratio(&x, o, n, false);
            let compact = resample_ratio(&x, o, n, true);
            assert_eq!(compact.len(), dense.len());
            for (a, b) in compact.iter().zip(dense) {
                assert!((a - b).abs() < 2e-6, "{o} -> {n}: {a} vs {b}");
            }
        }
        let y = resample_torchaudio(&vec![0.25; 44099], 44099, 44100);
        assert_eq!(y.len(), 44100);
        assert!(y[20..44080].iter().all(|v| (v - 0.25).abs() < 1e-3));
    }

    #[test]
    fn resampler_keeps_length_rule() {
        let x = vec![0.25f32; 48000];
        let y = resample_torchaudio(&x, 48000, 44100);
        assert_eq!(y.len(), 44100);
        // A constant stays constant away from the edges.
        assert!((y[22050] - 0.25).abs() < 1e-3, "{}", y[22050]);
    }
}

#[cfg(test)]
mod bench {
    use super::*;

    /// Time of the front end's parts on 6 minutes of noise (one thread).
    #[test]
    #[ignore]
    fn key_nn_front_bench() {
        let mut s = 1u32;
        let x: Vec<f32> = (0..44100 * 360)
            .map(|_| {
                s = s.wrapping_mul(1664525).wrapping_add(1013904223);
                (s >> 8) as f32 / (1u32 << 24) as f32 - 0.5
            })
            .collect();
        let p = plan();
        let t = std::time::Instant::now();
        let h1 = halve_fft(Cow::Borrowed(&x), &p.halving_spec);
        let t1 = t.elapsed().as_secs_f64();
        let h2 = halve_fft(Cow::Borrowed(&h1), &p.halving_spec);
        let t2 = t.elapsed().as_secs_f64() - t1;
        let t = std::time::Instant::now();
        let (_, frames) = spectrogram(&x).unwrap();
        let ts = t.elapsed().as_secs_f64();
        println!(
            "halve 44.1k {t1:.3} s, halve 22k {t2:.3} s, whole spectrogram {ts:.3} s ({frames} frames, {} samples left)",
            h2.len()
        );
    }
}
