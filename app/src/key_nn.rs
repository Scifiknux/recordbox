//! Enhanced (beta) key analysis: recordbox's own option, not part of rekordbox.
//!
//! A small convolutional network (Korzeniowski & Widmer 2018, "Genre-agnostic key
//! classification with convolutional neural networks": nine convolutions, no dense layer,
//! global average) reads the constant-Q spectrogram of the whole track (`key_nn_front.rs`) and
//! gives a probability for each of the 24 keys. The weights are MusicalKeyCNN's released
//! checkpoint (A. Sommer, MIT licence), downloaded on first use into the models folder and
//! checked against its SHA-256; no weights are kept in the app. On 599 human-labelled dance
//! tracks (GiantSteps Key) it found 67.1 % of keys exactly against 60.1 % for the
//! rekordbox-compatible detector (checks/key-benchmark-2026-11-28).
//!
//! rekordbox's own detector (`key.rs`) stays the default; with Enhanced on both run and both
//! keys are kept (`key_nn_app.rs`), so switching back needs no new analysis.
//!
//! The forward pass is written out here (im2col and Accelerate's sgemm, batch norm folded into
//! the convolutions). Long tracks are processed in chunks of 2,048 frames with 64 frames of
//! overlap on each side, more than the network's reach (38 frames), so the result is the same
//! as one pass over the whole track.

use anyhow::{anyhow, bail, Context, Result};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use crate::key_nn_front as front;
#[path = "key_pitch.rs"]
mod pitch;

/// One downloadable key model.
pub struct KeyModel {
    pub id: &'static str,
    pub name: &'static str,
    /// File name in the models folder.
    pub file: &'static str,
    pub url: &'static str,
    pub sha256: &'static str,
    pub size: u64,
    pub licence: &'static str,
    pub source: &'static str,
}

/// MusicalKeyCNN `checkpoints/keynet.pt` at commit 61d8fc1 (2025-06-17 checkpoint), pinned on
/// 2026-11-28.
pub const MODEL: KeyModel = KeyModel {
    id: "musicalkeycnn",
    name: "MusicalKeyCNN",
    file: "musicalkeycnn-keynet-fc92072f.pt",
    url: "https://raw.githubusercontent.com/a1ex90/MusicalKeyCNN/61d8fc170f262410f66a12057adffc5aceea0b2c/checkpoints/keynet.pt",
    sha256: "fc92072f1b9b19552ce3b74a9c8ce0cecb97633a12ae524ac0d93c05800e354e",
    size: 1_874_533,
    licence: "MIT",
    source: "github.com/a1ex90/MusicalKeyCNN (A. Sommer; a reimplementation of Korzeniowski & Widmer 2018)",
};

pub fn model_path() -> PathBuf {
    crate::stems::models_dir().join(MODEL.file)
}

// The app only uses the pinned, verified checkpoint. Check the existing
// file too, since a partial or corrupt copy can have the expected size.
// Cache the parsed network, never a failed attempt or an unverified path.
static NETWORK: OnceLock<Ensemble> = OnceLock::new();

pub fn model_ready() -> bool {
    NETWORK.get().is_some() || verified(&model_path())
}

fn verified(path: &Path) -> bool {
    if !path.metadata().is_ok_and(|m| m.is_file() && m.len() == MODEL.size) {
        return false;
    }
    sha_hex(path).is_ok_and(|sha| sha == MODEL.sha256)
}

fn sha_hex(path: &Path) -> Result<String> {
    use sha2::{Digest, Sha256};
    let mut f = std::fs::File::open(path)?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 16];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(format!("{:x}", h.finalize()))
}

/// Download the model into the models folder (to a temporary name, checked against its
/// SHA-256, then renamed into place), as the stem models are fetched.
pub fn download(progress: &mut dyn FnMut(u64, u64), cancel: &std::sync::atomic::AtomicBool) -> Result<()> {
    let dest = model_path();
    if model_ready() {
        return Ok(());
    }
    let resp = ureq::get(MODEL.url)
        .timeout(std::time::Duration::from_secs(60))
        .call()
        .with_context(|| format!("downloading {}", MODEL.name))?;
    install_checkpoint(&dest, resp.into_reader(), progress, cancel)
}

