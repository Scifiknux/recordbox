//! Network stage of rekordbox's high precision BeatGrid analysis.
//!
//! rekordbox 7.2.19 (`madmom::analyze` 0x102307f8c) feeds the mono mix `(L + R) * 0.5` of the
//! analysed window to the TensorFlow SavedModel `Resources/models/detect_beat/model8` (model7 when
//! the tempo is allowed to change) and reads `StatefulPartitionedCall:1`. The graph, decoded from
//! `saved_model.pb`, is madmom's downbeat network:
//!
//! - three STFTs (frame 1024 / 2048 / 4096, hop 441 = 100 frames per second at 44.1 kHz), each
//!   with the signal padded by half a frame of zeros at both ends, a periodic Hann window and
//!   `1 + len / 441` frames; magnitudes of the bins below Nyquist;
//! - a logarithmic filterbank per STFT (21, 45 and 91 bands; the matrices are constants in the
//!   graph and are read from the installed file), `log10(1 + x)` computed as `ln(x + 1) * (1 / ln 10)`
//!   (the optimised graph multiplies by the reciprocal);
//! - the positive difference to the frame 1, 1 and 2 frames earlier, stacked: 314 values per frame;
//! - three bidirectional Keras `PeepholeLSTMCell` layers of 25 units (gates i, f, c, o; the input
//!   and forget gates look at the old cell state, the output gate at the new one), concatenated,
//!   and a dense softmax layer of 3 (no beat, beat, downbeat) of which columns 1 and 2 are kept.
//!
//! The weights are read at run time from the installed rekordbox (`variables/variables.index` +
//! `.data`, a TensorFlow tensor bundle); nothing of the model is part of this program.

use anyhow::{anyhow, bail, Context, Result};
use std::path::{Path, PathBuf};

pub const HOP: usize = 441;
pub const FRAME_SIZES: [usize; 3] = [1024, 2048, 4096];
pub const DIFF_FRAMES: [usize; 3] = [1, 1, 2];
pub const NUM_FEATURES: usize = 314;
const UNITS: usize = 25;
const GATES: usize = 4 * UNITS;

/// Where rekordbox keeps its beat models (`PREPDECK_RB_MODELS` overrides it).
pub fn models_dir() -> PathBuf {
    if let Ok(p) = std::env::var("PREPDECK_RB_MODELS") {
        return PathBuf::from(p);
    }
    PathBuf::from("/Applications/rekordbox 7/rekordbox.app/Contents/Resources/models/detect_beat")
}

// ------------------------------------------------------------------------------------------
// Protocol buffer and tensor bundle reading (just enough for these two files)
// ------------------------------------------------------------------------------------------

fn varint(b: &[u8], i: &mut usize) -> Option<u64> {
    let mut r = 0u64;
    let mut s = 0;
    loop {
        let c = *b.get(*i)?;
        *i += 1;
        r |= ((c & 0x7f) as u64) << s;
        s += 7;
        if c < 0x80 {
            return Some(r);
        }
        if s > 63 {
            return None;
        }
    }
}

/// Calls `f(field, payload)` for every length-delimited field and `g(field, value)` for every
/// varint field of one message.
fn fields<'a>(b: &'a [u8], mut f: impl FnMut(u32, &'a [u8]), mut g: impl FnMut(u32, u64)) -> Option<()> {
    let mut i = 0;
    while i < b.len() {
        let k = varint(b, &mut i)?;
        let (field, wire) = ((k >> 3) as u32, k & 7);
        match wire {
            0 => {
                let v = varint(b, &mut i)?;
                g(field, v);
            }
            1 => i += 8,
            2 => {
                let l = varint(b, &mut i)? as usize;
                let s = b.get(i..i + l)?;
                i += l;
                f(field, s);
            }
            5 => i += 4,
            _ => return None,
        }
    }
    Some(())
}

fn sub<'a>(b: &'a [u8], field: u32) -> Vec<&'a [u8]> {
    let mut v = vec![];
    fields(b, |f, s| if f == field { v.push(s) }, |_, _| {});
    v
}

/// The three filterbank matrices (bins x bands, row-major) of a SavedModel: the float constants
/// of shape [512 | 1024 | 2048, bands] in its function library.
pub fn read_filterbanks(saved_model: &[u8]) -> Result<[(usize, usize, Vec<f32>); 3]> {
    let mut found: [Option<(usize, usize, Vec<f32>)>; 3] = [None, None, None];
    for mg in sub(saved_model, 2) {
        for gd in sub(mg, 2) {
            let mut nodes: Vec<&[u8]> = sub(gd, 1);
            for lib in sub(gd, 2) {
                for func in sub(lib, 1) {
                    nodes.extend(sub(func, 3));
                }
            }
            for node in nodes {
                let mut is_const = false;
                fields(node, |f, s| if f == 2 && s == b"Const" { is_const = true }, |_, _| {});
                if !is_const {
                    continue;
                }
                for attr in sub(node, 5) {
                    let mut key: &[u8] = b"";
                    let mut val: &[u8] = b"";
                    fields(attr, |f, s| if f == 1 { key = s } else if f == 2 { val = s }, |_, _| {});
                    if key != b"value" {
                        continue;
                    }
                    for t in sub(val, 8) {
                        let mut dtype = 0;
                        let mut dims: Vec<u64> = vec![];
                        let mut content: &[u8] = b"";
                        fields(
                            t,
                            |f, s| {
                                if f == 2 {
                                    for d in sub(s, 2) {
                                        fields(d, |_, _| {}, |g, v| if g == 1 { dims.push(v) });
                                    }
                                } else if f == 4 {
                                    content = s;
                                }
                            },
                            |f, v| if f == 1 { dtype = v },
                        );
                        if dtype != 1 || dims.len() != 2 {
                            continue;
                        }
                        let (bins, bands) = (dims[0] as usize, dims[1] as usize);
                        let k = match bins {
                            512 => 0,
                            1024 => 1,
                            2048 => 2,
                            _ => continue,
                        };
                        if found[k].is_some() || content.len() != bins * bands * 4 {
                            continue;
                        }
                        let m = content.chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
                        found[k] = Some((bins, bands, m));
                    }
                }
            }
        }
    }
    let [a, b, c] = found;
    Ok([a.ok_or_else(|| anyhow!("no 512-bin filterbank"))?, b.ok_or_else(|| anyhow!("no 1024-bin filterbank"))?, c.ok_or_else(|| anyhow!("no 2048-bin filterbank"))?])
}

/// Entries of one SSTable block: (key, value).
fn block_entries(b: &[u8]) -> Option<Vec<(Vec<u8>, &[u8])>> {
    if b.len() < 4 {
        return None;
    }
    let nres = u32::from_le_bytes(b[b.len() - 4..].try_into().ok()?) as usize;
    let end = b.len().checked_sub(4 + 4 * nres)?;
    let mut i = 0;
    let mut key: Vec<u8> = vec![];
    let mut out = vec![];
    while i < end {
        let shared = varint(b, &mut i)? as usize;
        let own = varint(b, &mut i)? as usize;
        let vlen = varint(b, &mut i)? as usize;
        key.truncate(shared);
        key.extend_from_slice(b.get(i..i + own)?);
        i += own;
        out.push((key.clone(), b.get(i..i + vlen)?));
        i += vlen;
    }
    Some(out)
}

/// The float tensors of a TensorFlow tensor bundle (`prefix.index` + `prefix.data-00000-of-00001`):
/// name -> (shape, values).
pub fn read_bundle(prefix: &Path) -> Result<Vec<(String, Vec<usize>, Vec<f32>)>> {
    let index = std::fs::read(prefix.with_extension("index")).context("variables.index")?;
    let data = std::fs::read(prefix.with_extension("data-00000-of-00001")).context("variables.data")?;
    if index.len() < 48 || u64::from_le_bytes(index[index.len() - 8..].try_into().unwrap()) != 0xdb4775248b80fb57 {
        bail!("not a tensor bundle index");
    }
    let foot = &index[index.len() - 48..];
    let mut j = 0;
    let (_mo, _ms) = (varint(foot, &mut j), varint(foot, &mut j));
    let io = varint(foot, &mut j).ok_or_else(|| anyhow!("footer"))? as usize;
    let is = varint(foot, &mut j).ok_or_else(|| anyhow!("footer"))? as usize;
    let mut out = vec![];
    for (_, handle) in block_entries(index.get(io..io + is).ok_or_else(|| anyhow!("index block"))?).ok_or_else(|| anyhow!("index block"))? {
        let mut q = 0;
        let o = varint(handle, &mut q).ok_or_else(|| anyhow!("handle"))? as usize;
        let s = varint(handle, &mut q).ok_or_else(|| anyhow!("handle"))? as usize;
        for (key, val) in block_entries(index.get(o..o + s).ok_or_else(|| anyhow!("data block"))?).ok_or_else(|| anyhow!("data block"))? {
            if key.is_empty() {
                continue;
            }
            let (mut dtype, mut off, mut size, mut shard) = (0u64, 0u64, 0u64, 0u64);
            let mut shape = vec![];
            fields(
                val,
                |f, s| {
                    if f == 2 {
                        for d in sub(s, 2) {
                            fields(d, |_, _| {}, |g, v| if g == 1 { shape.push(v as usize) });
                        }
                    }
                },
                |f, v| match f {
                    1 => dtype = v,
                    3 => shard = v,
                    4 => off = v,
                    5 => size = v,
                    _ => {}
                },
            );
            if dtype != 1 || shard != 0 {
                continue;
            }
            let bytes = data.get(off as usize..(off + size) as usize).ok_or_else(|| anyhow!("tensor outside data file"))?;
            let v = bytes.chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
            out.push((String::from_utf8_lossy(&key).into_owned(), shape, v));
        }
    }
    Ok(out)
}

