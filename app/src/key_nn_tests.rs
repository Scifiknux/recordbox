//! Tests of the Enhanced key detector. The ignored ones need the released checkpoint and, for
//! the equality check, the released Python code; each says what it reads.

use super::*;
use std::io::{BufRead, BufReader};

/// A network with fixed pseudo-random weights (no checkpoint needed).
fn toy_net() -> Net {
    let mut seed = 12345u64;
    let mut rnd = move || {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((seed >> 33) as f64 / (1u64 << 31) as f64 - 0.5) as f32
    };
    let nf = 4;
    let shapes = [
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
    let convs = shapes
        .iter()
        .map(|&(cin, cout, k)| {
            let n = cin * k * k;
            let s = 1.5 / (n as f32).sqrt();
            Conv {
                cin,
                cout,
                k,
                w: (0..cout * n).map(|_| rnd() * s).collect(),
                b: (0..cout).map(|_| rnd() * 0.1).collect(),
            }
        })
        .collect();
    Net { convs }
}

#[test]
fn chunks_give_the_whole_track_result() {
    let net = toy_net();
    for frames in [9usize, 100, 2047, 2048, 2049, 2112, 5001] {
        let spec: Vec<f32> = (0..front::N_BINS * frames)
            .map(|i| ((i * 7919 % 1000) as f32 / 1000.0).sin().abs())
            .collect();
        let chunked = net.logits(&spec, frames).unwrap();
        let (out, h, w) = net.forward(spec.clone(), front::N_BINS, frames);
        let mut whole = [0f64; N_KEYS];
        for c in 0..N_KEYS {
            whole[c] = out[c * h * w..(c + 1) * h * w].iter().map(|v| *v as f64).sum::<f64>() / (h * w) as f64;
        }
        let d = chunked.iter().zip(&whole).map(|(a, b)| (a - b).abs()).fold(0.0, f64::max);
        assert!(d < 1e-5, "{frames} frames: chunked and whole differ by {d}");
    }
    assert!(
        net.logits(&vec![0.0; front::N_BINS * 7], 7).is_none(),
        "under 8 frames there is no output"
    );
}

#[test]
fn short_sampler_loops_keep_the_compatible_result() {
    let net = toy_net();
    for (n, enough) in [(77_851, false), (79_379, false), (79_380, true)] {
        let (spec, frames) = front::spectrogram(&vec![0.0; n]).unwrap();
        let nn = net.logits(&spec, frames).map(|l| pick(&softmax(&l)));
        assert_eq!(nn.is_some(), enough, "{n} frames of audio");
        if !enough {
            assert_eq!(crate::key_nn_app::chosen_key(&crate::key_nn_app::KeyNnPrefs { mode: 1 }, 4, nn), 4);
        }
    }
}

#[test]
fn softmax_and_pick() {
    let mut l = [0f64; N_KEYS];
    l[7] = 3.0;
    let p = softmax(&l);
    assert!((p.iter().sum::<f64>() - 1.0).abs() < 1e-12);
    let k = pick(&p);
    assert_eq!(k.key, 7);
    assert!(k.conf > 0.4 && k.conf < 1.0);
}

/// The checkpoint for the ignored tests: PREPDECK_KEYNN_MODEL, else the models folder. A
/// `.pt` file must be the pinned release; a `.safetensors` file is an ensemble of recordbox's.
fn test_net() -> Ensemble {
    let p = std::env::var("PREPDECK_KEYNN_MODEL").map(PathBuf::from).unwrap_or_else(|_| model_path());
    if p.extension().and_then(|e| e.to_str()) != Some("safetensors") {
        assert_eq!(sha_hex(&p).unwrap(), MODEL.sha256, "{} is not the pinned checkpoint", p.display());
    }
    Ensemble::load(&p).expect("checkpoint")
}

fn read_list() -> Vec<(String, String)> {
    let f = std::env::var("PREPDECK_KEYNN_LIST").expect("PREPDECK_KEYNN_LIST=<file: id TAB audio path per line>");
    std::fs::read_to_string(f)
        .unwrap()
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| {
            let mut it = l.splitn(2, '\t');
            let a = it.next().unwrap().to_string();
            match it.next() {
                Some(p) => (a, p.to_string()),
                None => (std::path::Path::new(&a).file_stem().unwrap().to_string_lossy().to_string(), a),
            }
        })
        .collect()
}