fn install_checkpoint(dest: &Path, mut reader: impl Read, progress: &mut dyn FnMut(u64, u64), cancel: &std::sync::atomic::AtomicBool) -> Result<()> {
    let mut tmp = tempfile::NamedTempFile::new_in(dest.parent().context("missing models folder")?)?;
    let mut buf = vec![0u8; 1 << 16];
    let mut done = 0u64;
    loop {
        if cancel.load(std::sync::atomic::Ordering::Relaxed) {
            bail!("download stopped");
        }
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        done += n as u64;
        if done > MODEL.size {
            bail!("{} is larger than expected", MODEL.file);
        }
        tmp.write_all(&buf[..n])?;
        progress(done, MODEL.size);
    }
    tmp.as_file().sync_all()?;
    if done != MODEL.size || !verified(tmp.path()) {
        bail!("{} did not match its published checksum", MODEL.file);
    }
    if cancel.load(std::sync::atomic::Ordering::Relaxed) {
        bail!("download stopped");
    }
    tmp.persist(dest)?;
    Ok(())
}

// ------------------------------------------------------------------------------------------
// The network
// ------------------------------------------------------------------------------------------

/// A convolution with its batch norm folded in, followed by ELU.
struct Conv {
    cin: usize,
    cout: usize,
    k: usize,
    /// [cout][cin * k * k]
    w: Vec<f32>,
    b: Vec<f32>,
}

pub struct Net {
    convs: Vec<Conv>,
}

const BN_EPS: f64 = 1e-5;
pub const N_KEYS: usize = 24;

impl Net {
    /// From a PyTorch state dict (`torch.save(model.state_dict())`, MusicalKeyCNN's `KeyNet`).
    pub fn load(path: &Path) -> Result<Net> {
        Net::from_tensors(&read_state_dict(path)?, "")
    }

    /// From named tensors (`prefix` + MusicalKeyCNN's names, e.g. "m0.conv1.conv.weight").
    fn from_tensors(tensors: &[(String, (Vec<usize>, Vec<f32>))], prefix: &str) -> Result<Net> {
        let get = |name: &str| -> Result<&(Vec<usize>, Vec<f32>)> {
            let full = format!("{prefix}{name}");
            tensors
                .iter()
                .find(|(n, _)| *n == full)
                .map(|(_, t)| t)
                .ok_or_else(|| anyhow!("{full} missing from the checkpoint"))
        };
        let mut convs = Vec::new();
        for i in 1..=9 {
            let (ws, w) = get(&format!("conv{i}.conv.weight"))?;
            let (_, g) = get(&format!("conv{i}.bn.weight"))?;
            let (_, beta) = get(&format!("conv{i}.bn.bias"))?;
            let (_, mean) = get(&format!("conv{i}.bn.running_mean"))?;
            let (_, var) = get(&format!("conv{i}.bn.running_var"))?;
            if ws.len() != 4 || ws[2] != ws[3] {
                bail!("conv{i}: unexpected weight shape {ws:?}");
            }
            let (cout, cin, k) = (ws[0], ws[1], ws[2]);
            let kk = cin * k * k;
            let mut wf = vec![0f32; cout * kk];
            let mut bf = vec![0f32; cout];
            for o in 0..cout {
                let s = g[o] as f64 / (var[o] as f64 + BN_EPS).sqrt();
                for j in 0..kk {
                    wf[o * kk + j] = (w[o * kk + j] as f64 * s) as f32;
                }
                bf[o] = (beta[o] as f64 - mean[o] as f64 * s) as f32;
            }
            convs.push(Conv { cin, cout, k, w: wf, b: bf });
        }
        let shape: Vec<(usize, usize, usize)> = convs.iter().map(|c| (c.cin, c.cout, c.k)).collect();
        let nf = convs[0].cout;
        let want = vec![
            (1, nf, 5),
            (nf, nf, 3),
            (nf, 2 * nf, 3),
            (2 * nf, 2 * nf, 3),
            (2 * nf, 4 * nf, 3),
            (4 * nf, 4 * nf, 3),
            (4 * nf, 8 * nf, 3),
            (8 * nf, 8 * nf, 3),
            (8 * nf, N_KEYS, 1),
        ];
        if shape != want {
            bail!("not a KeyNet checkpoint: {shape:?}");
        }
        Ok(Net { convs })
    }