// ------------------------------------------------------------------------------------------
// The network
// ------------------------------------------------------------------------------------------

/// One filterbank band: the first bin with a non-zero weight and the weights from there.
struct Band {
    first: usize,
    w: Vec<f32>,
}

// ------------------------------------------------------------------------------------------
// The filterbank product as rekordbox's TensorFlow computes it
// ------------------------------------------------------------------------------------------
//
// The graph's `Tensordot` is a `MatMul` of the magnitudes (frames x bins) by the filterbank
// (bins x bands). TensorFlow 2.16.1 runs it as an Eigen tensor contraction on its intra-op thread
// pool, which rekordbox sizes to `std::thread::hardware_concurrency()` (`TFWrapper::
// defaultSessionOptions`). The sum per output therefore depends on how Eigen blocks the work for
// that many threads: the depth is cut into slices whose partial sums are added in order, and
// inside a slice the GEBP micro-kernel (`gebp_kernel<float, float, long, ..., 12, 8>`, the one
// the shipped build calls) accumulates in one of four ways depending on the output's band (row
// panel) and frame (column panel). Eigen's scheduling heuristics are ported below with the
// constants of rekordbox's build (cache sizes l1 16 KiB, l2 = l3 512 KiB as read from the running
// library; the blocking-size heuristic behaves as mr 12 / nr 4, the rest of the evaluator as
// nr 8), and the accumulation is replayed over each band's non-zero range (a zero weight adds
// nothing to a sum of non-negative products). Checked against TensorFlow's own MatMul on 108
// frame counts from 20 to 6001 at 15 threads and 42 more at 8 and 4 threads: identical.

const EIGEN_L1: i64 = 16384;
const EIGEN_L2: i64 = 524288;
const EIGEN_L3: i64 = 524288;
const EIGEN_MR: i64 = 12;
/// nr as `computeProductBlockingSizes` sees it.
const EIGEN_NR_BLOCKING: i64 = 4;
/// nr of the contraction evaluator's heuristics and of the kernel.
const EIGEN_NR: i64 = 8;

/// The intra-op thread count rekordbox gives TensorFlow (PREPDECK_HP_TF_THREADS overrides it,
/// for comparing with oracle runs made with another count).
pub fn tf_threads() -> i64 {
    if let Some(t) = std::env::var("PREPDECK_HP_TF_THREADS").ok().and_then(|v| v.parse::<i64>().ok()) {
        return t.max(1);
    }
    std::thread::available_parallelism().map(|n| n.get() as i64).unwrap_or(1).max(1)
}

fn eigen_div_ceil(a: i64, b: i64) -> i64 {
    (a + b - 1) / b
}

/// `computeProductBlockingSizes<float, float, 1>(k, m, n, threads)`.
fn eigen_blocking_sizes(mut k: i64, mut m: i64, mut n: i64, threads: i64) -> (i64, i64, i64) {
    let (mr, nr) = (EIGEN_MR, EIGEN_NR_BLOCKING);
    if threads > 1 {
        let (kdiv, ksub, kr) = (mr * 4 + nr * 4, mr * nr * 4, 8);
        let k_cache = kr.max(((EIGEN_L1 - ksub) / kdiv).min(320));
        if k_cache < k {
            k = k_cache - k_cache % kr;
        }
        let n_cache = (EIGEN_L2 - EIGEN_L1) / (nr * 4 * k);
        let npt = eigen_div_ceil(n, threads);
        if n_cache <= npt {
            n = n_cache - n_cache % nr;
        } else {
            n = n.min((npt + nr - 1) - ((npt + nr - 1) % nr));
        }
        if EIGEN_L3 > EIGEN_L2 {
            let m_cache = (EIGEN_L3 - EIGEN_L2) / (4 * k * threads);
            let mpt = eigen_div_ceil(m, threads);
            if m_cache < mpt && m_cache >= mr {
                m = m_cache - m_cache % mr;
            } else {
                m = m.min((mpt + mr - 1) - ((mpt + mr - 1) % mr));
            }
        }
        return (k, m, n);
    }
    if k.max(m.max(n)) < 48 {
        return (k, m, n);
    }
    let (k_peeling, k_div, k_sub) = (8, mr * 4 + nr * 4, mr * nr * 4);
    let max_kc = (((EIGEN_L1 - k_sub) / k_div) & !(k_peeling - 1)).max(1);
    let old_k = k;
    if k > max_kc {
        k = if k % max_kc == 0 { max_kc } else { max_kc - k_peeling * ((max_kc - 1 - (k % max_kc)) / (k_peeling * (k / max_kc + 1))) };
    }
    let actual_l2 = 1_572_864;
    let remaining_l1 = EIGEN_L1 - k_sub - m * k * 4;
    let max_nc = if remaining_l1 >= nr * 4 * k { remaining_l1 / (k * 4) } else { (3 * actual_l2) / (2 * 2 * max_kc * 4) };
    let nc = (actual_l2 / (2 * k * 4)).min(max_nc) & !(nr - 1);
    if n > nc {
        n = if n % nc == 0 { nc } else { nc - nr * ((nc - (n % nc)) / (nr * (n / nc + 1))) };
    } else if old_k == k {
        let problem_size = k * n * 4;
        let (mut actual_lm, mut max_mc) = (actual_l2, m);
        if problem_size <= 1024 {
            actual_lm = EIGEN_L1;
        } else if EIGEN_L3 != 0 && problem_size <= 32768 {
            actual_lm = EIGEN_L2;
            max_mc = max_mc.min(576);
        }
        let mut mc = (actual_lm / (3 * k * 4)).min(max_mc);
        if mc > mr {
            mc -= mc % mr;
        } else if mc == 0 {
            return (k, m, n);
        }
        m = if m % mc == 0 { mc } else { mc - mr * ((mc - (m % mc)) / (mr * (m / mc + 1))) };
    }
    (k, m, n)
}

/// `TensorContractionBlocking` sharded by column: (kc, mc, nc).
fn eigen_blocking(k: i64, m: i64, n: i64, threads: i64) -> (i64, i64, i64) {
    eigen_blocking_sizes(k, m, n, threads)
}

fn eigen_shard_by_col(m: i64, n: i64, t: i64) -> bool {
    let nr = EIGEN_NR;
    if m / t >= nr && (n / t < nr || (n / t < 4 * nr && n % (t * nr) != 0 && (m % (t * nr) == 0 || m / n >= 6))) {
        return false;
    }
    !(n / t < 16 * nr && m > n * 32)
}

/// `TensorOpCost`: bytes loaded, bytes stored, compute cycles.
#[derive(Clone, Copy)]
struct OpCost(f64, f64, f64);

impl OpCost {
    fn vec(ld: f64, st: f64, cc: f64) -> OpCost {
        // vectorized, packet size 4
        OpCost(ld, st, cc / 4.0)
    }
    fn plus(self, o: OpCost) -> OpCost {
        OpCost(self.0 + o.0, self.1 + o.1, self.2 + o.2)
    }
    fn times(self, s: f64) -> OpCost {
        OpCost(self.0 * s, self.1 * s, self.2 * s)
    }
    /// `TensorCostModel::totalCost` for `n` coefficients.
    fn total(self, n: f64) -> f64 {
        let l = 1.0 / 64.0 * 11.0;
        n * (l * self.0 + l * self.1 + self.2)
    }
}

fn eigen_bandwidth(by_col: bool, bm: i64, bn: i64, bk: i64) -> f64 {
    let b = if bk == 1 {
        4.0
    } else if (if by_col { bn } else { bm }) < EIGEN_NR || (if by_col { bm } else { bn }) < EIGEN_MR {
        2.0
    } else {
        0.5
    };
    // no EIGEN_VECTORIZE_FMA on arm64
    if b == 0.5 {
        1.0
    } else {
        b
    }
}