fn argmax(p: &[f64]) -> usize {
    (0..p.len()).max_by(|a, b| p[*a].partial_cmp(&p[*b]).unwrap()).unwrap()
}

/// Rust inference against the released Python code (MusicalKeyCNN at 61d8fc1, librosa,
/// torchaudio, torch) on the same files.
///
/// For every file of PREPDECK_KEYNN_LIST the app's decoder decodes it; that PCM is written to
/// PREPDECK_KEYNN_WORK (one file at a time, deleted after use) and given to the Python
/// reference, so both run the model on identical samples. The reference also decodes the file
/// the released way (torchaudio.load), which separates decoding from the model.
///
/// PREPDECK_KEYNN_PY=<python> PREPDECK_KEYNN_REF=<mkc_ref.py> PREPDECK_KEYNN_REPO=<MusicalKeyCNN
/// checkout> PREPDECK_KEYNN_MODEL=<keynet.pt> PREPDECK_KEYNN_OUT=<per-file tsv>
#[test]
#[ignore]
fn key_nn_equality() {
    let net = test_net();
    let list = read_list();
    let work = PathBuf::from(std::env::var("PREPDECK_KEYNN_WORK").expect("PREPDECK_KEYNN_WORK"));
    std::fs::create_dir_all(&work).unwrap();
    let py = std::env::var("PREPDECK_KEYNN_PY").expect("PREPDECK_KEYNN_PY");
    let script = std::env::var("PREPDECK_KEYNN_REF").expect("PREPDECK_KEYNN_REF");
    let repo = std::env::var("PREPDECK_KEYNN_REPO").expect("PREPDECK_KEYNN_REPO");
    let mut child = std::process::Command::new(py)
        .arg("-I")
        .arg(script)
        .arg(repo)
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .spawn()
        .expect("python");
    let mut to_py = child.stdin.take().unwrap();
    let mut from_py = BufReader::new(child.stdout.take().unwrap());
    let mut line = String::new();
    from_py.read_line(&mut line).unwrap();
    assert_eq!(line.trim(), "ready", "the reference did not start");
    let mut out = std::fs::File::create(std::env::var("PREPDECK_KEYNN_OUT").expect("PREPDECK_KEYNN_OUT")).unwrap();
    writeln!(
        out,
        "id\tsr\tframes_rust\tframes_py\tkey_rust\tkey_py_pcm\tkey_py_file\tmaxdiff_pcm\tmaxdiff_file\tp_rust\tp_py_pcm\tp_py_file"
    )
    .unwrap();
    let (mut n, mut same_pcm, mut same_file, mut n_file) = (0, 0, 0, 0);
    let (mut n_aligned, mut n_redecoded) = (0, 0);
    let (mut worst_pcm, mut worst_file) = ((0f64, String::new()), (0f64, String::new()));
    for (id, path) in &list {
        assert!(
            !id.is_empty() && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-'),
            "invalid id"
        );
        // The decode the Enhanced analysis uses (`detect_file`), or with
        // PREPDECK_KEYNN_DECODE=analysis the rekordbox-compatible analysis decode.
        let analysis_decode = std::env::var("PREPDECK_KEYNN_DECODE").map(|v| v == "analysis").unwrap_or(false);
        let Ok(d) = crate::audio::decode_file(path) else {
            eprintln!("{id}: the app could not decode {path}");
            continue;
        };
        let (samples, ch, sr) = if analysis_decode {
            (d.samples, 2, d.sr)
        } else {
            if path.to_ascii_lowercase().ends_with(".mp3") {
                if aligned_mono(path, &d).is_some() {
                    n_aligned += 1;
                } else {
                    n_redecoded += 1;
                }
            }
            (enhanced_mono(path, &d), 1, front::SR)
        };
        let pcm = work.join(format!("{id}.f32"));
        {
            let mut f = std::io::BufWriter::new(std::fs::File::create(&pcm).unwrap());
            for v in &samples {
                f.write_all(&v.to_le_bytes()).unwrap();
            }
        }
        let mono = front::mono_44k(&samples, ch, sr);
        let Some((spec, frames)) = front::spectrogram(&mono) else {
            let _ = std::fs::remove_file(&pcm);
            continue;
        };
        if let Ok(dir) = std::env::var("PREPDECK_KEYNN_DUMP") {
            let mut f = std::fs::File::create(PathBuf::from(dir).join(format!("{id}.rust.f32"))).unwrap();
            for v in &spec {
                f.write_all(&v.to_le_bytes()).unwrap();
            }
        }
        let Some(pr) = net.probabilities(&spec, frames) else {
            eprintln!("{id}: too short for the network ({frames} frames, at least 8 needed); skipped");
            let _ = std::fs::remove_file(&pcm);
            continue;
        };
        writeln!(to_py, "{id}\t{}\t{sr}\t{ch}\t{path}", pcm.display()).unwrap();
        to_py.flush().unwrap();
        line.clear();
        from_py.read_line(&mut line).unwrap();
        if std::env::var("PREPDECK_KEYNN_KEEP").is_err() {
            let _ = std::fs::remove_file(&pcm);
        }
        let f: Vec<&str> = line.trim_end_matches('\n').split('\t').collect();
        assert_eq!(f[0], id);
        let parse = |s: &str| -> Option<Vec<f64>> { (!s.is_empty()).then(|| s.split(',').map(|v| v.parse().unwrap()).collect()) };
        let (pp, pf) = (parse(f[2]), parse(f.get(4).copied().unwrap_or("")));
        let Some(pp) = pp else {
            eprintln!("{id}: the reference failed on the PCM");
            continue;
        };
        n += 1;
        let dp = pr.iter().zip(&pp).map(|(a, b)| (a - b).abs()).fold(0.0, f64::max);
        if argmax(&pr) == argmax(&pp) {
            same_pcm += 1;
        }
        if dp > worst_pcm.0 {
            worst_pcm = (dp, id.clone());
        }
        let (kf, dfile) = match &pf {
            Some(pf) => {
                n_file += 1;
                if argmax(&pr) == argmax(pf) {
                    same_file += 1;
                }
                let d = pr.iter().zip(pf).map(|(a, b)| (a - b).abs()).fold(0.0, f64::max);
                if d > worst_file.0 {
                    worst_file = (d, id.clone());
                }
                (argmax(pf) as i64, d)
            }
            None => (-1, f64::NAN),
        };
        let js = |p: &[f64]| p.iter().map(|v| format!("{v:.7}")).collect::<Vec<_>>().join(",");
        writeln!(
            out,
            "{id}\t{sr}\t{frames}\t{}\t{}\t{}\t{kf}\t{dp:.3e}\t{dfile:.3e}\t{}\t{}\t{}",
            f[1],
            argmax(&pr),
            argmax(&pp),
            js(&pr),
            js(&pp),
            pf.as_deref().map(js).unwrap_or_default()
        )
        .unwrap();
        out.flush().unwrap();
    }
    drop(to_py);
    let _ = child.wait();
    println!(
        "same PCM: {n} files, same key on {same_pcm}, largest probability difference {:.3e} ({})",
        worst_pcm.0, worst_pcm.1
    );
    println!(
        "{} decode vs the released decode (torchaudio.load):",
        if std::env::var("PREPDECK_KEYNN_DECODE").map(|v| v == "analysis").unwrap_or(false) {
            "analysis"
        } else {
            "Enhanced"
        }
    );
    println!(
        "   {n_file} files, same key on {same_file}, largest probability difference {:.3e} ({})",
        worst_file.0, worst_file.1
    );
    println!("   MP3s: {n_aligned} from the analysis decode moved onto the reference timeline, {n_redecoded} decoded again");
    assert!(!list.is_empty(), "empty equality corpus");
    assert_eq!(n, list.len(), "the reference did not analyse every PCM input");
    assert_eq!(n_file, n, "the reference did not decode every audio file");
    assert_eq!(same_pcm, n, "the key differs on {} files with identical PCM", n - same_pcm);
    assert_eq!(same_file, n, "the key differs on {} files with independent decodes", n - same_file);
}