    /// Mean logits over the final map's positions (before the softmax) of a bins x frames
    /// spectrogram, and the number of frames used.
    pub fn logits(&self, spec: &[f32], frames: usize) -> Option<[f64; N_KEYS]> {
        let f8 = frames / 8;
        if f8 == 0 {
            return None;
        }
        const CHUNK: usize = 2048;
        const HALO: usize = 64;
        let mut sum = [0f64; N_KEYS];
        let mut count = 0usize;
        let mut s = 0usize;
        let end8 = f8 * 8;
        while s < end8 {
            let e = (s + CHUNK).min(end8);
            let a = s.saturating_sub(HALO);
            let b = if e + HALO >= frames { frames } else { e + HALO };
            let len = b - a;
            // The chunk's input, bins x len.
            let mut x = vec![0f32; front::N_BINS * len];
            for r in 0..front::N_BINS {
                x[r * len..(r + 1) * len].copy_from_slice(&spec[r * frames + a..r * frames + b]);
            }
            let (out, h, w) = self.forward(x, front::N_BINS, len);
            // Final-map columns of this chunk: global a / 8 + j; keep [s / 8, e / 8).
            for j in 0..w {
                let g = a / 8 + j;
                if g < s / 8 || g >= e / 8 {
                    continue;
                }
                for c in 0..N_KEYS {
                    for y in 0..h {
                        sum[c] += out[(c * h + y) * w + j] as f64;
                    }
                }
                count += h;
            }
            s = e;
        }
        if count == 0 {
            return None;
        }
        let mut m = [0f64; N_KEYS];
        for c in 0..N_KEYS {
            m[c] = sum[c] / count as f64;
        }
        Some(m)
    }

    /// The network up to (not including) the global average: [24][h][w].
    fn forward(&self, x: Vec<f32>, h: usize, w: usize) -> (Vec<f32>, usize, usize) {
        let (mut x, mut h, mut w) = (x, h, w);
        for (i, c) in self.convs.iter().enumerate() {
            let pool = matches!(i, 1 | 3 | 5);
            x = conv_elu(c, &x, h, w, pool);
            if pool {
                h /= 2;
                w /= 2;
            }
        }
        (x, h, w)
    }
}

fn elu(v: f32) -> f32 {
    if v > 0.0 {
        v
    } else {
        v.exp_m1()
    }
}

