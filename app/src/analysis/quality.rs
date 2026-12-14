//! Opt-in, local collection comparisons. A separate process builds an answer-free
//! file list from the snapshot. The analysis below never reads the saved keys,
//! beat grids, tags or cue points. No library changes or model downloads.
use super::*;
use crate::model::key_alnum;
use anyhow::{ensure, Context};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::{Path, PathBuf};

fn argument(name: &str) -> Result<PathBuf> {
    let path = PathBuf::from(std::env::var_os(name).with_context(|| format!("set {name}"))?);
    ensure!(path.is_absolute(), "use an absolute path for {name}");
    Ok(path)
}

fn output(path: &Path) -> Result<BufWriter<std::fs::File>> {
    let mut opts = std::fs::OpenOptions::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    Ok(BufWriter::new(
        opts.write(true).create_new(true).open(path)?,
    ))
}

fn beats(grid: Option<&BeatGrid>, duration: f64) -> Vec<(i64, i64, u8)> {
    let beat = |t: f64, b: f64, n| ((t * 1e6).round() as i64, (b * 100.).round() as i64, n);
    let Some(g) = grid else { return Vec::new() };
    if let Some(rows) = g.current_list() {
        return rows.iter().map(|&(t, b, n)| beat(t, b, n)).collect();
    }
    g.beats(duration)
        .iter()
        .map(|v| beat(v.time, v.bpm, v.beat))
        .collect()
}

/// Make a fresh snapshot using the normal importer. This is the only step that
/// sees the user's rekordbox collection. The output contains private file paths.
#[test]
#[ignore]
fn collection_reference() -> Result<()> {
    let out = argument("PREPDECK_QUALITY_SNAPSHOT")?;
    std::fs::create_dir(&out)?;
    let lib = crate::rbimport::load_installed(&out)?.context("rekordbox library unavailable")?;
    let mut sink = output(&out.join("collection.jsonl"))?;
    let mut n_grid = 0;
    for row in &lib.tracks {
        let t = &row.xt.track;
        let grid = beats(row.xt.grid.as_ref(), t.duration);
        n_grid += usize::from(!grid.is_empty());
        let cues: Vec<_> = row
            .xt
            .cues
            .iter()
            .map(|c| (c.start, c.end, c.slot))
            .collect();
        let data = json!({
            "id": row.rb_id, "path": t.path, "size": t.file_size, "duration": t.duration,
            "sr": t.sample_rate, "key": key_alnum(t.key), "key_text": t.key_text,
            "bpm": t.bpm, "grid": grid, "analysis": row.anlz_base, "cues": cues
        });
        serde_json::to_writer(&mut sink, &data)?;
        sink.write_all(b"\n")?;
    }
    sink.flush()?;
    println!(
        "{} local tracks, {n_grid} grids, {} non-local rows",
        lib.tracks.len(),
        lib.not_local
    );
    Ok(())
}

fn audio_id(d: &Decoded) -> String {
    // Distinguish sample rates and ignore tags, artwork, path and container.
    let mut hash = Sha256::new();
    hash.update(d.sr.to_le_bytes());
    let mut block = [0u8; 16384];
    for samples in d.samples.chunks(block.len() / 4) {
        for (out, s) in block.chunks_exact_mut(4).zip(samples) {
            out.copy_from_slice(&s.to_le_bytes());
        }
        hash.update(&block[..samples.len() * 4]);
    }
    format!("{:x}", hash.finalize())
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct Item {
    id: String,
    path: String,
}

fn prediction(item: &Item, settings: &AnalysisSettings, digest: bool) -> Result<Value> {
    let (d, mp3) = crate::audio::decode_for_analysis(&item.path)?;
    let mut result = analyze_pcm(&d, settings, mp3, None);
    if settings.key_nn {
        result.key_nn = crate::key_nn::detect_with_pitch(&item.path, &d, settings.key_pitch);
    }
    let notes = rb_hp::take_notes();
    let mut answer = json!({
        "id": item.id, "sr": d.sr, "frames": d.frames(), "duration": result.duration,
        "damaged": d.damaged, "truncated": d.truncated, "audio": digest.then(|| audio_id(&d)),
        "key": key_alnum(result.key), "enhanced": result.key_nn.map(|k| key_alnum(k.key)),
        "pitch": result.key_nn.and_then(|k| k.pitch.map(|(key, _)| key_alnum(key))),
        "pitch_strength": result.key_nn.and_then(|k| k.pitch.map(|(_, c)| c)),
        "confidence": result.key_nn.map(|k| k.conf), "bpm": result.bpm,
        "grid": beats(result.grid.as_ref(), result.duration), "notices": notes,
        "gain": result.gain_db, "peak": result.peak
    });
    // A high-rate file has two independent checks. Compare the original samples
    // and the signal sent to the analysers after the sample-rate conversion.
    if digest {
        if let Some(converted) = rb_reader::for_analysis(&d) {
            answer["analysis_sr"] = json!(converted.sr);
            answer["analysis_frames"] = json!(converted.frames());
            answer["analysis_audio"] = json!(audio_id(&converted));
        }
    }
    Ok(answer)
}

/// One process per worker. Flush each result so an interrupted comparison can
/// resume with the missing IDs. Each input line has only an opaque ID and path.
#[test]
#[ignore]
fn collection_predictions() -> Result<()> {
    let inputs = BufReader::new(std::fs::File::open(argument("PREPDECK_QUALITY_LIST")?)?);
    let settings = AnalysisSettings {
        key_nn: std::env::var("PREPDECK_QUALITY_NN").as_deref() == Ok("1"),
        key_pitch: std::env::var("PREPDECK_QUALITY_PITCH").as_deref() == Ok("1"),
        dynamic: rb_hp::current_mode() == rb_hp::MODE_DYNAMIC
            || std::env::var("PREPDECK_QUALITY_DYNAMIC").as_deref() == Ok("1"),
        vocal: false,
        ..Default::default()
    };
    let digest = std::env::var("PREPDECK_QUALITY_HASH").as_deref() == Ok("1");
    ensure!(
        !settings.key_nn || crate::key_nn::model_ready(),
        "no local Enhanced key model"
    );
    ensure!(
        rb_hp::current_mode() == 0 || rb_hp::available(),
        "no local beat model"
    );
    let mut sink = output(&argument("PREPDECK_QUALITY_OUT")?)?;
    let mut total = 0;
    for line in inputs.lines() {
        let item: Item = serde_json::from_str(&line?)?;
        let result = prediction(&item, &settings, digest)
            .unwrap_or_else(|e| json!({"id": item.id, "error": e.to_string()}));
        serde_json::to_writer(&mut sink, &result)?;
        sink.write_all(b"\n")?;
        sink.flush()?;
        total += 1;
    }
    println!(
        "{total} rows, beat mode {}, enhanced {}",
        rb_hp::current_mode(),
        settings.key_nn
    );
    Ok(())
}
