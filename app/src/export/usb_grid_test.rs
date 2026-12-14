//! From an analysed grid through a library save and reload and a Device Library export.
//! Only the generated WAV is copied. The oracle tracks are decoded read-only.

use super::{anlz, usb::*};
use crate::analysis::rb_hp;
use crate::model::{BeatGrid, Waveform};
use std::sync::atomic::AtomicBool;

type Entry = (u16, u16, u32);

struct Written {
    entries: Vec<Entry>,
    fractions: Vec<u16>,
    anchors_match: bool,
}

fn export_grid(grid: &BeatGrid, sr: u32, frames: usize) -> Written {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("Tempo.wav");
    let root = dir.path().join("device");
    std::fs::create_dir(&root).unwrap();
    crate::demo::write_wav(&path, sr, &vec![0.0; frames * 2]).unwrap();
    let mut track = crate::importer::read_track(&path);
    track.bpm = grid.first_bpm();
    let library = dir.path().join("library.db");
    let db = crate::db::Db::open(&library).unwrap();
    track.id = db.insert_track(&track).unwrap();
    db.save_grid(track.id, grid).unwrap();
    drop(db);
    let db = crate::db::Db::open(&library).unwrap();
    let saved = db.grid(track.id).unwrap();
    let anchors_match = grid.anchors_key() == saved.anchors_key();
    assert_eq!(grid.bar_origin, saved.bar_origin);
    let id = track.id;
    let item = ExportTrack {
        track,
        grid: Some(saved),
        wave: Some(Waveform::default()),
        cues: vec![],
        tags: vec![],
        rb_anlz: None,
        grid_same: false,
        vocal: None,
        phrases: None,
    };
    let req = ExportRequest {
        root: root.clone(),
        nodes: vec![ExportNode {
            name: "Tempo".into(),
            tracks: vec![id],
            ..Default::default()
        }],
        tracks: [(id, item)].into(),
        ..Default::default()
    };
    run_export(req, &|_| {}, &AtomicBool::new(false)).unwrap();
    let lib = read_device(&root).unwrap();
    assert_eq!(lib.tracks.len(), 1);
    let (&dev_id, t) = lib.tracks.iter().next().unwrap();
    let dat = root.join(t.analyze_path.trim_start_matches('/'));
    let entries = anlz::pqtz_entries(&anlz::read_sections(&dat)["PQTZ"]);
    let ext = anlz::read_sections(&dat.with_extension("EXT"));
    let fractions = ext
        .get("PQT2")
        .map(|sec| anlz::pqt2_fractions(sec))
        .unwrap_or_default();
    assert_eq!(entries.len(), fractions.len());
    let imported = super::device_import::import_track(
        &root,
        &lib,
        dev_id,
        &dir.path().join("music"),
        &dir.path().join("data"),
        &dir.path().join("artwork"),
    )
    .unwrap();
    if entries.is_empty() {
        assert!(imported.grid.is_none());
    } else {
        let read = imported.grid.unwrap();
        assert_eq!(grid.bar_origin, read.bar_origin);
        let offset = u32::from_be_bytes(ext["PQT2"][48..52].try_into().unwrap());
        assert_eq!(offset as usize, grid.bar_origin.map_or(0, |i| i + 1));
        let beats = read.beats(frames as f64 / f64::from(sr) + 3.0);
        assert_eq!(
            beats.len(),
            entries.len(),
            "device import changed the beat count"
        );
        for (i, (b, &(num, tempo, ms))) in beats.iter().zip(&entries).enumerate() {
            assert_eq!(
                (u16::from(b.beat), (b.bpm * 100.0).round() as u16),
                (num, tempo)
            );
            assert_eq!(
                (b.time * 1e6).round() as u64,
                u64::from(ms) * 1000 + u64::from(fractions[i]),
                "device beat {i}"
            );
        }
        let copied =
            crate::rbimport::read_pqtz_grid(&imported.anlz_base.unwrap().with_extension("DAT"))
                .unwrap();
        assert!(crate::app::grids_match(&copied, &read));
    }
    Written {
        entries,
        fractions,
        anchors_match,
    }
}