/// 'same' convolution (zero padding k / 2) as tiles of im2col . sgemm, plus bias and ELU.
fn conv_elu(c: &Conv, x: &[f32], h: usize, w: usize, pool: bool) -> Vec<f32> {
    let (k, p) = (c.k, c.k / 2);
    let kk = c.cin * k * k;
    let (oh, ow) = if pool { (h / 2, w / 2) } else { (h, w) };
    let mut out = vec![0f32; c.cout * oh * ow];
    // Time columns per tile: im2col of at most about 4 MB.
    let wt = ((1usize << 20) / (kk * h).max(1)).clamp(1, w.max(1));
    let mut cols = vec![0f32; kk * h * wt];
    let mut res = vec![0f32; c.cout * h * wt];
    // An odd tile width can split a 2x2 pool. Keep the first column of
    // each split pair so GEMM sees precisely the original tile dimensions.
    let mut edge = if pool && wt % 2 == 1 && wt < w {
        vec![[0f32; 2]; c.cout * oh]
    } else {
        Vec::new()
    };
    let mut w0 = 0;
    while w0 < w {
        let n = wt.min(w - w0);
        let ncol = h * n;
        // For a fixed horizontal offset the vertical kernel rows are only
        // shifted copies of the same tile. Pack the centre row once, then
        // use contiguous copies for its neighbours, padding the edges.
        for ci in 0..c.cin {
            let plane = &x[ci * h * w..(ci + 1) * h * w];
            for kx in 0..k {
                let pad = p.saturating_sub(w0 + kx).min(n);
                let start = (w0 + kx).saturating_sub(p).min(w);
                let copied = (n - pad).min(w - start);
                let center = ((ci * k + p) * k + kx) * ncol;
                let dst = &mut cols[center..center + ncol];
                let rows = dst.chunks_exact_mut(n).zip(plane.chunks_exact(w));
                if copied == n {
                    for (d, src) in rows {
                        d.copy_from_slice(&src[start..start + n]);
                    }
                } else {
                    for (d, src) in rows {
                        d[..pad].fill(0.);
                        d[pad..pad + copied].copy_from_slice(&src[start..start + copied]);
                        d[pad + copied..].fill(0.);
                    }
                }
                for dy in 1..=p {
                    let skip = dy.min(h) * n;
                    let top = center - dy * k * ncol;
                    let bot = center + dy * k * ncol;
                    cols[top..top + skip].fill(0.);
                    cols.copy_within(center..center + ncol - skip, top + skip);
                    cols.copy_within(center + skip..center + ncol, bot);
                    cols[bot + ncol - skip..bot + ncol].fill(0.);
                }
            }
        }
        crate::vocal_rb_net::sgemm(
            c.cout,
            ncol,
            kk,
            &c.w,
            &cols[..kk * ncol],
            &mut res[..c.cout * ncol],
            0.0,
        );
        if pool {
            // Bias and ELU are monotone. Keep only each raw maximum,
            // then apply both once, in the same order as before.
            let skip = w0 % 2;
            let end = (w0 + n) / 2;
            let carry = (w0 + n) % 2 != 0 && w0 + n < w;
            for o in 0..c.cout {
                let b = c.b[o];
                for y in 0..oh {
                    let row = o * oh + y;
                    let i = (o * h + 2 * y) * n;
                    let (top, bottom) = res[i..i + 2 * n].split_at(n);
                    let dest = &mut out[row * ow..(row + 1) * ow];
                    if skip != 0 {
                        let [upper, lower] = edge[row];
                        dest[w0 / 2] = elu(upper.max(top[0]).max(lower).max(bottom[0]) + b);
                    }
                    let dest = &mut dest[w0 / 2 + skip..end];
                    for ((v, upper), lower) in dest
                        .iter_mut()
                        .zip(top[skip..].chunks_exact(2))
                        .zip(bottom[skip..].chunks_exact(2))
                    {
                        let m = upper[0].max(upper[1]).max(lower[0]).max(lower[1]);
                        *v = elu(m + b);
                    }
                    if carry {
                        edge[row] = [top[n - 1], bottom[n - 1]];
                    }
                }
            }
        } else {
            for o in 0..c.cout {
                let b = c.b[o];
                for y in 0..h {
                    let src = &res[(o * h + y) * n..(o * h + y) * n + n];
                    let dst = &mut out[(o * h + y) * w + w0..(o * h + y) * w + w0 + n];
                    for (d, s) in dst.iter_mut().zip(src) {
                        *d = elu(*s + b);
                    }
                }
            }
        }
        w0 += n;
    }
    out
}

/// Several networks whose probabilities are averaged (an ensemble; one member for the released
/// checkpoint, where this is exactly its softmax).
pub struct Ensemble {
    pub members: Vec<Net>,
}