// ------------------------------------------------------------------------------------------
// The app's own analysis path, speed, throughput and stability (ignored; need the checkpoint in
// the models folder of PREPDECK_DATA).
// ------------------------------------------------------------------------------------------

use crate::analysis::process_usage as usage;

fn workers() -> usize {
    std::env::var("PREPDECK_KEYNN_WORKERS")
        .ok()
        .and_then(|v| v.parse().ok())
        .filter(|&n| n > 0)
        .unwrap_or(4)
}

fn enhanced_settings() -> crate::analysis::AnalysisSettings {
    crate::analysis::AnalysisSettings {
        key_nn: true,
        vocal: false,
        ..Default::default()
    }
}

/// The app's analysis (`analysis::analyze_file`, Enhanced on) over PREPDECK_KEYNN_LIST:
/// writes id, rekordbox-compatible key, Enhanced key, confidence (keys as Camelot codes) to
/// PREPDECK_KEYNN_OUT, PREPDECK_KEYNN_WORKERS at a time (default 4).
#[test]
#[ignore]
fn key_nn_analyse_list() {
    assert!(model_ready(), "no {} in {}", MODEL.file, crate::stems::models_dir().display());
    let list = read_list();
    let next = std::sync::atomic::AtomicUsize::new(0);
    let rows = std::sync::Mutex::new(vec![]);
    let s = enhanced_settings();
    std::thread::scope(|sc| {
        for _ in 0..workers() {
            sc.spawn(|| loop {
                let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                let Some((id, path)) = list.get(i) else { break };
                let t = std::time::Instant::now();
                match crate::analysis::analyze_file(path, &s) {
                    Ok(r) => {
                        let (k, c) = r.key_nn.map(|n| (crate::model::key_alnum(n.key), n.conf)).unwrap_or_default();
                        rows.lock().unwrap().push((
                            i,
                            format!("{id}\t{}\t{k}\t{c:.4}\t{:.2}", crate::model::key_alnum(r.key), t.elapsed().as_secs_f64()),
                        ));
                    }
                    Err(e) => rows
                        .lock()
                        .unwrap()
                        .push((i, format!("{id}\t\t\t\t{:.2}\terror: {e}", t.elapsed().as_secs_f64()))),
                }
            });
        }
    });
    let mut rows = rows.into_inner().unwrap();
    rows.sort();
    let mut text = String::from("id\trb_key\tnn_key\tnn_conf\tsecs\n");
    for (_, r) in &rows {
        text.push_str(r);
        text.push('\n');
    }
    std::fs::write(std::env::var("PREPDECK_KEYNN_OUT").expect("PREPDECK_KEYNN_OUT"), text).unwrap();
    let missing = rows
        .iter()
        .filter(|(_, r)| r.split('\t').nth(2).map(|k| k.is_empty()).unwrap_or(true))
        .count();
    println!("analysed {} files, {} without an Enhanced key", rows.len(), missing);
}