/// How Eigen evaluates an m x n output over depth k: `Ok((bk, bn))` for the blocked kernels
/// (one thread or many), `Err(threads)` for the path sharded by the inner dimension.
fn eigen_schedule(m: i64, n: i64, k: i64, max_threads: i64) -> Result<(i64, i64), i64> {
    // first approximation with two threads; the operands are plain maps (4 bytes per coefficient)
    let (bk, bm, bn) = eigen_blocking(k, m, n, 2);
    let _ = eigen_shard_by_col(m, n, 2);
    let kd = bk as f64;
    let cost = OpCost::vec(0.0, 0.0, kd * eigen_bandwidth(false, bm, bn, bk))
        .plus(OpCost::vec(0.0, 4.0, 0.0))
        .plus(OpCost::vec(4.0, 0.0, 0.0).times(kd / m as f64));
    let t = ((cost.total((n * m) as f64) - 100000.0) / 100000.0 + 0.9).min(i32::MAX as f64);
    let mut threads = max_threads.min(1.max(t as i32 as i64));
    // numThreadsInnerDim / shardByInnerDim
    let ci = OpCost::vec(0.0, 0.0, eigen_bandwidth(true, m, n, k) * m as f64 * n as f64).plus(OpCost::vec(0.0, 4.0, 0.0)).plus(OpCost::vec(4.0, 0.0, 0.0).times(n as f64));
    let parallel = ci.total(k as f64);
    let reduction = OpCost::vec(2.0, 1.0, 1.0).total((m * n) as f64);
    let (mut tk, mut best) = (1, parallel);
    let mut nt = 2;
    while nt <= max_threads {
        let c = parallel / nt as f64 + 100000.0 + nt as f64 * (reduction + 3000.0);
        if c < best {
            tk = nt;
            best = c;
        }
        nt += 2;
    }
    let nr = EIGEN_NR;
    let by_inner = !(n == 1 || tk < 2 || tk < threads || m * n * 4 > EIGEN_L3 / tk || k / tk < 2 * nr) && (m.max(n) / threads < nr || (k / tk > 8 * nr && (m.min(n) < 2 * nr || tk > threads)));
    if by_inner {
        return Err(tk);
    }
    if n == 1 {
        threads = 1;
    }
    let (bk, _, bn) = eigen_blocking(k, m, n, threads);
    Ok((bk, bn.min(n)))
}

/// The GEBP accumulation of one slice of the depth.
#[derive(Clone, Copy, PartialEq)]
enum Acc {
    /// fused multiply-adds in depth order
    Fused,
    /// even and odd depths in two accumulators, added, then the slice's last depth % 8 fused
    EvenOdd,
    /// separate multiply and add in depth order (the last row's scalar loops)
    Unfused,
    /// depths by their position mod 4 in four lanes, (l0 + l1) + (l2 + l3), then the rest fused
    Lanes,
}

/// `out` (frames x bands) += the product over the bins [ks, ke), in slices of `kc`, with column
/// panels of `nc` frames.
fn gebp_range(mag: &[f32], bins: usize, bank: &[Band], ks: usize, ke: usize, kc: usize, nc: usize, out: &mut [f32]) {
    let bands = bank.len();
    let frames = mag.len() / bins;
    // row panels: 3 x 4, 2 x 4, 4, 2 rows, then single rows
    let p3 = (bands / 12) * 12;
    let p2 = p3 + ((bands - p3) / 8) * 8;
    let p1 = p2 + ((bands - p2) / 4) * 4;
    let ph = p1 + ((bands - p1) / 2) * 2;
    for f in 0..frames {
        let panel = f / nc;
        let width = nc.min(frames - panel * nc);
        let j = f - panel * nc;
        // column panels of 8, then 4, then single columns
        let cols4 = j >= (width / 8) * 8 && j < (width / 4) * 4;
        let row = &mag[f * bins..(f + 1) * bins];
        for (b, band) in bank.iter().enumerate() {
            let single_row = b >= ph;
            let acc = match (cols4, single_row, b >= p2) {
                (true, true, _) => Acc::Lanes,
                (true, false, true) => Acc::EvenOdd,
                (false, true, _) => Acc::Unfused,
                _ => Acc::Fused,
            };
            let (first, last) = (band.first, band.first + band.w.len());
            let mut r = out[f * bands + b];
            let mut k0 = ks;
            while k0 < ke {
                let d = kc.min(ke - k0);
                let (lo, hi) = (first.max(k0), last.min(k0 + d));
                if lo < hi {
                    let term = |k: usize| (row[k], band.w[k - first]);
                    let s = match acc {
                        Acc::Fused => (lo..hi).fold(0f32, |c, k| {
                            let (m, w) = term(k);
                            m.mul_add(w, c)
                        }),
                        Acc::Unfused => (lo..hi).fold(0f32, |c, k| {
                            let (m, w) = term(k);
                            w * m + c
                        }),
                        Acc::EvenOdd => {
                            let peeled = k0 + (d & !7);
                            let (mut c, mut e) = (0f32, 0f32);
                            for k in lo..hi.min(peeled) {
                                let (m, w) = term(k);
                                if (k - k0) % 2 == 0 {
                                    c = m.mul_add(w, c);
                                } else {
                                    e = m.mul_add(w, e);
                                }
                            }
                            c += e;
                            for k in lo.max(peeled)..hi {
                                let (m, w) = term(k);
                                c = m.mul_add(w, c);
                            }
                            c
                        }
                        Acc::Lanes => {
                            let end4 = k0 + (d / 4) * 4;
                            let mut l = [0f32; 4];
                            for k in lo..hi.min(end4) {
                                let (m, w) = term(k);
                                l[(k - k0) % 4] = w.mul_add(m, l[(k - k0) % 4]);
                            }
                            let mut c = (l[0] + l[1]) + (l[2] + l[3]);
                            for k in lo.max(end4)..hi {
                                let (m, w) = term(k);
                                c = w.mul_add(m, c);
                            }
                            c
                        }
                    };
                    r += s;
                }
                k0 += d;
            }
            out[f * bands + b] = r;
        }
    }
}

/// The filterbank `MatMul` (frames x bins times bins x bands) of `mag` into `out` (frames x
/// bands), summed as rekordbox's TensorFlow sums it with `threads` intra-op threads.
fn filterbank_product(mag: &[f32], bins: usize, bank: &[Band], out: &mut [f32], threads: i64) {
    let bands = bank.len();
    let frames = mag.len() / bins;
    out.iter_mut().for_each(|v| *v = 0.0);
    if frames == 0 {
        return;
    }
    let (m, n, k) = (bands as i64, frames as i64, bins as i64);
    match eigen_schedule(m, n, k, threads) {
        Ok((bk, bn)) => gebp_range(mag, bins, bank, 0, bins, bk as usize, bn as usize, out),
        Err(tk) => {
            // EvalShardedByInnerDimContext: blocks of the depth, each its own product, then
            // added up four blocks at a time (the last m * n % 4 outputs in scalar order)
            let bs = k.min(48.max(eigen_div_ceil(eigen_div_ceil(k, tk), 8) * 8)) as usize;
            let nblocks = bins.div_ceil(bs);
            let mut bufs: Vec<Vec<f32>> = (0..nblocks)
                .map(|i| {
                    let (ks, ke) = (i * bs, ((i + 1) * bs).min(bins));
                    let (kc, _, nc) = eigen_blocking((ke - ks) as i64, m, n, nblocks as i64);
                    let mut o = vec![0f32; frames * bands];
                    gebp_range(mag, bins, bank, ks, ke, kc as usize, (nc.min(n)) as usize, &mut o);
                    o
                })
                .collect();
            let total = frames * bands;
            let tail = (total / 4) * 4;
            let add3 = |bufs: &mut Vec<Vec<f32>>, d: usize, s: [usize; 3]| {
                for e in 0..total {
                    let (a, b, c) = (bufs[s[0]][e], bufs[s[1]][e], bufs[s[2]][e]);
                    let v = bufs[d][e];
                    bufs[d][e] = if e < tail { (v + a) + (b + c) } else { v + ((a + b) + c) };
                }
            };
            let add1 = |bufs: &mut Vec<Vec<f32>>, d: usize, s: usize| {
                for e in 0..total {
                    let a = bufs[s][e];
                    bufs[d][e] += a;
                }
            };
            let ranges = nblocks.div_ceil(4);
            for r in 0..ranges {
                let size = if r + 1 < ranges { 4 } else { nblocks + 4 - 4 * ranges };
                let d = 4 * r;
                if size == 4 {
                    add3(&mut bufs, d, [d + 1, d + 2, d + 3]);
                } else {
                    for i in 1..size {
                        add1(&mut bufs, d, d + i);
                    }
                }
            }
            let mut l = 1;
            while l + 2 < ranges {
                add3(&mut bufs, 0, [4 * l, 4 * (l + 1), 4 * (l + 2)]);
                l += 3;
            }
            while l < ranges {
                add1(&mut bufs, 0, 4 * l);
                l += 1;
            }
            out.copy_from_slice(&bufs[0]);
        }
    }
}

/// The bands of a bins x bands filterbank matrix (row-major).
fn bank_from_matrix(m: &[f32], bins: usize) -> Vec<Band> {
    let bands = m.len() / bins;
    (0..bands)
        .map(|b| {
            let col: Vec<f32> = (0..bins).map(|k| m[k * bands + b]).collect();
            let first = col.iter().position(|&x| x != 0.0).unwrap_or(0);
            let last = col.iter().rposition(|&x| x != 0.0).map(|x| x + 1).unwrap_or(first);
            Band { first, w: col[first..last].to_vec() }
        })
        .collect()
}