impl Ensemble {
    /// A `.pt` state dict (one network) or a `.safetensors` file whose members are prefixed
    /// "m0.", "m1.", ... (recordbox's own ensemble).
    pub fn load(path: &Path) -> Result<Ensemble> {
        // Multi-network checkpoints are for offline experiments only.
        #[cfg(test)]
        if path.extension().and_then(|e| e.to_str()) == Some("safetensors") {
            let raw = candle_core::safetensors::load(path, &candle_core::Device::Cpu).map_err(|e| anyhow!("{e}"))?;
            let mut tensors = Vec::new();
            for (name, t) in raw {
                let dims = t.dims().to_vec();
                let v = t
                    .to_dtype(candle_core::DType::F32)
                    .and_then(|t| t.flatten_all())
                    .and_then(|t| t.to_vec1::<f32>())
                    .map_err(|e| anyhow!("{e}"))?;
                tensors.push((name, (dims, v)));
            }
            let mut members = Vec::new();
            while tensors.iter().any(|(n, _)| n.starts_with(&format!("m{}.", members.len()))) {
                members.push(Net::from_tensors(&tensors, &format!("m{}.", members.len()))?);
            }
            if members.is_empty() {
                bail!("no ensemble members in {}", path.display());
            }
            return Ok(Ensemble { members });
        }
        Ok(Ensemble {
            members: vec![Net::load(path)?],
        })
    }

    /// Mean of the members' probabilities for a bins x frames spectrogram.
    pub fn probabilities(&self, spec: &[f32], frames: usize) -> Option<[f64; N_KEYS]> {
        let mut acc = [0f64; N_KEYS];
        for m in &self.members {
            let p = softmax(&m.logits(spec, frames)?);
            for i in 0..N_KEYS {
                acc[i] += p[i] / self.members.len() as f64;
            }
        }
        Some(acc)
    }
}

/// The tensors of a PyTorch state dict (zip format), as (name, (shape, f32 values)).
fn read_state_dict(path: &Path) -> Result<Vec<(String, (Vec<usize>, Vec<f32>))>> {
    let infos = candle_core::pickle::read_pth_tensor_info(path, false, None).map_err(|e| anyhow!("{e}"))?;
    let mut zip = zip::ZipArchive::new(std::io::BufReader::new(std::fs::File::open(path)?))?;
    let mut out = Vec::new();
    for info in infos {
        if info.dtype != candle_core::DType::F32 {
            continue; // num_batches_tracked (int64)
        }
        if !info.layout.is_contiguous() {
            bail!("{}: not contiguous", info.name);
        }
        let mut reader = zip.by_name(&info.path)?;
        let skip = info.layout.start_offset();
        if skip > 0 {
            std::io::copy(&mut reader.by_ref().take((skip * 4) as u64), &mut std::io::sink())?;
        }
        let n = info.layout.shape().elem_count();
        let mut bytes = vec![0u8; n * 4];
        reader.read_exact(&mut bytes)?;
        let vals: Vec<f32> = bytes.chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect();
        out.push((info.name.clone(), (info.layout.dims().to_vec(), vals)));
    }
    Ok(out)
}

/// The downloaded network, loaded once (None when it is missing or unusable).
pub fn net() -> Option<&'static Ensemble> {
    if let Some(n) = NETWORK.get() {
        return Some(n);
    }
    static LOADING: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _guard = LOADING.lock().ok()?;
    if NETWORK.get().is_none() {
        let path = model_path();
        if !verified(&path) {
            return None;
        }
        match Ensemble::load(&path) {
            Ok(n) => {
                let _ = NETWORK.set(n);
            }
            Err(e) => eprintln!("enhanced key analysis could not load {} ({e})", MODEL.file),
        }
    }
    NETWORK.get()
}

// ------------------------------------------------------------------------------------------
// Analysis
// ------------------------------------------------------------------------------------------

/// The network's answer for one track.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct NnKey {
    /// Camelot-ordered key index (`model::KEY_CLASSIC`): the network's class order is the same.
    pub key: i32,
    /// Probability of that key (softmax of the mean logits).
    pub conf: f32,
    /// Optional second opinion from 12 transpositions. Preserve the original
    /// estimate too, so changing the preference is reversible without a scan.
    pub pitch: Option<(i32, f32)>,
}