/// Cost of the added step (`key_nn::detect_file` after the analysis decode), one track at a
/// time over PREPDECK_KEYNN_LIST: wall and process CPU time, split into the MP3 re-decode, the
/// front end and the network; and the rekordbox-compatible analysis of the same decode for
/// scale. Peak memory: the largest growth of the peak resident size during the step.
#[test]
#[ignore]
fn key_nn_speed() {
    let net = net().expect("model in the models folder");
    let list = read_list();
    let (mut n, mut wall, mut cpu, mut t_dec, mut t_front, mut t_net, mut t_rb, mut cpu_rb, mut audio_s) =
        (0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    let mut worst = (0.0f64, String::new());
    let mut grow = 0i64;
    for (id, path) in &list {
        let d = crate::audio::decode_file(path).expect("speed test could not decode input");
        // The rekordbox-compatible analysis as the app runs it (no vocal detection).
        let (c0, _) = usage();
        let w0 = std::time::Instant::now();
        let _ = crate::analysis::analyze_decoded(
            &d,
            &crate::analysis::AnalysisSettings {
                vocal: false,
                ..Default::default()
            },
        );
        t_rb += w0.elapsed().as_secs_f64();
        cpu_rb += usage().0 - c0;
        let (c0, m0) = usage();
        let w0 = std::time::Instant::now();
        let mono = enhanced_mono(path, &d);
        let w1 = std::time::Instant::now();
        let spec = front::spectrogram(&mono);
        drop(mono);
        let w2 = std::time::Instant::now();
        let k = spec.and_then(|(s, f)| net.probabilities(&s, f)).map(|p| pick(&p));
        let w3 = std::time::Instant::now();
        let (c1, m1) = usage();
        assert!(k.is_some(), "{id}: no key");
        n += 1;
        let w = (w3 - w0).as_secs_f64();
        wall += w;
        cpu += c1 - c0;
        t_dec += (w1 - w0).as_secs_f64();
        t_front += (w2 - w1).as_secs_f64();
        t_net += (w3 - w2).as_secs_f64();
        audio_s += d.duration();
        grow = grow.max(m1 - m0);
        if w > worst.0 {
            worst = (w, format!("{id}, {:.0} s of audio", d.duration()));
        }
    }
    let nf = n as f64;
    println!("{n} tracks, {:.0} s of audio on average", audio_s / nf);
    println!(
        "Enhanced step per track: wall {:.3} s (MP3 timeline / mono {:.3}, spectrogram {:.3}, network {:.3}), CPU {:.3} s; slowest {:.3} s ({})",
        wall / nf,
        t_dec / nf,
        t_front / nf,
        t_net / nf,
        cpu / nf,
        worst.0,
        worst.1
    );
    println!(
        "rekordbox-compatible analysis of the same decode (no vocal): wall {:.3} s, CPU {:.3} s per track",
        t_rb / nf,
        cpu_rb / nf
    );
    println!("largest growth of the peak resident size during the step: {:.1} MB", grow as f64 / 1e6);
}

/// Throughput of the analysis queue: PREPDECK_KEYNN_WORKERS workers (default 4) analyse
/// PREPDECK_KEYNN_LIST with the app's default settings (vocal detection on), Enhanced off and
/// on, alternating (off, on, off, on).
#[test]
#[ignore]
fn key_nn_throughput() {
    assert!(model_ready());
    let list = read_list();
    let run = |nn: bool| -> f64 {
        let s = crate::analysis::AnalysisSettings {
            key_nn: nn,
            ..Default::default()
        };
        let next = std::sync::atomic::AtomicUsize::new(0);
        let t = std::time::Instant::now();
        std::thread::scope(|sc| {
            for _ in 0..workers() {
                sc.spawn(|| loop {
                    let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    let Some((_, p)) = list.get(i) else { break };
                    let r = crate::analysis::analyze_file(p, &s).expect("analysis failed");
                    assert_eq!(r.key_nn.is_some(), nn, "unexpected state on track {i}");
                });
            }
        });
        t.elapsed().as_secs_f64()
    };
    let mut off = vec![];
    let mut on = vec![];
    for _ in 0..2 {
        off.push(run(false));
        on.push(run(true));
    }
    println!(
        "{} files, {} workers: Enhanced off {:.1} s / {:.1} s, on {:.1} s / {:.1} s; on/off = {:.3}",
        list.len(),
        workers(),
        off[0],
        off[1],
        on[0],
        on[1],
        (on[0] + on[1]) / (off[0] + off[1])
    );
}

/// Stability over PREPDECK_KEYNN_LIST: the Enhanced key of the whole track against the same
/// audio started 10 ms, 117 ms later or 200 ms earlier (silence in front), and against
/// excerpts (the first, middle and last two minutes, each half); and, on the same tracks, the
/// rekordbox-compatible detector with its beat grid shifted by 10 ms, 117 ms and -200 ms.
#[test]
#[ignore]
fn key_nn_stability() {
    let net = net().expect("model");
    let list = read_list();
    let names = [
        "shift +10 ms",
        "shift +117 ms",
        "shift -200 ms",
        "first 2 min",
        "middle 2 min",
        "last 2 min",
        "first half",
        "second half",
    ];
    let rb_names = ["rb grid +10 ms", "rb grid +117 ms", "rb grid -200 ms"];
    let next = std::sync::atomic::AtomicUsize::new(0);
    let rows = std::sync::Mutex::new(vec![]);
    std::thread::scope(|sc| {
        for _ in 0..workers() {
            sc.spawn(|| loop {
                let i = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                let Some((id, path)) = list.get(i) else { break };
                let Ok(d) = crate::audio::decode_file(path) else { continue };
                let mono = enhanced_mono(path, &d);
                let key = |x: &[f32]| -> i32 {
                    front::spectrogram(x)
                        .and_then(|(s, f)| net.probabilities(&s, f))
                        .map(|p| pick(&p).key)
                        .unwrap_or(-1)
                };
                let base = key(&mono);
                let sr = front::SR as usize;
                let n = mono.len();
                let two = 120 * sr;
                let mut pre = vec![0f32; sr / 5];
                pre.extend_from_slice(&mono);
                let mid = n.saturating_sub(two) / 2;
                let vars: Vec<i32> = vec![
                    key(&mono[441.min(n)..]),
                    key(&mono[(117 * sr / 1000).min(n)..]),
                    key(&pre),
                    key(&mono[..two.min(n)]),
                    key(&mono[mid..(mid + two).min(n)]),
                    key(&mono[n.saturating_sub(two)..]),
                    key(&mono[..n / 2]),
                    key(&mono[n / 2..]),
                ];
                drop(mono);
                // The rekordbox-compatible detector, its grid shifted (as checks/key-detector-trace.md).
                let m = d.mono();
                let (bpm, grid) = crate::analysis::tempo_and_grid_for(&d, &m, &crate::analysis::AnalysisSettings::default());
                let rb0 = crate::key::detect_key_stereo(&d.samples, d.sr, bpm, grid.as_ref());
                let rbv: Vec<i32> = [0.010, 0.117, -0.200]
                    .iter()
                    .map(|s| crate::key::detect_key_stereo(&d.samples, d.sr, bpm, grid.as_ref().map(|g| crate::analysis::shift_grid(g, *s)).as_ref()))
                    .collect();
                rows.lock().unwrap().push((id.clone(), base, vars, rb0, rbv, d.duration()));
            });
        }
    });
    let rows = rows.into_inner().unwrap();
    assert_eq!(rows.len(), list.len(), "not all stability inputs were measured");
    println!("{} tracks", rows.len());
    for (k, name) in names.iter().enumerate() {
        let eligible: Vec<_> = rows.iter().filter(|r| k < 3 || r.5 > 240.0).collect();
        let same = eligible.iter().filter(|r| r.2[k] == r.1).count();
        println!("Enhanced, {name}: same key on {same} of {}", eligible.len());
    }
    for (k, name) in rb_names.iter().enumerate() {
        let same = rows.iter().filter(|r| r.4[k] == r.3).count();
        println!("rekordbox-compatible, {name}: same key on {same} of {}", rows.len());
    }
    if let Ok(out) = std::env::var("PREPDECK_KEYNN_OUT") {
        let mut t = String::from("id\tduration\tnn\tnn_variants\trb\trb_variants\n");
        for r in &rows {
            t.push_str(&format!("{}\t{:.1}\t{}\t{:?}\t{}\t{:?}\n", r.0, r.5, r.1, r.2, r.3, r.4));
        }
        std::fs::write(out, t).unwrap();
    }
}

/// Where the analysis decode of an MP3 starts against the released decoder's timeline
/// (`decode_like_reference`): the lag between the two over PREPDECK_KEYNN_LIST, with the
/// file's rekordbox lead frames, Info/LAME tags and LAME encoder delay.
#[test]
#[ignore]
fn key_nn_mp3_offsets() {
    for (id, path) in read_list() {
        if !path.to_ascii_lowercase().ends_with(".mp3") {
            continue;
        }
        let (Ok(d), Some((r, ch, _))) = (crate::audio::decode_file(&path), decode_like_reference(&path)) else {
            continue;
        };
        let a = d.mono();
        let b = front::mono_44k(&r, ch, d.sr);
        let mid = b.len() / 2;
        let w = 4096;
        let mut best = (f32::MAX, 0i64);
        for off in -6000i64..6000 {
            let s = mid as i64 + off;
            if s < 0 || s as usize + w > a.len() {
                continue;
            }
            let e = (0..w).map(|i| (a[s as usize + i] - b[mid + i]).abs()).fold(0f32, f32::max);
            if e < best.0 {
                best = (e, off);
            }
        }
        let head = std::fs::read(&path).map(|v| v[..v.len().min(200_000)].to_vec()).unwrap_or_default();
        let find = |p: &[u8]| head.windows(p.len()).position(|x| x == p);
        let lame = find(b"LAME").and_then(|i| head.get(i + 21..i + 24).map(|b| ((b[0] as u32) << 4) | (b[1] as u32 >> 4)));
        println!(
            "{id}\toffset {}\tmaxerr {:.2e}\tlead {}\tclass {:?}\tinfo {}\txing {}\tlame_delay {:?}\tlen app {} ref {}",
            best.1,
            best.0,
            crate::analysis::mp3_timebase::lead_frames(&path),
            crate::audio::mp3_timing_class(&path),
            find(b"Info").is_some(),
            find(b"Xing").is_some(),
            lame,
            a.len(),
            b.len()
        );
    }
}

#[test]
fn a_bad_download_leaves_the_previous_model_intact() {
    use std::sync::atomic::AtomicBool;
    let dir = tempfile::tempdir().unwrap();
    let dest = dir.path().join(MODEL.file);
    std::fs::write(&dest, b"previous").unwrap();
    for (size, cancelled) in [(10, false), (MODEL.size, false), (MODEL.size + 1, false), (MODEL.size, true)] {
        let cancel = AtomicBool::new(cancelled);
        let bytes = std::io::repeat(0).take(size);
        let res = install_checkpoint(&dest, bytes, &mut |n, total| assert!(n <= total), &cancel);
        assert!(res.is_err());
        assert_eq!(std::fs::read(&dest).unwrap(), b"previous");
        assert_eq!(dir.path().read_dir().unwrap().count(), 1);
    }
    std::fs::write(&dest, vec![0; MODEL.size as usize]).unwrap();
    assert!(!verified(&dest), "size alone must not pass verification");
}

#[test]
#[ignore]
fn pinned_checkpoint_installs_from_a_local_copy() {
    let source = std::env::var("PREPDECK_KEYNN_MODEL").expect("local copy of the published checkpoint");
    let dir = tempfile::tempdir().unwrap();
    let dest = dir.path().join(MODEL.file);
    let mut bytes = 0;
    install_checkpoint(
        &dest,
        std::fs::File::open(source).unwrap(),
        &mut |n, _| bytes = n,
        &std::sync::atomic::AtomicBool::new(false),
    )
    .unwrap();
    assert_eq!(bytes, MODEL.size);
    assert!(verified(&dest));
    Ensemble::load(&dest).expect("fresh checkpoint loads");
}