struct Lstm {
    input: usize,
    /// input x 100, row-major (columns: i, f, c, o gates of 25 units each).
    w: Vec<f32>,
    /// 25 x 100.
    u: Vec<f32>,
    b: Vec<f32>,
    pi: Vec<f32>,
    pf: Vec<f32>,
    po: Vec<f32>,
}

pub struct Net {
    banks: [Vec<Band>; 3],
    /// [layer][0 = forward, 1 = backward]
    layers: Vec<[Lstm; 2]>,
    dense_w: Vec<Band>,
    dense_b: Vec<f32>,
}

impl Net {
    /// Reads `<dir>/saved_model.pb` and `<dir>/variables/variables.*`.
    pub fn load(dir: &Path) -> Result<Net> {
        let pb = std::fs::read(dir.join("saved_model.pb")).with_context(|| format!("{}", dir.display()))?;
        let fbs = read_filterbanks(&pb)?;
        let banks = fbs.map(|(bins, _, m)| bank_from_matrix(&m, bins));
        let mut vars: Vec<(usize, Vec<usize>, Vec<f32>)> = read_bundle(&dir.join("variables").join("variables"))?
            .into_iter()
            .filter_map(|(k, s, v)| {
                let n = k.strip_prefix("_TestLayerModel__rnn_model/variables/")?.split('/').next()?.parse().ok()?;
                Some((n, s, v))
            })
            .collect();
        vars.sort_by_key(|v| v.0);
        if vars.len() != 38 || vars.iter().enumerate().any(|(i, v)| v.0 != i) {
            bail!("unexpected variables in the beat model ({} found)", vars.len());
        }
        let mut it = vars.into_iter().map(|(_, s, v)| (s, v));
        let mut take = |shape: &[usize]| -> Result<Vec<f32>> {
            let (s, v) = it.next().ok_or_else(|| anyhow!("missing variable"))?;
            if s != shape {
                bail!("variable shape {s:?}, expected {shape:?}");
            }
            Ok(v)
        };
        let mut layers = vec![];
        for input in [NUM_FEATURES, 2 * UNITS, 2 * UNITS] {
            let mut dir_cell = || -> Result<Lstm> {
                Ok(Lstm {
                    input,
                    w: take(&[input, GATES])?,
                    u: take(&[UNITS, GATES])?,
                    b: take(&[GATES])?,
                    pi: take(&[UNITS])?,
                    pf: take(&[UNITS])?,
                    po: take(&[UNITS])?,
                })
            };
            let f = dir_cell()?;
            let b = dir_cell()?;
            layers.push([f, b]);
        }
        let dense_w = bank_from_matrix(&take(&[2 * UNITS, 3])?, 2 * UNITS);
        let dense_b = take(&[3])?;
        if banks[0].len() + banks[1].len() + banks[2].len() != NUM_FEATURES / 2 {
            bail!("filterbanks do not give {NUM_FEATURES} features");
        }
        Ok(Net { banks, layers, dense_w, dense_b })
    }

    /// Number of frames the graph makes for `n` samples.
    pub fn frames(n: usize) -> usize {
        1 + n / HOP
    }

    /// The 314 input values per frame, row-major (frames x 314).
    pub fn features(&self, mono: &[f32]) -> Vec<f32> {
        let n = Net::frames(mono.len());
        let mut out = vec![0f32; n * NUM_FEATURES];
        let mut col = 0;
        let threads = tf_threads();
        for (k, &size) in FRAME_SIZES.iter().enumerate() {
            let bank = &self.banks[k];
            let bands = bank.len();
            let win = hann_periodic(size);
            let fft = TfRealFft::new(size);
            let mut buf = vec![[0f32; 4]; size];
            let mut tmp = vec![[0f32; 4]; size];
            let half = size / 2;
            // |X| of bins 0 .. size/2 - 1 (the graph drops the Nyquist bin), frames x bins
            let mut mag = vec![0f32; n * half];
            for f0 in (0..n).step_by(4) {
                for (i, c) in buf.iter_mut().enumerate() {
                    for (l, v) in c.iter_mut().enumerate() {
                        let p = ((f0 + l) * HOP + i) as isize - half as isize;
                        let x = if f0 + l < n && p >= 0 && (p as usize) < mono.len() { mono[p as usize] } else { 0.0 };
                        *v = x * win[i];
                    }
                }
                fft.run4(&mut buf, &mut tmp);
                for l in 0..4.min(n - f0) {
                    let row = &mut mag[(f0 + l) * half..(f0 + l + 1) * half];
                    // TensorFlow's ComplexAbs is hypotf; bin 0 has no imaginary part
                    row[0] = buf[0][l].abs();
                    for b in 1..half {
                        row[b] = buf[2 * b - 1][l].hypot(buf[2 * b][l]);
                    }
                }
            }
            let mut spec = vec![0f32; n * bands];
            filterbank_product(&mag, half, bank, &mut spec, threads);
            // log10(1 + x) as the optimised graph computes it: `Log(x * 1 + 1)` over the whole
            // frames x bands tensor, then the division by ln 10 turned into a product with its
            // float reciprocal (TensorFlow's constant folding, ReduceDivToReciprocalMul)
            let total = spec.len();
            let inv_ln10 = 1.0f32 / std::f32::consts::LN_10;
            for (i, r) in spec.iter_mut().enumerate() {
                *r = tf_elementwise(i, total, *r * 1.0 + 1.0, tf_log_packet, f32::ln) * inv_ln10;
            }
            let d = DIFF_FRAMES[k];
            for f in 0..n {
                let o = &mut out[f * NUM_FEATURES + col..f * NUM_FEATURES + col + 2 * bands];
                for b in 0..bands {
                    let s = spec[f * bands + b];
                    o[b] = s;
                    o[bands + b] = if f >= d { (s - spec[(f - d) * bands + b]).max(0.0) } else { 0.0 };
                }
            }
            col += 2 * bands;
        }
        out
    }

    /// Beat and downbeat activations per frame for the given features (frames x 314).
    pub fn activations(&self, feats: &[f32]) -> Vec<[f32; 2]> {
        let n = feats.len() / NUM_FEATURES;
        let mut x = feats.to_vec();
        for layer in &self.layers {
            let mut y = vec![0f32; n * 2 * UNITS];
            run_lstm(&layer[0], &x, n, false, &mut y, 0);
            run_lstm(&layer[1], &x, n, true, &mut y, UNITS);
            x = y;
        }
        // The final dense layer is also a blocked TensorFlow MatMul. A scalar
        // dot product can reverse two nearly equal neighbouring beat scores.
        let mut logits = vec![0f32; n * 3];
        filterbank_product(&x, 2 * UNITS, &self.dense_w, &mut logits, tf_threads());
        beat_probabilities(&logits, &self.dense_b)
    }

    pub fn run(&self, mono: &[f32]) -> Vec<[f32; 2]> {
        self.activations(&self.features(mono))
    }
}

// ------------------------------------------------------------------------------------------
// The real FFT as rekordbox's TensorFlow computes it
// ------------------------------------------------------------------------------------------
//
// TensorFlow 2.16.1's CPU `RFFT` kernel calls DUCC0 (the commit TensorFlow pins, 3d28aadf):
// `r2c` -> `general_r2c` -> `pocketfft_r<float>(n)` (no vectorize flag), so for 1024, 2048 and
// 4096 `rfftpass::make_pass` picks `rfft_multipass` (no factor above 5, so not the complexify
// path) with the factors 4 4 4 4 4 / 2 4 4 4 4 4 / 4 4 4 4 4 4, each pass `rfftp4` / `rfftp2`
// (FFTPACK's radf4 / radf2), run last factor first. The twiddles come from `UnityRoots<float>`:
// two tables of cos / sin in double, multiplied and rounded to float. rekordbox's build fuses the
// products into the adds next to them (read from its disassembly: `rfftp4<float>::exec_<true,
// vtp<float,4>>` 0x6903d78, `rfftp2<float>::exec_` 0x6902590, `UnityRoots::operator[]`
// 0x68e7690), in the SIMD and the scalar kernels alike, so every frame rounds the same way
// whatever thread or lane runs it. The transforms run four frames at a time here (one per lane).

type Lanes = [f32; 4];

