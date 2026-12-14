use super::*;
use crate::{export::anlz, model::Waveform};

fn decoded(samples: Vec<f32>, sr: u32) -> Decoded {
    Decoded {
        raw_frames: samples.len() / 2,
        sr,
        samples,
        damaged: 0,
        truncated: false,
    }
}
#[test]
fn columns_survive_the_cache() {
    let dec = decoded(
        (0..88412).map(|i| (i as f32 * 0.019).sin()).collect(),
        44100,
    );
    let mut waveform = crate::analysis::waveform(&dec.mono(), 44100.);
    assert_eq!(waveform.frames.len(), 151);
    let legacy = waveform.to_bytes();
    assert_eq!(Waveform::from_bytes(&legacy).frames, waveform.frames);
    assert!(Waveform::from_bytes(&legacy).measured.is_none());
    assert_eq!(Waveform::from_bytes(&[10, 20, 30, 40]).frames.len(), 1);
    waveform.measured = Some(Arc::new(measure(&dec, false, true).unwrap()));
    let saved = waveform.to_bytes();
    let restored = Waveform::from_bytes(&saved);
    assert_eq!(restored.measured, waveform.measured);
    assert_eq!(restored.frames, waveform.frames);
    for len in [5, 12, saved.len() - 1] {
        assert!(Waveform::from_bytes(&saved[..len]).measured.is_none());
    }
    let mut bad = saved;
    bad[5..9].fill(255);
    assert!(Waveform::from_bytes(&bad).frames.is_empty());
}

#[test]
#[ignore = "read-only comparison with independently analysed audio and ANLZ files"]
fn waveform_measurements() {
    let list = std::fs::read_to_string(std::env::var("PREPDECK_ANLZ_PAIRS").unwrap()).unwrap();
    let rows: Vec<_> = list.lines().enumerate().collect();
    let strict = std::env::var_os("PREPDECK_WAVE_STRICT").is_some();
    assert!(!rows.is_empty());
    // Recognise an installed sample pack by the exact bytes of its audio.
    // The ordinary path must never switch filters by name or duration.
    let mut supplied = Vec::new();
    if std::env::var_os("PREPDECK_WAVE_PACK").is_some() {
        let dir = tempfile::tempdir().unwrap();
        let pack = crate::sampler_lib::archive::factory(
            std::path::Path::new(crate::groove::FACTORY_PACK),
            dir.path(),
        )
        .unwrap();
        let db = crate::db::Db::open(&dir.path().join("samples.db")).unwrap();
        crate::sampler_lib::register_pack(&db.conn, dir.path(), &pack).unwrap();
        for sample in pack.tracks {
            let path = dir.path().join(sample.location);
            let id = crate::sampler_lib::pack_grid::insert_imported(
                &db,
                crate::importer::read_track(&path),
            )
            .unwrap();
            let grid =
                crate::sampler_lib::pack_grid::for_analysis(&db, id, &path.to_string_lossy())
                    .unwrap();
            supplied.push((std::fs::read(path).unwrap(), grid));
        }
    }
    let supplied = &supplied;
    std::thread::scope(|s| {
        for chunk in rows.chunks(rows.len().div_ceil(5)) {
            s.spawn(move || {
                for &(i, row) in chunk {
                    let (path, base) = row.split_once('\t').unwrap();
                    let length = std::fs::metadata(path).unwrap().len();
                    let grid = supplied
                        .iter()
                        .find(|(pcm, _)| {
                            pcm.len() as u64 == length && *pcm == std::fs::read(path).unwrap()
                        })
                        .map(|(_, g)| g);
                    let settings = crate::analysis::AnalysisSettings {
                        vocal: false,
                        do_key: false,
                        ..Default::default()
                    };
                    let result = crate::analysis::analyze_with_grid(path, &settings, grid).unwrap();
                    let wave = result.wave;
                    let sr = result.sample_rate;
                    let n = result.raw_samples;
                    assert!(wave.measured.is_some());
                    let restored = Waveform::from_bytes(&wave.to_bytes());
                    assert_eq!(restored.measured, wave.measured);
                    let files = anlz::build("/Contents/test", &[], &restored, &[], n, sr);
                    let mut compared = 0;
                    for (ext, generated) in
                        [("DAT", files.dat), ("EXT", files.ext), ("2EX", files.ex2)]
                    {
                        let reference =
                            anlz::read_sections(&std::path::PathBuf::from(format!("{base}.{ext}")));
                        for (k, a) in anlz::section_list(&generated)
                            .into_iter()
                            .filter(|(tag, _)| tag.starts_with("PW"))
                        {
                            compared += 1;
                            let b = &reference[&k];
                            let bad = a.iter().zip(b).filter(|(x, y)| x != y).count()
                                + a.len().abs_diff(b.len());
                            let first = a
                                .iter()
                                .zip(b)
                                .position(|(x, y)| x != y)
                                .unwrap_or(a.len().min(b.len()));
                            eprintln!(
                                "COMPARE {i} {sr} {n} {k} {} {} {bad} {first} {:?} {:?}",
                                a.len(),
                                b.len(),
                                a.get(first..first + 6),
                                b.get(first..first + 6)
                            );
                            if strict {
                                assert_eq!(bad, 0, "track {i}, {k} at {first}");
                            }
                        }
                    }
                    assert_eq!(compared, 8);
                }
            });
        }
    });
}