#[test]
#[ignore = "requires PREPDECK_ANLZ_PAIRS"]
fn import_complete_reference_grids() {
    let paths: Vec<_> = super::fixtures::pairs()
        .lines()
        .filter_map(|l| l.split_once('\t'))
        .map(|(_, base)| std::path::Path::new(base).with_extension("DAT"))
        .collect();
    assert!(!paths.is_empty());
    let mut times = vec![];
    let mut grids = vec![];
    for _ in 0..11 {
        grids.clear();
        let start = std::time::Instant::now();
        for p in &paths {
            grids.push(crate::rbimport::read_pqtz_grid(p).expect("read grid"));
        }
        times.push(start.elapsed().as_micros());
    }
    times.sort_unstable();
    let (mut matched, mut total, mut parts, mut bytes) = (0, 0, 0, 0);
    for (path, grid) in paths.iter().zip(&grids) {
        let encoded = crate::db::grid::encode(grid).unwrap();
        bytes += encoded.len();
        let stored = crate::db::grid::decode(&encoded).unwrap();
        assert!(crate::app::grids_match(&stored, grid));
        let entries = anlz::pqtz_entries(&anlz::read_sections(path)["PQTZ"]);
        let ext = anlz::read_sections(&path.with_extension("EXT"));
        let fractions = ext
            .get("PQT2")
            .map(|s| anlz::pqt2_fractions(s))
            .unwrap_or_default();
        parts += fractions.len();
        total += entries.len();
        let beats = stored.beats(f64::from(entries.last().unwrap().2) / 1000.0 + 0.002);
        if beats.len() == entries.len()
            && beats
                .iter()
                .zip(&entries)
                .enumerate()
                .all(|(i, (b, &(num, tempo, ms)))| {
                    u16::from(b.beat) == num
                        && (b.bpm * 100.0).round() as u16 == tempo
                        && (b.time * 1e6).round() as u64
                            == u64::from(ms) * 1000
                                + u64::from(fractions.get(i).copied().unwrap_or(0))
                })
        {
            matched += 1;
        }
    }
    eprintln!(
        "read {} DAT grids in {} us median, {} JSON bytes, {} beats, {} fractions, {} grids exact",
        paths.len(),
        times[5],
        bytes,
        total,
        parts,
        matched
    );
    assert_eq!(matched, paths.len());
}

fn expected(list: &[(i64, i32, i32)], sr: u32) -> (Vec<Entry>, Vec<u16>) {
    list.iter()
        .map(|&(pos, beat, bpm)| {
            let us = pos.max(0) * 1_000_000 / i64::from(sr);
            (
                (beat.clamp(1, 4) as u16, bpm as u16, (us / 1000) as u32),
                (us % 1000) as u16,
            )
        })
        .unzip()
}

#[test]
fn tempo_change_keeps_list_length_and_microseconds_on_device() {
    let sr = 44_100;
    let list = [
        (123, 1, 12997),
        (20481, 2, 12997),
        (40840, 3, 12997),
        (61198, 4, 12831),
        (81820, 1, 12831),
    ];
    let grid = rb_hp::grid_from_list(&list, sr);
    let written = export_grid(&grid, sr, 115_000);
    let want = expected(&list.map(|(pos, b, t)| (i64::from(pos), b, t)), sr);
    assert_eq!(written.entries, want.0);
    assert_eq!(written.fractions, want.1);
    assert!(written.anchors_match);
}

#[test]
fn library_roundtrip_keeps_an_uneven_grid_until_edited() {
    let sr = 44_100;
    let list: Vec<_> = (0..84)
        .map(|n| {
            (
                441 + n * 22050 + if n >= 20 { 15800 } else { 0 },
                1 + n % 4,
                12000 + n % 7,
            )
        })
        .collect();
    let grid = rb_hp::grid_from_list(&list, sr);
    assert!(!grid.listed.is_empty());
    let written = export_grid(&grid, sr, 43 * sr as usize);
    assert!(
        written.anchors_match,
        "the stored anchor fingerprint changed on reload"
    );
    let want = expected(
        &list
            .iter()
            .map(|&(pos, b, t)| (i64::from(pos), b, t))
            .collect::<Vec<_>>(),
        sr,
    );
    assert_eq!(written.entries, want.0);
    assert_eq!(written.fractions, want.1);
    let anchors_only = BeatGrid {
        anchors: grid.anchors.clone(),
        ..Default::default()
    };
    assert!(!crate::app::grids_match(&anchors_only, &grid));
    assert!(crate::app::grids_match(&grid, &grid));
    // An offset of one sample has no exact decimal representation. Losing
    // one bit on JSON read would invalidate the stored list.
    let shifted = crate::analysis::shift_grid(&grid, 1.0 / f64::from(sr));
    let moved = export_grid(&shifted, sr, 43 * sr as usize);
    assert!(moved.anchors_match, "shifted anchors changed on reload");
    assert_eq!(moved.entries.len(), written.entries.len());
    for (i, (new, old)) in moved.entries.iter().zip(&written.entries).enumerate() {
        let before = old.2 * 1000 + u32::from(written.fractions[i]);
        let after = new.2 * 1000 + u32::from(moved.fractions[i]);
        assert_eq!(after, before + 23);
        assert_eq!((new.0, new.1), (old.0, old.1));
    }
    let mut edited = grid;
    edited.anchors[0].time += 0.010;
    let after = export_grid(&edited, sr, 43 * sr as usize);
    assert_eq!(after.entries[0].2, written.entries[0].2 + 10);
}