#[inline(always)]
fn ladd(a: Lanes, b: Lanes) -> Lanes {
    [a[0] + b[0], a[1] + b[1], a[2] + b[2], a[3] + b[3]]
}
#[inline(always)]
fn lsub(a: Lanes, b: Lanes) -> Lanes {
    [a[0] - b[0], a[1] - b[1], a[2] - b[2], a[3] - b[3]]
}
#[inline(always)]
fn lneg(a: Lanes) -> Lanes {
    [-a[0], -a[1], -a[2], -a[3]]
}
/// a * s + c with one rounding.
#[inline(always)]
fn lfma(a: Lanes, s: f32, c: Lanes) -> Lanes {
    [a[0].mul_add(s, c[0]), a[1].mul_add(s, c[1]), a[2].mul_add(s, c[2]), a[3].mul_add(s, c[3])]
}
#[inline(always)]
fn lmul(a: Lanes, s: f32) -> Lanes {
    [a[0] * s, a[1] * s, a[2] * s, a[3] * s]
}
/// DUCC0's MULPM as built: (c*e + d*f, c*f - d*e) with c*e and c*f fused.
#[inline(always)]
fn mulpm(c: f32, d: f32, e: Lanes, f: Lanes) -> (Lanes, Lanes) {
    (lfma(e, c, lmul(f, d)), lfma(f, c, lneg(lmul(e, d))))
}

/// `UnityRoots<float, Cmplx<float>>` of DUCC0 for length `n`.
struct UnityRoots {
    n: usize,
    mask: usize,
    shift: usize,
    v1: Vec<(f64, f64)>,
    v2: Vec<(f64, f64)>,
}

impl UnityRoots {
    fn calc(x: usize, n: usize, ang: f64) -> (f64, f64) {
        let mut x = x << 3;
        let cs =|v: usize| ((v as f64 * ang).cos(), (v as f64 * ang).sin());
        if x < 4 * n {
            if x < 2 * n {
                if x < n {
                    return cs(x);
                }
                let (c, s) = cs(2 * n - x);
                return (s, c);
            }
            x -= 2 * n;
            if x < n {
                let (c, s) = cs(x);
                return (-s, c);
            }
            let (c, s) = cs(2 * n - x);
            return (-c, s);
        }
        x = 8 * n - x;
        if x < 2 * n {
            if x < n {
                let (c, s) = cs(x);
                return (c, -s);
            }
            let (c, s) = cs(2 * n - x);
            return (s, -c);
        }
        x -= 2 * n;
        if x < n {
            let (c, s) = cs(x);
            return (-s, -c);
        }
        let (c, s) = cs(2 * n - x);
        (-c, -s)
    }

    fn new(n: usize) -> UnityRoots {
        let ang = 0.25 * std::f64::consts::PI / n as f64;
        let nval = (n + 2) / 2;
        let mut shift = 1;
        while (1usize << shift) * (1usize << shift) < nval {
            shift += 1;
        }
        let mask = (1usize << shift) - 1;
        let mut v1 = vec![(1.0, 0.0); mask + 1];
        for (i, v) in v1.iter_mut().enumerate().skip(1) {
            *v = UnityRoots::calc(i, n, ang);
        }
        let mut v2 = vec![(1.0, 0.0); (nval + mask) / (mask + 1)];
        for (i, v) in v2.iter_mut().enumerate().skip(1) {
            *v = UnityRoots::calc(i * (mask + 1), n, ang);
        }
        UnityRoots { n, mask, shift, v1, v2 }
    }

    fn get(&self, idx: usize) -> (f32, f32) {
        let (i, conj) = if 2 * idx <= self.n { (idx, false) } else { (self.n - idx, true) };
        let (a, b) = (self.v1[i & self.mask], self.v2[i >> self.shift]);
        let re = a.0.mul_add(b.0, -(a.1 * b.1));
        let im = a.1.mul_add(b.0, a.0 * b.1);
        (re as f32, if conj { -(im as f32) } else { im as f32 })
    }
}

/// One radix-4 or radix-2 forward pass (`rfftp4` / `rfftp2`).
struct RealPass {
    l1: usize,
    ido: usize,
    ip: usize,
    wa: Vec<f32>,
}

impl RealPass {
    fn new(l1: usize, ido: usize, ip: usize, roots: &UnityRoots) -> RealPass {
        let rfct = roots.n / (ip * l1 * ido);
        let mut wa = vec![0f32; (ip - 1) * (ido - 1)];
        for j in 1..ip {
            for i in 1..=(ido - 1) / 2 {
                let (re, im) = roots.get(rfct * j * l1 * i);
                wa[(j - 1) * (ido - 1) + 2 * i - 2] = re;
                wa[(j - 1) * (ido - 1) + 2 * i - 1] = im;
            }
        }
        RealPass { l1, ido, ip, wa }
    }

    fn run(&self, cc: &[Lanes], ch: &mut [Lanes]) {
        let (l1, ido, ip) = (self.l1, self.ido, self.ip);
        let c = |a: usize, b: usize, k: usize| a + ido * (b + l1 * k);
        let h = |a: usize, b: usize, k: usize| a + ido * (b + ip * k);
        let wa = |x: usize, i: usize| self.wa[i + x * (ido.max(1) - 1)];
        if ip == 4 {
            let hsqt2 = std::f64::consts::FRAC_1_SQRT_2 as f32;
            for k in 0..l1 {
                let tr1 = ladd(cc[c(0, k, 3)], cc[c(0, k, 1)]);
                ch[h(0, 2, k)] = lsub(cc[c(0, k, 3)], cc[c(0, k, 1)]);
                let tr2 = ladd(cc[c(0, k, 0)], cc[c(0, k, 2)]);
                ch[h(ido - 1, 1, k)] = lsub(cc[c(0, k, 0)], cc[c(0, k, 2)]);
                ch[h(0, 0, k)] = ladd(tr2, tr1);
                ch[h(ido - 1, 3, k)] = lsub(tr2, tr1);
            }
            if ido & 1 == 0 {
                for k in 0..l1 {
                    // ti1 = -hsqt2 (CC1 + CC3), tr1 = hsqt2 (CC1 - CC3), each product fused into
                    // both of its uses
                    let s = ladd(cc[c(ido - 1, k, 1)], cc[c(ido - 1, k, 3)]);
                    let d = lsub(cc[c(ido - 1, k, 1)], cc[c(ido - 1, k, 3)]);
                    let (c0, c2) = (cc[c(ido - 1, k, 0)], cc[c(ido - 1, k, 2)]);
                    ch[h(ido - 1, 0, k)] = lfma(d, hsqt2, c0);
                    ch[h(ido - 1, 2, k)] = lfma(d, -hsqt2, c0);
                    ch[h(0, 3, k)] = lfma(s, -hsqt2, c2);
                    ch[h(0, 1, k)] = lfma(s, -hsqt2, lneg(c2));
                }
            }
            if ido <= 2 {
                return;
            }
            for k in 0..l1 {
                let mut i = 2;
                while i < ido {
                    let ic = ido - i;
                    let (cr2, ci2) = mulpm(wa(0, i - 2), wa(0, i - 1), cc[c(i - 1, k, 1)], cc[c(i, k, 1)]);
                    let (cr3, ci3) = mulpm(wa(1, i - 2), wa(1, i - 1), cc[c(i - 1, k, 2)], cc[c(i, k, 2)]);
                    let (cr4, ci4) = mulpm(wa(2, i - 2), wa(2, i - 1), cc[c(i - 1, k, 3)], cc[c(i, k, 3)]);
                    let (tr1, tr4) = (ladd(cr4, cr2), lsub(cr4, cr2));
                    let (ti1, ti4) = (ladd(ci2, ci4), lsub(ci2, ci4));
                    let (tr2, tr3) = (ladd(cc[c(i - 1, k, 0)], cr3), lsub(cc[c(i - 1, k, 0)], cr3));
                    let (ti2, ti3) = (ladd(cc[c(i, k, 0)], ci3), lsub(cc[c(i, k, 0)], ci3));
                    ch[h(i - 1, 0, k)] = ladd(tr2, tr1);
                    ch[h(ic - 1, 3, k)] = lsub(tr2, tr1);
                    ch[h(i, 0, k)] = ladd(ti1, ti2);
                    ch[h(ic, 3, k)] = lsub(ti1, ti2);
                    ch[h(i - 1, 2, k)] = ladd(tr3, ti4);
                    ch[h(ic - 1, 1, k)] = lsub(tr3, ti4);
                    ch[h(i, 2, k)] = ladd(tr4, ti3);
                    ch[h(ic, 1, k)] = lsub(tr4, ti3);
                    i += 2;
                }
            }
        } else {
            for k in 0..l1 {
                ch[h(0, 0, k)] = ladd(cc[c(0, k, 0)], cc[c(0, k, 1)]);
                ch[h(ido - 1, 1, k)] = lsub(cc[c(0, k, 0)], cc[c(0, k, 1)]);
            }
            if ido & 1 == 0 {
                for k in 0..l1 {
                    ch[h(0, 1, k)] = lneg(cc[c(ido - 1, k, 1)]);
                    ch[h(ido - 1, 0, k)] = cc[c(ido - 1, k, 0)];
                }
            }
            if ido <= 2 {
                return;
            }
            for k in 0..l1 {
                let mut i = 2;
                while i < ido {
                    let ic = ido - i;
                    let (tr2, ti2) = mulpm(wa(0, i - 2), wa(0, i - 1), cc[c(i - 1, k, 1)], cc[c(i, k, 1)]);
                    ch[h(i - 1, 0, k)] = ladd(cc[c(i - 1, k, 0)], tr2);
                    ch[h(ic - 1, 1, k)] = lsub(cc[c(i - 1, k, 0)], tr2);
                    ch[h(i, 0, k)] = ladd(ti2, cc[c(i, k, 0)]);
                    ch[h(ic, 1, k)] = lsub(ti2, cc[c(i, k, 0)]);
                    i += 2;
                }
            }
        }
    }
}