#[test]
#[ignore = "generated PCM and results from the private 7.2.19 comparison"]
fn wave_against_original() {
    use std::io::{BufReader, Read};
    let mut r = BufReader::new(
        std::fs::File::open(std::env::var("PREPDECK_WAVE_ORACLE").unwrap()).unwrap(),
    );
    let mut cases = 0;
    let mut values = 0usize;
    let mut detail_frames = 0;
    let mut header = [0; 12];
    while r.read(&mut header[..1]).unwrap() == 1 {
        r.read_exact(&mut header[1..]).unwrap();
        let [sr, n, mode] = header
            .as_chunks::<4>()
            .0
            .first_chunk::<3>()
            .unwrap()
            .map(u32::from_le_bytes);
        assert!(matches!(sr, 44100 | 48000) && mode <= 1 && (2..=sr * 600).contains(&n));
        let n = n as usize;
        let mut bytes = vec![0; n * 4];
        r.read_exact(&mut bytes).unwrap();
        let dec = decoded(
            bytes
                .as_chunks::<2>()
                .0
                .iter()
                .map(|&v| i16::from_le_bytes(v) as f32 / 32768.)
                .collect(),
            sr,
        );
        drop(bytes);
        let input = Pcm {
            stereo: &dec.samples,
            frames: n - 1,
        };
        let sr = sr as usize;
        let size = (n * 150).div_ceil(sr);
        let levels = peaks(input, sr, n);
        let mut check = |kind: &str, got: &[u8]| {
            let mut expected = vec![0; got.len()];
            r.read_exact(&mut expected).unwrap();
            if let Some(i) = expected.iter().zip(got).position(|(a, b)| a != b) {
                panic!("case {cases}, {sr} Hz, {n} samples, mode {mode}, {kind}[{i}]: got {}, expected {}",got[i],expected[i]);
            }
        };
        let bytes = |data: &[i16]| {
            data.iter()
                .flat_map(|x| x.to_le_bytes())
                .collect::<Vec<_>>()
        };
        check("three bands", &bytes(levels.bands.as_flattened()));
        check("overview filters", &bytes(levels.preview.as_flattened()));
        check("detail filters", &bytes(levels.colour.as_flattened()));
        let (whole, gain) = overview(&levels.bands);
        let zoom = detail(&levels.bands, size, gain);
        let rgb = colour_wave(&levels.colour, size);
        let columns = whole_wave(&levels.preview);
        check("gains", gain.map(u16::to_le_bytes).as_flattened());
        check("overview", whole.as_flattened());
        check("detail", zoom.as_flattened());
        check(
            "rgb",
            &rgb.iter().flat_map(|p| p.to_le_bytes()).collect::<Vec<_>>(),
        );
        check(
            "preview",
            &columns
                .as_flattened()
                .iter()
                .flat_map(|p| p.to_le_bytes())
                .collect::<Vec<_>>(),
        );
        let (large, small) = preview::compute(input, sr, mode != 0);
        check("blue 400", &large);
        check("blue 100", &small);
        check("blue detail", &blue_detail(input, sr));
        cases += 1;
        values += levels.bands.len() * 14;
        detail_frames += size;
    }
    assert!(cases > 0);
    eprintln!("{cases} cases, {values} filter values, {detail_frames} detail frames");
}