pub fn softmax(l: &[f64; N_KEYS]) -> [f64; N_KEYS] {
    let m = l.iter().cloned().fold(f64::NEG_INFINITY, f64::max);
    let mut p = [0f64; N_KEYS];
    let mut s = 0.0;
    for i in 0..N_KEYS {
        p[i] = (l[i] - m).exp();
        s += p[i];
    }
    for v in &mut p {
        *v /= s;
    }
    p
}

pub fn pick(p: &[f64; N_KEYS]) -> NnKey {
    let mut best = 0;
    for i in 1..N_KEYS {
        if p[i] > p[best] {
            best = i;
        }
    }
    NnKey {
        key: best as i32,
        conf: p[best] as f32,
        pitch: None,
    }
}

fn is_mp3(path: &str) -> bool {
    path.to_ascii_lowercase().ends_with(".mp3")
}

/// An MP3 decoded the way the released code reads it (torchaudio.load, i.e. FFmpeg): the
/// encoder and decoder delay trimmed from the LAME tag, the Info frame not played (symphonia
/// with gapless decoding; it clamps samples to +-1, FFmpeg does not). The analysis decode
/// follows rekordbox instead (its mpg123: 16-bit, an Info frame of silence and the decoder
/// delay kept, 1,681 samples later on the benchmark's files), and that offset alone moved the
/// network's probabilities by up to 0.22.
/// Returns the mono samples (the channels' mean), the channel count of what is returned (1)
/// and the rate.
#[cfg(test)]
pub fn decode_like_reference(path: &str) -> Option<(Vec<f32>, usize, u32)> {
    decode_reference(path, None).map(|(m, sr, _)| (m, 1, sr))
}

/// Read the reference MP3 timeline, stopping after `limit` frames if given. Also returns the
/// length the container declares for the trimmed audio, when it does.
fn decode_reference(path: &str, limit: Option<usize>) -> Option<(Vec<f32>, u32, Option<u64>)> {
    use symphonia::core::{
        audio::SampleBuffer, codecs::DecoderOptions, formats::FormatOptions, io::MediaSourceStream, meta::MetadataOptions, probe::Hint,
    };
    let file = std::fs::File::open(path).ok()?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(ext) = Path::new(path).extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }
    let probed = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions {
                enable_gapless: true,
                ..Default::default()
            },
            &MetadataOptions::default(),
        )
        .ok()?;
    let mut format = probed.format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != symphonia::core::codecs::CODEC_TYPE_NULL)?
        .clone();
    let mut decoder = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .ok()?;
    let (mut out, mut ch, mut sr) = (Vec::<f32>::new(), 0usize, track.codec_params.sample_rate.unwrap_or(0));
    let declared = track.codec_params.n_frames;
    let mut sbuf: Option<SampleBuffer<f32>> = None;
    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(symphonia::core::errors::Error::IoError(_)) | Err(symphonia::core::errors::Error::ResetRequired) => break,
            Err(_) => return None,
        };
        if packet.track_id() != track.id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(symphonia::core::errors::Error::DecodeError(_)) => continue,
            Err(_) => return None,
        };
        let spec = *decoded.spec();
        sr = spec.rate;
        ch = spec.channels.count();
        if sbuf.as_ref().map(|b| b.capacity() < decoded.capacity() * ch).unwrap_or(true) {
            sbuf = Some(SampleBuffer::<f32>::new(decoded.capacity() as u64, spec));
        }
        let b = sbuf.as_mut().unwrap();
        b.copy_interleaved_ref(decoded);
        // Mono at once (the channels' mean, as torch's mean(dim=0)): a third of the memory.
        match ch {
            1 => out.extend_from_slice(b.samples()),
            2 => out.extend(b.samples().chunks_exact(2).map(|c| (c[0] + c[1]) / 2.0)),
            _ => out.extend(b.samples().chunks_exact(ch).map(|c| c.iter().sum::<f32>() / ch as f32)),
        }
        if limit.map(|l| out.len() >= l).unwrap_or(false) {
            break;
        }
    }
    (ch > 0 && !out.is_empty()).then_some((out, sr, declared))
}