/// The forward real FFT plan for one length (a power of two of at least 4).
pub(crate) struct TfRealFft {
    n: usize,
    passes: Vec<RealPass>,
}

impl TfRealFft {
    pub(crate) fn new(n: usize) -> TfRealFft {
        // rfftpass::factorize: fours, then a two (moved to the front)
        let mut factors = vec![];
        let mut m = n;
        while m & 3 == 0 {
            factors.push(4);
            m >>= 2;
        }
        if m & 1 == 0 {
            m >>= 1;
            factors.push(2);
            let last = factors.len() - 1;
            factors.swap(0, last);
        }
        assert!(m == 1, "TfRealFft: {n} is not a power of two");
        let roots = UnityRoots::new(n);
        let mut passes = vec![];
        let mut l1 = 1;
        for f in factors {
            passes.push(RealPass::new(l1, n / (f * l1), f, &roots));
            l1 *= f;
        }
        TfRealFft { n, passes }
    }

    /// Transforms four frames at once (one per lane) in place, using `tmp` (n lanes) as the
    /// second buffer. The result is FFTPACK's half-complex order: r0, r1, i1, ..., r(n/2).
    pub(crate) fn run4(&self, data: &mut [Lanes], tmp: &mut [Lanes]) {
        let (mut a, mut b) = (&mut data[..self.n], &mut tmp[..self.n]);
        let mut in_tmp = false;
        for p in self.passes.iter().rev() {
            p.run(a, b);
            std::mem::swap(&mut a, &mut b);
            in_tmp = !in_tmp;
        }
        if in_tmp {
            // the result is in `a`, which is `tmp`
            b.copy_from_slice(a);
        }
    }
}

/// tf.signal.hann_window(size, periodic=True) as the graph computes it in single precision.
/// (The graph's `Cos` is TensorFlow's kernel; the sizes are multiples of four, so every value
/// takes its packet path.)
pub fn hann_periodic(size: usize) -> Vec<f32> {
    (0..size).map(|i| 0.5f32 - 0.5f32 * tf_elementwise(i, size, 6.283_185_5f32 * i as f32 / size as f32, tf_cos_packet, f32::cos)).collect()
}

// TensorFlow 2.16's CPU kernels as rekordbox's bundled libtensorflow_cc runs them on arm64
// (read from its disassembly: `EvalRange<... scalar_tanh_op<float> ...>::run` 0x8d21850,
// `generic_fast_tanh_float<float>` 0x66a51c4, `EvalRange<... scalar_logistic_op<float> ...>::run`
// 0x8c8bc58). An element-wise op runs on NEON packets of four and on the elements left over one
// at a time, and the two paths round differently: in a 25-unit gate, units 0-23 take the packet
// path and unit 24 the scalar one.

/// Eigen's rational tanh on a packet (fused multiply-adds; the clamp is the non-FMA one).
#[inline]
pub(crate) fn tf_tanh_packet(a: f32) -> f32 {
    let c = f32::from_bits(0x40fcf84f);
    let x = a.min(c).max(-c);
    let x2 = x * x;
    let mut p = x2.mul_add(f32::from_bits(0xa59f25c0), f32::from_bits(0x2a61337e));
    for k in [0xaebd37ffu32, 0x335c0041, 0x3779434a, 0x3a270ded, 0x3ba059dc] {
        p = x2.mul_add(p, f32::from_bits(k));
    }
    let p = x * p;
    let mut q = x2.mul_add(f32::from_bits(0x35a0d3d8), f32::from_bits(0x38f895d6));
    q = q.mul_add(x2, f32::from_bits(0x3b14aa05));
    q = q.mul_add(x2, f32::from_bits(0x3ba059dd));
    if a.abs() < f32::from_bits(0x39d1b717) {
        x
    } else {
        p / q
    }
}

/// The same rational on a single element (separate multiplies and adds).
#[inline]
pub(crate) fn tf_tanh_scalar(a: f32) -> f32 {
    let c = f32::from_bits(0x40fcf84f);
    let x = a.min(c).max(-c);
    let x2 = x * x;
    let mut p = x2 * f32::from_bits(0xa59f25c0) + f32::from_bits(0x2a61337e);
    for k in [0xaebd37ffu32, 0x335c0041, 0x3779434a, 0x3a270ded, 0x3ba059dc] {
        p = x2 * p + f32::from_bits(k);
    }
    let mut q = f32::from_bits(0x35a0d3d8) * x2 + f32::from_bits(0x38f895d6);
    q = q * x2 + f32::from_bits(0x3b14aa05);
    let p = x * p;
    let q = x2 * q + f32::from_bits(0x3ba059dd);
    if a.abs() < f32::from_bits(0x39d1b717) {
        x
    } else {
        p / q
    }
}

/// Eigen's `pexp` on a packet: Cody-Waite reduction, a degree-5 polynomial, 2^m in three steps.
#[inline]
pub(crate) fn tf_exp_packet(x0: f32) -> f32 {
    let x = x0.min(f32::from_bits(0x42b1722d));
    let m = f32::from_bits(0x3fb8aa3b).mul_add(x, 0.5).floor();
    let r = f32::from_bits(0xbf318000).mul_add(m, x);
    let r = f32::from_bits(0x395e8083).mul_add(m, r);
    let r2 = r * r;
    let a = f32::from_bits(0x3ab42872).mul_add(r2, f32::from_bits(0x3d2aadcc));
    let b = f32::from_bits(0x3c091de6).mul_add(r2, f32::from_bits(0x3e2aaa47));
    let c = a.mul_add(r2, f32::from_bits(0x3efffffc));
    let c = b.mul_add(r, c);
    let y = c.mul_add(r2, r + 1.0);
    let mi = m.max(-278.0).min(278.0) as i32;
    let b = mi >> 2;
    let f = f32::from_bits(((b << 23) + 0x3f80_0000) as u32);
    let y = y * f * f * f;
    let g = f32::from_bits((((mi - b - 2 * b) << 23) + 0x3f80_0000) as u32);
    let e = (y * g).max(x0);
    if x0 < -104.0 {
        0.0
    } else {
        e
    }
}

/// Eigen's logistic on a packet: e / (1 + e) with e = exp(x), 1 where e overflows.
#[inline]
pub(crate) fn tf_sigmoid_packet(x: f32) -> f32 {
    let e = tf_exp_packet(x);
    if e == f32::INFINITY {
        1.0
    } else {
        e / (e + 1.0)
    }
}

/// The same on a single element, with the C library's expf.
#[inline]
pub(crate) fn tf_sigmoid_scalar(x: f32) -> f32 {
    let e = x.exp();
    if e == f32::INFINITY {
        1.0
    } else {
        e / (e + 1.0)
    }
}

/// Eigen's cosine on a packet (`psincos_float`, `EvalRange<... scalar_cos_op<float> ...>::run`
/// 0x86e5030): reduction by pi/2 in three parts, then the cosine or sine polynomial by quadrant.
/// Arguments of 71476 and more (a slower reduction in the original) do not occur here.
#[inline]
pub(crate) fn tf_cos_packet(a: f32) -> f32 {
    let x = a.abs();
    let y = x * f32::from_bits(0x3f22f983) + 12_582_912.0;
    let yr = y + -12_582_912.0;
    let r = f32::from_bits(0xbfc90fd8).mul_add(yr, x);
    let r = f32::from_bits(0xb4a8885a).mul_add(yr, r);
    let r = f32::from_bits(0xa7c234c4).mul_add(yr, r);
    let n = y.to_bits();
    let sign = (n << 30).wrapping_add(0x4000_0000) & 0x8000_0000;
    let x2 = r * r;
    let c = f32::from_bits(0x37cc730b).mul_add(x2, f32::from_bits(0xbab6036e));
    let c = x2.mul_add(c, f32::from_bits(0x3d2aaa9e));
    let c = x2.mul_add(c, -0.5);
    let c = x2.mul_add(c, 1.0);
    let sn = f32::from_bits(0xb94d70ca).mul_add(x2, f32::from_bits(0x3c0885d3));
    let sn = x2.mul_add(sn, f32::from_bits(0xbe2aaaa8));
    let sn = r.mul_add(x2 * sn, r);
    let v = if n & 1 == 0 { c } else { sn };
    f32::from_bits(v.to_bits() ^ sign)
}