/// PREPDECK_HP_ORACLE points to the saved tempo-change cases. Fail on a missing
/// input, an extra trailing beat or a sub-millisecond difference.
#[test]
#[ignore]
fn tempo_usb_against_oracle() {
    let all = rb_hp::tempo::oracle_tests::hendou_dumps();
    assert!(
        !all.is_empty(),
        "set PREPDECK_HP_ORACLE to the tempo corpus"
    );
    let (mut counts, mut grids, mut fractions, mut anchors, mut beats) = (0, 0, 0, 0, 0);
    for (name, d) in &all {
        let dec = rb_hp::tempo::corpus::case_pcm(&d.path)
            .unwrap_or_else(|| panic!("missing audio for {name}"));
        let mode = name.rsplit_once(".m").unwrap().1.parse().unwrap();
        let grid = match rb_hp::analyze(&dec, mode, (120.0, 0.0, 1)) {
            Ok(hp) => hp.grid,
            Err(rb_hp::NO_LEGACY_BEATS) if d.f.is_empty() => BeatGrid::default(),
            Err(e) => panic!("{name}: {e}"),
        };
        let (want, parts) = expected(&d.f, d.sr);
        let written = export_grid(&grid, dec.sr, dec.raw_frames.max(dec.frames()));
        beats += want.len();
        counts += usize::from(written.entries.len() == want.len());
        grids += usize::from(written.entries == want);
        fractions += usize::from(written.fractions == parts);
        anchors += usize::from(written.anchors_match);
        if written.entries != want || written.fractions != parts || !written.anchors_match {
            let first = written.entries.iter().zip(&want).position(|(a, b)| a != b);
            let frac = written
                .fractions
                .iter()
                .zip(&parts)
                .position(|(a, b)| a != b);
            eprintln!(
                "{name}: {} vs {} beats, PQTZ {first:?}, PQT2 {frac:?}, listed {}, anchors {}",
                written.entries.len(),
                want.len(),
                grid.listed.len(),
                written.anchors_match
            );
        }
    }
    let n = all.len();
    eprintln!("USB tempo: {n} cases, {beats} beats, exact counts {counts}, PQTZ {grids}, PQT2 fractions {fractions}, stable anchors {anchors}");
    assert_eq!((counts, grids, fractions, anchors), (n, n, n, n));
}

#[test]
fn bar_origin_survives_the_library_and_device_without_moving_beats() {
    let list: Vec<_> = (0..16)
        .map(|i| ((10523 + i * 500000) as f64 / 1e6, 120., (i % 4 + 1) as u8))
        .collect();
    let mut g = BeatGrid::from_timed_beats(list);
    let plain = g.clone();
    g.bar_origin = Some(8);
    assert!(!crate::app::grids_match(&g, &plain));
    let beats = g.beats(8.);
    let label = |i: usize| crate::player_ext::bars_from(&beats, beats[i].time, 8);
    assert_eq!(label(0), "-2.1Bars");
    assert_eq!(label(7), "-1.4Bars");
    assert_eq!(label(8), "1.1Bars");
    assert_eq!(label(12), "2.1Bars");
    let read = export_grid(&g, 44100, 44100 * 8);
    assert_eq!(read.entries.len(), 16);
    assert_eq!(read.fractions, vec![523; 16]);
    assert_eq!(read.entries[8], (1, 12000, 4010));
}

#[test]
fn sampler_end_marker_within_the_last_millisecond_survives_export() {
    let g = BeatGrid::from_timed_beats(vec![
        (0., 120., 1),
        (0.5, 120., 2),
        (1., 120., 3),
        (1.5, 120., 4),
        (2., 120., 1),
    ]);
    // A supplied grid can have its final entry rounded up from the last
    // partial millisecond. Don't extend a grid synthesised from anchors.
    let out = export_grid(&g, 44_100, 88_168);
    assert_eq!(out.entries.last(), Some(&(1, 12000, 2000)));
    let truncated = export_grid(&g, 44_100, 88_000);
    assert_eq!(truncated.entries.last(), Some(&(4, 12000, 1500)));
}

#[test]
#[ignore = "requires the installed Groove Circuit pack"]
fn factory_grid_endpoints_through_usb() {
    use std::path::Path;
    let dir = tempfile::tempdir().unwrap();
    let pack =
        crate::sampler_lib::archive::factory(Path::new(crate::groove::FACTORY_PACK), dir.path())
            .unwrap();
    assert_eq!(pack.tracks.len(), 8);
    let mut beats = 0;
    for t in pack.tracks {
        let audio =
            crate::audio::decode_file(&dir.path().join(&t.location).to_string_lossy()).unwrap();
        let g = crate::db::grid::decode(&pack.grids[&t.id]).unwrap();
        let out = export_grid(&g, audio.sr, audio.frames());
        let expected: Vec<Entry> = g
            .current_list()
            .unwrap()
            .iter()
            .map(|&(time, bpm, number)| {
                (
                    u16::from(number),
                    (bpm * 100.).round() as u16,
                    anlz::ms(time),
                )
            })
            .collect();
        assert_eq!(out.entries, expected, "sample {}", t.id);
        beats += expected.len();
    }
    eprintln!("8 factory samples with {beats} beats exported and read back");
    assert_eq!(beats, 148);
}