/// The analysis decode of an MP3 moved onto the released decoder's timeline, without decoding
/// the whole file again: the first 12 s are decoded the reference way, the exact lag between
/// the two decodes is found on a stretch of music (all 1,024 samples within 1e-3, and checked
/// again 4 s later), and the analysis samples are shifted by it and cut to the reference
/// length. None when no single lag fits (then the whole file is decoded again).
fn aligned_mono(path: &str, dec: &crate::audio::Decoded) -> Option<Vec<f32>> {
    let (head, sr, declared) = decode_reference(path, Some(12 * dec.sr.max(1) as usize))?;
    if sr != dec.sr || head.len() < 6 * sr as usize {
        return None;
    }
    let a = dec.mono();
    const W: usize = 1024;
    const MAX_LAG: isize = 8192;
    const TOL: f32 = 1e-3;
    // A stretch of music: not silent, no sample near full scale (both decoders clamp there).
    let good = |p: usize| -> bool {
        let w = &head[p..p + W];
        let peak = w.iter().fold(0f32, |m, v| m.max(v.abs()));
        let energy = w.iter().map(|v| v * v).sum::<f32>() / W as f32;
        peak < 0.95 && energy > 1e-6
    };
    let fits = |p: usize, lag: isize| -> bool {
        let s = p as isize + lag;
        if s < 0 || s as usize + W > a.len() {
            return false;
        }
        let s = s as usize;
        (0..W).all(|i| (a[s + i] - head[p + i]).abs() <= TOL)
    };
    let p = (sr as usize / 2..head.len() - 5 * sr as usize).step_by(W).find(|&p| good(p))?;
    let lags: Vec<isize> = (-MAX_LAG..=MAX_LAG).filter(|&lag| fits(p, lag)).collect();
    let [lag] = lags[..] else { return None };
    let p2 = (p + 4 * sr as usize..head.len() - W).step_by(W).find(|&q| good(q))?;
    if !fits(p2, lag) {
        return None;
    }
    let len = match declared {
        Some(n) if n > 0 => n as usize,
        _ => (a.len() as isize - lag).max(0) as usize,
    };
    let mut out = vec![0f32; len];
    for (i, o) in out.iter_mut().enumerate() {
        let j = i as isize + lag;
        if j >= 0 && (j as usize) < a.len() {
            *o = a[j as usize];
        }
    }
    Some(out)
}

/// Mono 44.1 kHz samples as the network should see the file at `path` (its analysis decode
/// `dec`): for an MP3 on the released decoder's timeline (`aligned_mono`, else decoded again),
/// otherwise the analysis decode itself.
pub fn enhanced_mono(path: &str, dec: &crate::audio::Decoded) -> Vec<f32> {
    if is_mp3(path) {
        if let Some(m) = aligned_mono(path, dec) {
            return front::mono_44k(&m, 1, dec.sr);
        }
        if let Some((m, sr, _)) = decode_reference(path, None) {
            return front::mono_44k(&m, 1, sr);
        }
    }
    front::mono_44k(&dec.samples, 2, dec.sr)
}

/// The Enhanced key for a file. Audio under 1.8 seconds leaves fewer than
/// eight frames after trimming, so the compatible estimate stands.
pub fn detect_file(path: &str, dec: &crate::audio::Decoded) -> Option<NnKey> {
    detect_with_pitch(path, dec, false)
}

pub fn detect_with_pitch(path: &str, dec: &crate::audio::Decoded, check: bool) -> Option<NnKey> {
    let n = net()?;
    let mono = enhanced_mono(path, dec);
    if check {
        return pitch::detect(n, mono);
    }
    let (spec, frames) = front::spectrogram(mono)?;
    n.probabilities(&spec, frames).map(|p| pick(&p))
}

#[cfg(test)]
#[path = "key_nn_tests.rs"]
mod tests;