/// Eigen's natural log on a packet (`plog_float`, `EvalRange<... scalar_log_op<float> ...>::run`
/// 0x89fc968): frexp (denormals scaled by 2^24), the mantissa moved to [sqrt(1/2), sqrt(2)) - 1, a
/// [2/3] rational, plus e * ln 2.
#[inline]
pub(crate) fn tf_log_packet(a: f32) -> f32 {
    // (TensorFlow runs with denormals flushed to zero: their log is -inf)
    if a != 0.0 && a.abs() < f32::MIN_POSITIVE {
        return f32::NEG_INFINITY;
    }
    let den = a.abs() < f32::from_bits(0x0080_0000);
    let xs = if den { a * f32::from_bits(0x4b80_0000) } else { a };
    let bias = if den { -150.0f32 } else { -126.0 };
    let expo = (xs.abs().to_bits() >> 23) as f32;
    let zero = a == 0.0;
    let special = expo == 255.0 || zero;
    let (m, e) = if special { (a, 0.0f32) } else { (f32::from_bits((xs.to_bits() & 0x807f_ffff) | 0x3f00_0000), bias + expo) };
    let lt = m < f32::from_bits(0x3f3504f3);
    let tmp = if lt { m } else { 0.0 };
    let x = m + -1.0;
    let e = e - if lt { 1.0 } else { 0.0 };
    let x = x + tmp;
    let p = f32::from_bits(0x3e3af1c9).mul_add(x, 1.0);
    let p = p.mul_add(x, 1.0);
    let p = x * p;
    let q = f32::from_bits(0x3d4b3a68).mul_add(x, f32::from_bits(0x3f19674d));
    let q = q.mul_add(x, 1.5);
    let q = q.mul_add(x, 1.0);
    let r = f32::from_bits(0x3f317218).mul_add(e, p / q);
    if a == f32::INFINITY {
        f32::INFINITY
    } else if !(a >= 0.0) {
        f32::NAN
    } else if zero {
        f32::NEG_INFINITY
    } else {
        r
    }
}

/// An element-wise kernel over `n` values as TensorFlow runs it on one block: packets of four,
/// the rest one at a time.
#[inline]
fn tf_elementwise(i: usize, n: usize, x: f32, packet: fn(f32) -> f32, scalar: fn(f32) -> f32) -> f32 {
    if i < n & !3 {
        packet(x)
    } else {
        scalar(x)
    }
}

/// Eigen's arm64 packet reciprocal for the softmax sum, which is in [1, 3].
/// Reproduce FRECPE with integer arithmetic on the leading nine significand bits,
/// then the two FRECPS refinements. This gives the same result on other CPUs.
#[inline]
fn softmax_reciprocal(x: f32) -> f32 {
    if !(1.0..=3.0).contains(&x) {
        return 1.0 / x;
    }
    let bits = x.to_bits();
    let a = 0x100 | ((bits >> 15) & 0xff);
    let estimate = ((1u32 << 19) / (2 * a + 1) + 1) / 2;
    let mut r = f32::from_bits(((253 - (bits >> 23)) << 23) | ((estimate - 256) << 15));
    r *= (-x).mul_add(r, 2.0);
    r * (-x).mul_add(r, 2.0)
}

/// The final three logits produce no-beat, beat, and downbeat probabilities.
/// TensorFlow 2.16.1's arm64 Eigen evaluator tiles the exponential over blocks of
/// 1,317 complete rows, taking packets of four then a scalar tail in each block.
/// The reciprocal is a separate operation over the row sums, with its own tail.
fn beat_probabilities(logits: &[f32], bias: &[f32]) -> Vec<[f32; 2]> {
    const ROWS: usize = 1317;
    let n = logits.len() / 3;
    let mut out = Vec::with_capacity(n);
    for block in logits.chunks(3 * ROWS) {
        for (t, z) in block.chunks_exact(3).enumerate() {
            let z = [z[0] + bias[0], z[1] + bias[1], z[2] + bias[2]];
            let m = z[0].max(z[1]).max(z[2]);
            let e = |j: usize| tf_elementwise(t * 3 + j, block.len(), z[j] - m, tf_exp_packet, f32::exp);
            let (e0, e1, e2) = (e(0), e(1), e(2));
            let sum = e0 + e1 + e2;
            let inv = if out.len() < (n & !3) { softmax_reciprocal(sum) } else { 1.0 / sum };
            out.push([e1 * inv, e2 * inv]);
        }
    }
    out
}

/// One direction of a peephole LSTM layer over `n` frames of `x` (n x l.input); writes the 25
/// outputs per frame into `y` (n x 50) at column `off`.
/// One row times a matrix (`MatMul` of [1 x k] by [k x 100]) as Eigen's matrix-vector product
/// does it: per output, a fused multiply-add chain over a block of columns (all of them when
/// there are fewer than 128, else 16 at a time), each block's sum added to the result.
#[inline]
fn tf_gemv(x: &[f32], w: &[f32], out: &mut [f32; GATES]) {
    let k = x.len();
    let block = if k < 128 { k.max(1) } else { 16 };
    *out = [0f32; GATES];
    let mut j2 = 0;
    while j2 < k {
        let jend = (j2 + block).min(k);
        let mut acc = [0f32; GATES];
        for j in j2..jend {
            let xv = x[j];
            let wr = &w[j * GATES..(j + 1) * GATES];
            for (a, &wv) in acc.iter_mut().zip(wr) {
                *a = wv.mul_add(xv, *a);
            }
        }
        for (o, a) in out.iter_mut().zip(&acc) {
            *o += a;
        }
        j2 = jend;
    }
}