#[test]
fn envelope_matches_full_history_through_decays_and_repeated_peaks() {
    let mut state = 941u32;
    let levels: Vec<[i16; 3]> = (0..9610)
        .map(|i| {
            std::array::from_fn(|_| {
                state = state.wrapping_mul(1664525).wrapping_add(1013904223);
                match i % 1733 {
                    0..=355 => 0,
                    356 | 710 | 984 => 32767,
                    357..=709 => 5,
                    711..=983 => 200,
                    _ => (state >> 17) as i16,
                }
            })
        })
        .collect();
    for (band, release) in [0.99, 0.98, 0.97].into_iter().enumerate() {
        for size in [5, 1442, 11987] {
            let mut state = Envelope::default();
            for i in 0..size {
                let (start, end) = span(i, levels.len(), size);
                let first = start.saturating_sub(300 - 100 * band);
                let expected = levels[first..end].iter().fold(0f64, |peak, frame| {
                    let x = frame[band] as f64;
                    if x < peak {
                        (peak - x).mul_add(release, x)
                    } else {
                        x
                    }
                });
                assert_eq!(
                    state.at(&levels, first, end, band, release),
                    expected as f32 as f64
                );
            }
        }
    }
}

#[test]
fn silent_columns_keep_the_reader_clock_at_block_boundaries() {
    for rate in [44100, 48000] {
        let hop = rate / 150;
        for n in [0, 1, 2, hop - 1, hop, hop + 1, 2 * hop + 1, rate + 1] {
            let dec = decoded(vec![0.; 2 * n], rate as u32);
            let wave = measure(&dec, false, false);
            if n <= 1 {
                assert!(wave.is_none());
                continue;
            }
            let m = wave.unwrap();
            assert_eq!(m.blue_detail, vec![7 << 5; (n - 1).div_ceil(hop)]);
            assert_eq!(m.blue, [5 << 5 | 2; 400]);
            assert_eq!(m.small, [1; 100]);
            assert_eq!(m.rgb_detail.len(), n.div_ceil(hop));
            assert_eq!(m.bands.0, vec![[0; 3]; n.div_ceil(hop)]);
            assert_eq!(m.bands.1, vec![[0; 3]; 1200]);
        }
    }
    assert!(measure(&decoded(vec![1.; 50], 22050), false, false).is_none());
}

#[test]
fn mp3_wave_tail_is_silent_and_never_changes_playable_audio() {
    let n = 44_928;
    let cut = (n - 1152) * 2;
    let samples: Vec<f32> = (0..2 * n)
        .map(|i| {
            if i >= cut {
                0.95
            } else {
                (i as f32 * 0.01).sin() * 0.1
            }
        })
        .collect();
    let mut dec = decoded(samples.clone(), 44100);
    let padded = measure(&dec, true, true).unwrap();
    assert_eq!(dec.samples, samples);
    assert_ne!(
        padded.blue_detail,
        measure(&dec, false, true).unwrap().blue_detail
    );
    dec.samples[cut..].fill(0.);
    assert_eq!(measure(&dec, false, true).unwrap(), padded);
}

#[test]
fn browser_reads_only_the_overview_for_a_visible_row() {
    use crate::{
        db::Db,
        model::{Track, WaveOverview},
    };
    let db = Db::open(std::path::Path::new(":memory:")).unwrap();
    let id = db
        .insert_track(&Track {
            path: "preview.wav".into(),
            ..Default::default()
        })
        .unwrap();
    let dec = decoded(
        (0..100002).map(|i| (i as f32 * 0.019).sin()).collect(),
        48000,
    );
    let mut wave = crate::analysis::waveform(&dec.mono(), 48000.);
    let preview = wave.preview_bytes();
    db.save_wave(id, &wave, &preview).unwrap();
    assert_eq!(db.wave_overview(id, true), None);
    let data = Arc::new(measure(&dec, false, false).unwrap());
    wave.measured = Some(data.clone());
    db.save_wave(id, &wave, &preview).unwrap();
    assert_eq!(
        db.wave_overview(id, true),
        Some(WaveOverview::Bands(data.bands.1.clone()))
    );
    assert_eq!(
        db.wave_overview(id, false),
        Some(WaveOverview::Colour(data.rgb.clone()))
    );
    assert_eq!(&*db.previews().unwrap()[&id], preview);
    let mut bytes = wave.to_bytes();
    let mut read = 0;
    let bands = WaveOverview::load(bytes.len(), true, |offset, target| {
        read += target.len();
        target.copy_from_slice(&bytes[offset..offset + target.len()]);
        Some(())
    });
    assert_eq!(bands, db.wave_overview(id, true));
    assert_eq!(read, 17 + 3600);
    bytes[9..13].fill(255);
    db.conn
        .execute("UPDATE waves SET data=?1", [bytes])
        .unwrap();
    assert_eq!(db.wave_overview(id, true), None);
    assert_eq!(db.wave_overview(id, false), None);
}