fn run_lstm(l: &Lstm, x: &[f32], n: usize, reverse: bool, y: &mut [f32], off: usize) {
    // Input projection for every frame (the graph does it inside the loop, one frame at a time).
    let mut zx = vec![0f32; n * GATES];
    let mut row = [0f32; GATES];
    for t in 0..n {
        tf_gemv(&x[t * l.input..(t + 1) * l.input], &l.w, &mut row);
        zx[t * GATES..(t + 1) * GATES].copy_from_slice(&row);
    }
    let mut h = [0f32; UNITS];
    let mut c = [0f32; UNITS];
    let mut z = [0f32; GATES];
    let mut zh = [0f32; GATES];
    let (sp, ss, tp, ts) = (tf_sigmoid_packet as fn(f32) -> f32, tf_sigmoid_scalar as fn(f32) -> f32, tf_tanh_packet as fn(f32) -> f32, tf_tanh_scalar as fn(f32) -> f32);
    for step in 0..n {
        let t = if reverse { n - 1 - step } else { step };
        tf_gemv(&h, &l.u, &mut zh);
        for j in 0..GATES {
            z[j] = (zx[t * GATES + j] + zh[j]) + l.b[j];
        }
        for j in 0..UNITS {
            let i_g = tf_elementwise(j, UNITS, z[j] + l.pi[j] * c[j], sp, ss);
            let f_g = tf_elementwise(j, UNITS, z[UNITS + j] + l.pf[j] * c[j], sp, ss);
            let c_new = f_g * c[j] + i_g * tf_elementwise(j, UNITS, z[2 * UNITS + j], tp, ts);
            let o_g = tf_elementwise(j, UNITS, z[3 * UNITS + j] + l.po[j] * c_new, sp, ss);
            c[j] = c_new;
            h[j] = o_g * tf_elementwise(j, UNITS, c_new, tp, ts);
        }
        y[t * 2 * UNITS + off..t * 2 * UNITS + off + UNITS].copy_from_slice(&h);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn softmax_has_separate_packet_tails_for_exp_and_reciprocal() {
        // TensorFlow 2.16.1 on arm64, with deliberately identical synthetic logits.
        let x = [0.0, -0.125, -2.25].repeat(1319);
        let y = beat_probabilities(&x, &[0.0; 3]);
        assert_eq!(y[0].map(f32::to_bits), [0x3ee34b76, 0x3d592c03]);
        assert_eq!(y[1316].map(f32::to_bits), [0x3ee34b78, 0x3d592c04]);
        assert_eq!(y[1317].map(f32::to_bits), [0x3ee34b78, 0x3d592c05]);
        assert_eq!(y[1318], y[1316]);
    }

    #[test]
    fn periodic_hann_values() {
        let w = hann_periodic(4);
        // periodic Hann of length 4: 0, 0.5, 1, 0.5
        assert_eq!(w[0], 0.0);
        assert!((w[1] - 0.5).abs() < 1e-7 && (w[2] - 1.0).abs() < 1e-7 && (w[3] - 0.5).abs() < 1e-7);
    }

    /// One LSTM step by hand: x = 1 (one input), h = c = 0, all weights 0.1, biases 0, peepholes
    /// 0.5. z = 0.1 for every gate; i = f = sigmoid(0.1); c = i * tanh(0.1);
    /// o = sigmoid(0.1 + 0.5 c); h = o * tanh(c).
    #[test]
    fn lstm_cell_matches_hand_computation() {
        let l = Lstm {
            input: 1,
            w: vec![0.1; GATES],
            u: vec![0.1; UNITS * GATES],
            b: vec![0.0; GATES],
            pi: vec![0.5; UNITS],
            pf: vec![0.5; UNITS],
            po: vec![0.5; UNITS],
        };
        let mut y = vec![0f32; 2 * UNITS];
        run_lstm(&l, &[1.0], 1, false, &mut y, 0);
        let s = 1.0 / (1.0 + (-0.1f64).exp());
        let c = s * 0.1f64.tanh();
        let o = 1.0 / (1.0 + (-(0.1 + 0.5 * c)).exp());
        let h = o * c.tanh();
        assert!((y[0] as f64 - h).abs() < 1e-6, "{} vs {h}", y[0]);
        assert!(y[UNITS..].iter().all(|&v| v == 0.0));
        // Second step: h and c from step one feed back through U and the peepholes.
        let mut y2 = vec![0f32; 4 * UNITS];
        run_lstm(&l, &[1.0, 0.0], 2, false, &mut y2, 0);
        let zz = 0.1 * 25.0 * h; // x = 0, h . U column = 25 * 0.1 * h
        let i2 = 1.0 / (1.0 + (-(zz + 0.5 * c)).exp());
        let c2 = i2 * c + i2 * zz.tanh();
        let o2 = 1.0 / (1.0 + (-(zz + 0.5 * c2)).exp());
        let h2 = o2 * c2.tanh();
        assert!((y2[2 * UNITS] as f64 - h2).abs() < 1e-6, "{} vs {h2}", y2[2 * UNITS]);
    }

    /// Features of a known signal against values worked out by hand: a constant 0 input gives
    /// log10(1 + 0) = 0 everywhere; a single impulse at sample 0 shows up only in the frame
    /// centred on it (frame 0) with |X| = window value at the centre (1.0) in every bin.
    #[test]
    fn feature_front_end_by_hand() {
        let bank = |bins: usize, bands: usize| (0..bands).map(|b| Band { first: b * (bins / bands), w: vec![1.0; 2] }).collect::<Vec<_>>();
        let net = Net { banks: [bank(512, 21), bank(1024, 45), bank(2048, 91)], layers: vec![], dense_w: vec![], dense_b: vec![] };
        let zero = net.features(&vec![0.0; 2000]);
        assert_eq!(zero.len(), Net::frames(2000) * NUM_FEATURES);
        assert!(zero.iter().all(|&v| v == 0.0));
        let mut imp = vec![0.0f32; 2000];
        imp[0] = 1.0;
        let f = net.features(&imp);
        // Frame 0 is centred on sample 0: window value w[N/2] = 1, so |X[k]| = 1 for every bin
        // and every band of two bins sums to 2: log10(3).
        let l3 = 3f32.ln() / std::f32::consts::LN_10;
        assert!((f[0] - l3).abs() < 1e-6, "{}", f[0]);
        // Its difference column is 0: there is no earlier frame.
        assert_eq!(f[21], 0.0);
        // Frame 1 of the 1024 STFT covers samples -71..953: the impulse sits at offset 71 with
        // window value 0.5 - 0.5 cos(2 pi 71 / 1024).
        let w71 = 0.5 - 0.5 * (2.0 * std::f64::consts::PI * 71.0 / 1024.0).cos();
        let v = ((2.0 * w71 + 1.0).log10()) as f32;
        assert!((f[NUM_FEATURES] - v).abs() < 1e-5, "{} vs {v}", f[NUM_FEATURES]);
    }
}

#[cfg(test)]
mod eigen_probe {
    fn read_f32(p: &str) -> Vec<f32> {
        std::fs::read(p).unwrap().chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect()
    }

    /// TensorFlow's Tanh / Sigmoid kernels (scratch/harness/rbops on rekordbox's own
    /// libtensorflow_cc) against `tf_tanh_*` / `tf_sigmoid_*`, bit for bit. PREPDECK_HP_OPS = the
    /// folder with ops_x.f32 (inputs), ops_tanh.f32, ops_sig.f32 (TensorFlow's outputs).
    #[test]
    #[ignore]
    fn eigen_kernels_against_tensorflow() {
        let Ok(dir) = std::env::var("PREPDECK_HP_OPS") else { return };
        if std::fs::metadata(format!("{dir}/ops_x.f32")).is_ok() {
            let x = read_f32(&format!("{dir}/ops_x.f32"));
            let n = x.len();
            let report = |name: &str, want: &[f32], packet: fn(f32) -> f32, scalar: fn(f32) -> f32| {
                let bad = x.iter().zip(want).enumerate().filter(|(i, (&a, &w))| (if *i < n & !3 { packet(a) } else { scalar(a) }).to_bits() != w.to_bits()).count();
                eprintln!("  {name}: {bad} of {n} differ");
            };
            report("tanh", &read_f32(&format!("{dir}/ops_tanh.f32")), super::tf_tanh_packet, super::tf_tanh_scalar);
            report("sigmoid", &read_f32(&format!("{dir}/ops_sig.f32")), super::tf_sigmoid_packet, super::tf_sigmoid_scalar);
        }
        // RFFT / ComplexAbs on windowed frames (fr<n>.f32; rfft<n>.f32 complex, rfa<n>.f32
        // magnitudes, from rbops RFFT / RFFTAbs) against TfRealFft
        for size in [1024usize, 2048, 4096] {
            let Ok(_) = std::fs::metadata(format!("{dir}/fr{size}.f32")) else { continue };
            let fr = read_f32(&format!("{dir}/fr{size}.f32"));
            let tc = read_f32(&format!("{dir}/rfft{size}.f32"));
            let ta = read_f32(&format!("{dir}/rfa{size}.f32"));
            let bins = size / 2 + 1;
            let fft = super::TfRealFft::new(size);
            let (mut buf, mut tmp) = (vec![[0f32; 4]; size], vec![[0f32; 4]; size]);
            let (mut re_bad, mut abs_bad, mut hyp_bad, mut worst) = (0usize, 0usize, 0usize, 0f32);
            let nf = fr.len() / size;
            for f0 in (0..nf).step_by(4) {
                for (i, c) in buf.iter_mut().enumerate() {
                    for (l, v) in c.iter_mut().enumerate() {
                        *v = if f0 + l < nf { fr[(f0 + l) * size + i] } else { 0.0 };
                    }
                }
                fft.run4(&mut buf, &mut tmp);
                for l in 0..4.min(nf - f0) {
                    let f = f0 + l;
                    for b in 0..bins {
                        let (pr, pi) = if b == 0 { (buf[0][l], 0.0) } else if b == size / 2 { (buf[size - 1][l], 0.0) } else { (buf[2 * b - 1][l], buf[2 * b][l]) };
                        let (r, i) = (tc[2 * (f * bins + b)], tc[2 * (f * bins + b) + 1]);
                        re_bad += (pr.to_bits() != r.to_bits() || pi.to_bits() != i.to_bits()) as usize;
                        let m = if b == 0 || b == size / 2 { pr.abs() } else { pr.hypot(pi) };
                        let w = ta[f * bins + b];
                        abs_bad += (m.to_bits() != w.to_bits()) as usize;
                        hyp_bad += (r.hypot(i).to_bits() != w.to_bits()) as usize;
                        worst = worst.max((m - w).abs() / w.max(1e-12));
                    }
                }
            }
            let tot = nf * bins;
            eprintln!("  rfft {size}: {tot} bins, complex differs {re_bad}, magnitude differs {abs_bad} (worst rel {worst:.2e}); hypotf of TF's complex vs TF's ComplexAbs differs {hyp_bad}");
        }
        // the filterbank MatMul (mag<2 bins>.f32 frames x bins, fb<bins>.f32, mm<2 bins>.f32 from
        // rbops MatMul with the default thread count)
        for bins in [512usize, 1024, 2048] {
            let (Ok(mag), Ok(fb), Ok(want)) = (std::fs::read(format!("{dir}/mag{}.f32", 2 * bins)), std::fs::read(format!("{dir}/fb{bins}.f32")), std::fs::read(format!("{dir}/mm{}.f32", 2 * bins))) else { continue };
            let f = |b: Vec<u8>| -> Vec<f32> { b.chunks_exact(4).map(|c| f32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect() };
            let (mag, fb, want) = (f(mag), f(fb), f(want));
            let bank = super::bank_from_matrix(&fb, bins);
            let mut out = vec![0f32; want.len()];
            super::filterbank_product(&mag, bins, &bank, &mut out, super::tf_threads());
            let bad = out.iter().zip(&want).filter(|(a, b)| a.to_bits() != b.to_bits()).count();
            eprintln!("  filterbank {bins} bins: {} frames, {bad} of {} outputs differ", mag.len() / bins, want.len());
        }
        for (name, xs, ys, f) in [("cos", "ops_cosx", "ops_cos", super::tf_cos_packet as fn(f32) -> f32), ("log", "ops_logx", "ops_log", super::tf_log_packet)] {
            if std::fs::metadata(format!("{dir}/{xs}.f32")).is_err() {
                continue;
            }
            let x = read_f32(&format!("{dir}/{xs}.f32"));
            let want = read_f32(&format!("{dir}/{ys}.f32"));
            let bad = want.iter().zip(&x).filter(|(w, a)| f(**a).to_bits() != w.to_bits()).count();
            eprintln!("  {name}: {bad} of {} differ", want.len());
        }
    }
}
