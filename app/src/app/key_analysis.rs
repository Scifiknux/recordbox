//! A key-only request can replace a manual or imported key. That permission
//! belongs to that request, and expires if the DJ edits the track meanwhile.
use super::App;
use crate::analysis::AnalysisSettings;
use crate::db::Db;
use crate::jobs::{AnalysisJob, AnalysisKind};
use crate::key_nn::NnKey;
use crate::key_nn_app::{self, Stored};
use crate::model::{BeatGrid, Track};

pub(super) fn track_tempo(measured: f64, grid: &BeatGrid) -> f64 {
    if measured.is_finite() && measured > 0.0 { measured } else { grid.first_bpm() }
}

impl AnalysisJob {
    pub(super) fn for_track(t: &Track, settings: AnalysisSettings, kind: AnalysisKind, db: &Db) -> Self {
        Self {
            track_id: t.id,
            path: t.path.clone(),
            settings,
            kind,
            previous_grid: db.grid(t.id).filter(|g| !g.is_empty()),
            previous_bpm: t.bpm,
            previous_key: (t.key, t.key_manual, t.key_text.clone()),
        }
    }

    pub(super) fn same_key(&self, t: &Track) -> bool {
        let (key, manual, text) = &self.previous_key;
        t.key == *key && t.key_manual == *manual && &t.key_text == text && t.bpm == self.previous_bpm
    }

    pub(super) fn same_grid(&self, current: Option<&BeatGrid>) -> bool {
        match (self.previous_grid.as_ref(), current) {
            (None, None) => true,
            // Both snapshots come from our own DB. Unlike an import comparison
            // even a sub-millisecond nudge here is a deliberate edit.
            (Some(before), Some(now)) => {
                before.bar_origin == now.bar_origin && before.current_list() == now.current_list()
                    && before.anchors.len() == now.anchors.len()
                    && before.anchors.iter().zip(&now.anchors).all(|(a,b)| {
                        a.time == b.time && a.bpm == b.bpm && a.beat == b.beat
                    })
            }
            _ => false,
        }
    }

    fn apply_key_only(&self, t: &mut Track, grid: Option<&BeatGrid>, key: i32) -> bool {
        if self.kind != AnalysisKind::KeyOnly
            || t.id != self.track_id
            || t.path != self.path
            || t.missing
            || t.grid_locked
            || !self.same_key(t)
            || !self.same_grid(grid)
            || !(0..24).contains(&key)
        {
            return false;
        }
        t.set_key(key);
        t.key_manual = false;
        true
    }
}

impl App {
    pub(super) fn apply_key_job(&mut self, job: AnalysisJob, result: Result<(i32, Option<NnKey>), String>) {
        let id = job.track_id;
        self.key_requested.remove(&id);
        let (rb, nn) = match result {
            Ok(pair) => pair,
            Err(e) if e == "stopped" => return,
            Err(e) => return self.toast_err(format!("Could not analyse the key ({e}). The previous key was kept.")),
        };
        let key = key_nn_app::chosen_key(&self.prefs.key_nn, rb, nn);
        let grid = self.db.grid(id).filter(|g| !g.is_empty());
        let Some(t) = self.track_mut(id) else { return };
        if !job.apply_key_only(t, grid.as_ref(), key) {
            return;
        }
        if let Some(n) = nn {
            key_nn_app::record(self, id, rb, n, true);
        } else {
            key_nn_app::forget(self, id);
        }
        self.save_track(id);
    }
}

/// Analyze Track can refresh an earlier detection but never a manual key.
/// A preserved spelling identifies a key imported from a library or a tag.
pub(super) fn apply_track_key(t: &mut Track, key: i32, refresh: bool, replace_tag: bool) -> bool {
    let detected_or_empty = t.key_text.trim().is_empty() && (refresh || t.key < 0);
    if t.grid_locked || t.key_manual || !(0..24).contains(&key) || !(detected_or_empty || replace_tag) {
        return false;
    }
    t.set_key(key);
    true
}

/// Do not relabel an estimate as an imported key. That would disable
/// switching detectors for tracks where their key matched on the first run.
pub(super) fn backfill_spelling(t: &Track, rb: &Track, pair: Option<&Stored>) -> bool {
    t.key_text.is_empty()
        && !rb.key_text.is_empty()
        && !t.key_manual
        && !t.grid_locked
        && !pair.is_some_and(|p| p.applied)
        && t.key == rb.key
}

/// Analyze Key can finish before the first waveform exists.
pub(super) fn preserve_on_tag_reload(incoming: &mut Track, current: &Track) {
    if current.key_manual || current.grid_locked || current.analyzed == 1 || (current.key >= 0 && current.key_text.is_empty()) {
        incoming.key = current.key;
        incoming.key_text.clone_from(&current.key_text);
        incoming.key_manual = current.key_manual;
    }
}

pub(super) fn preserve_on_sync(incoming: &mut Track, current: &Track, old_label: Option<&str>) {
    let unchanged = old_label == Some(incoming.key_text.as_str()) && (current.key >= 0 || !current.key_text.is_empty());
    let absent = incoming.key < 0 && incoming.key_text.is_empty();
    if current.grid_locked || current.key_manual || absent || unchanged {
        incoming.key = current.key;
        incoming.key_text.clone_from(&current.key_text);
        incoming.key_manual = current.key_manual;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::app::grids_match;
    use crate::demo::{synth, write_wav, DemoSpec};
    use crate::jobs::AnalysisReply;

    fn track() -> Track {
        Track { id: 8, path: "generated.wav".into(), analyzed: 1, key: 4, gain_db: -2.5, bpm: 120., ..Track::default() }
    }

    fn settings() -> AnalysisSettings {
        AnalysisSettings { vocal: false, ..Default::default() }
    }

    #[test]
    fn same_stereo_key_when_bpm_is_off_without_saving_a_grid() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("stereo.wav");
        let sr = 48000;
        let mut audio = synth(&DemoSpec { name: "stereo", bpm: 120., root: 9, minor: true, bars: 6 }, sr);
        // The former mono path loses every note on this deliberately out-of-phase mix.
        for frame in audio.chunks_exact_mut(2) {
            frame[1] = -frame[0];
        }
        write_wav(&path, sr, &audio).unwrap();
        let path = path.to_str().unwrap();
        let full = crate::analysis::analyze_file(path, &settings()).unwrap();
        assert!((0..24).contains(&full.key));
        let s = AnalysisSettings { do_grid: false, ..settings() };
        let disabled = crate::analysis::analyze_file(path, &s).unwrap();
        assert!(disabled.grid.is_none());
        assert_eq!(disabled.bpm, 0.);
        let (key, _) = crate::analysis::analyze_key_file(path, &s, None).unwrap();
        let d = crate::audio::decode_file(path).unwrap();
        let whole = crate::key::detect_key_beats(&d.samples, sr, 0., &[]);
        assert!((0..24).contains(&whole));
        assert_eq!((disabled.key, key), (whole, whole));
    }

    #[test]
    fn explicit_key_only_uses_a_saved_grid_and_leaves_other_analysis_alone() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("modulation.wav");
        let mut audio = synth(&DemoSpec { name: "a", bpm: 120., root: 9, minor: true, bars: 6 }, 44100);
        audio.truncate(6 * 2 * 44100 * 2);
        audio.extend(synth(&DemoSpec { name: "b", bpm: 120., root: 0, minor: true, bars: 8 }, 44100));
        write_wav(&path, 44100, &audio).unwrap();
        let g = BeatGrid::constant(0.0, 120.0, 1);
        let db = Db::open(std::path::Path::new(":memory:")).unwrap();
        let mut t = Track { path: path.to_string_lossy().into_owned(), key_manual: true, ..track() };
        t.id = db.insert_track(&t).unwrap();
        db.save_grid(t.id, &g).unwrap();
        let job = |kind, s| AnalysisJob::for_track(&t, s, kind, &db);
        let fill = job(AnalysisKind::FillMissing, settings());
        let AnalysisReply::Track(Ok(full)) = fill.run(false) else { panic!("full analysis failed") };
        let reanalyze = job(AnalysisKind::Reanalyze, settings());
        let AnalysisReply::Track(Ok(fresh)) = reanalyze.run(false) else { panic!("reanalysis failed") };
        // A fresh beat search and a manual downbeat at zero both give 120 BPM,
        // but select different sections of this deliberately modulating track.
        if crate::analysis::rb_hp::current_mode() == 0 && !crate::analysis::own_beat_engine() {
            assert_eq!(crate::model::key_alnum(fresh.key), "5A");
        }
        assert_eq!(crate::model::key_alnum(full.key), "8A");
        let off = job(AnalysisKind::Reanalyze, AnalysisSettings { do_grid: false, ..settings() });
        let AnalysisReply::Track(Ok(kept)) = off.run(false) else { panic!("reanalysis failed") };
        assert_eq!(kept.key, full.key);
        let changed_file = job(AnalysisKind::RefreshAudio, settings());
        let AnalysisReply::Track(Ok(changed)) = changed_file.run(false) else { panic!("refresh failed") };
        assert_eq!(changed.key, full.key);
        assert!(grids_match(kept.grid.as_ref().unwrap(), &g));
        let d = crate::audio::decode_file(&t.path).unwrap();
        let whole = crate::key::detect_key_beats(&d.samples, d.sr, 0., &[]);
        let (no_grid, _) = crate::analysis::analyze_key_file(&t.path, &settings(), None).unwrap();
        assert_eq!(no_grid, whole);
        let beats: Vec<_> = g.beats(d.duration()).iter().map(|b| (b.time, b.bpm, b.beat)).collect();
        let listed = BeatGrid::from_timed_beats(beats);
        let varied = crate::analysis::analyze_with_track_grid(&t.path, &settings(), Some((&listed, 145.))).unwrap();
        let (same, _) = crate::analysis::analyze_key_file(&t.path, &settings(), Some((&listed, 145.))).unwrap();
        assert_eq!(varied.bpm, 145.);
        assert_eq!(varied.key, same);
        let keys = job(AnalysisKind::KeyOnly, AnalysisSettings { do_key: false, ..settings() });
        assert!(matches!(keys.run(true), AnalysisReply::Key(Err(_))));
        let AnalysisReply::Key(Ok((key, None))) = keys.run(false) else { panic!("key analysis failed") };
        assert_eq!(key, full.key);
        assert!(keys.apply_key_only(&mut t, Some(&g), key));
        assert_eq!((t.key, t.key_manual), (key, false));
        assert_eq!((t.analyzed, t.gain_db, t.bpm), (1, -2.5, 120.));
        assert!(grids_match(&db.grid(t.id).unwrap(), &g));
    }

    #[test]
    fn missing_beats_and_stored_tempo_choose_different_votes_on_the_same_audio() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("tempo.wav");
        let mut audio = synth(&DemoSpec { name: "a", bpm: 120., root: 9, minor: true, bars: 4 }, 44100);
        audio.truncate(4 * 2 * 44100 * 2);
        audio.extend(synth(&DemoSpec { name: "b", bpm: 120., root: 0, minor: true, bars: 8 }, 44100));
        write_wav(&path, 44100, &audio).unwrap();
        let path = path.to_str().unwrap();
        let beats = BeatGrid::constant(0., 120., 1).beats(25.).iter().map(|b| (b.time, b.bpm, b.beat)).collect();
        let saved = BeatGrid::from_timed_beats(beats);
        let detect = |grid| crate::model::key_alnum(crate::analysis::analyze_key_file(path, &settings(), grid).unwrap().0);
        // Whole-track, regular two-beat segments and wider four-beat segments.
        assert_eq!(detect(None), "8B");
        assert_eq!(detect(Some((&saved, 120.))), "5A");
        assert_eq!(detect(Some((&saved, 145.))), "8A");
        assert_eq!(detect(Some((&saved, track_tempo(145., &saved)))), "8A");
        for unknown in [0., f64::NAN, f64::INFINITY, -1.] {
            assert_eq!(track_tempo(unknown, &saved), 120.);
        }
        let s = AnalysisSettings { do_grid: false, ..settings() };
        assert_eq!(crate::model::key_alnum(crate::analysis::analyze_file(path, &s).unwrap().key), "8B");
    }

    #[test]
    fn explicit_key_request_cannot_override_a_later_edit_lock_or_missing_result() {
        let db = Db::open(std::path::Path::new(":memory:")).unwrap();
        let t = Track { key_text: "5A".into(), ..track() };
        let job = AnalysisJob::for_track(&t, settings(), AnalysisKind::KeyOnly, &db);
        for mut edit in [
            Track { key_manual: true, ..t.clone() },
            Track { key_text: "Fm".into(), ..t.clone() },
            Track { key: 10, ..t.clone() },
            Track { grid_locked: true, ..t.clone() },
            Track { path: "replacement.wav".into(), ..t.clone() },
            Track { missing: true, ..t.clone() },
        ] {
            assert!(!job.apply_key_only(&mut edit, None, 12));
        }
        let mut t = t;
        let late_grid = BeatGrid::constant(0.0, 130., 1);
        assert!(!job.apply_key_only(&mut t, Some(&late_grid), 12));
        assert!(!job.apply_key_only(&mut t, None, -1));
        assert_eq!((t.key, t.key_text.as_str()), (4, "5A"));
        assert!(job.apply_key_only(&mut t, None, 12));
        assert_eq!((t.key, t.key_text.as_str()), (12, ""));
    }

    #[test]
    fn even_a_small_timing_edit_invalidates_a_queued_analysis() {
        let db = Db::open(std::path::Path::new(":memory:")).unwrap();
        let mut t = track();
        let mut grid = BeatGrid::constant(0.0, 130., 1);
        let mut job = AnalysisJob::for_track(&t, settings(), AnalysisKind::KeyOnly, &db);
        job.previous_grid = Some(grid.clone());
        assert!(job.same_grid(Some(&grid)));
        grid.anchors[0].time += 0.0005;
        assert!(!job.apply_key_only(&mut t, Some(&grid), 12));
        grid.anchors[0].time = 0.;
        grid.anchors[0].bpm += 0.005;
        assert!(!job.apply_key_only(&mut t, Some(&grid), 12));
    }

    #[test]
    fn reanalysis_refreshes_detected_keys_and_preserves_overrides() {
        let mut t = track();
        assert!(!apply_track_key(&mut t, 8, false, false));
        assert!(apply_track_key(&mut t, 8, true, false));
        assert_eq!(t.key, 8);
        assert!(!apply_track_key(&mut t, -1, true, false));
        for mut t in [
            Track { key_manual: true, ..track() },
            Track { grid_locked: true, ..track() },
            Track { key_text: "5A".into(), ..track() },
            Track { key: -1, key_text: "unrecognised".into(), ..track() },
        ] {
            assert!(!apply_track_key(&mut t, 13, true, false));
        }
        let mut tagged = Track { key_text: "5A".into(), ..track() };
        assert!(apply_track_key(&mut tagged, 10, false, true));
        assert_eq!((tagged.key, tagged.key_text.as_str()), (10, ""));
        let mut blank = Track { key: -1, ..track() };
        assert!(apply_track_key(&mut blank, 11, false, false));
        assert_eq!(blank.key, 11);
    }

    #[test]
    fn unsuccessful_beat_search_uses_the_saved_beats_for_the_key_only() {
        if crate::analysis::own_beat_engine() {
            return;
        }
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("no-beats.wav");
        let mut audio = synth(&DemoSpec { name: "a", bpm: 120., root: 9, minor: true, bars: 4 }, 44100);
        audio.truncate(4 * 2 * 44100 * 2);
        audio.extend(synth(&DemoSpec { name: "b", bpm: 120., root: 0, minor: true, bars: 8 }, 44100));
        // Opposite channels cancel in the beat sensor but keep their musical key.
        for frame in audio.chunks_exact_mut(2) {
            frame[1] = -frame[0];
        }
        write_wav(&path, 44100, &audio).unwrap();
        let db = Db::open(std::path::Path::new(":memory:")).unwrap();
        let mut t = Track { path: path.to_string_lossy().into_owned(), key: -1, ..track() };
        t.id = db.insert_track(&t).unwrap();
        let search = || {
            let job = AnalysisJob::for_track(&t, settings(), AnalysisKind::Reanalyze, &db);
            let AnalysisReply::Track(Ok(r)) = job.run(false) else { panic!("reanalysis failed") };
            assert!(r.grid.is_none());
            crate::model::key_alnum(r.key)
        };
        assert_eq!(search(), "8B");
        db.save_grid(t.id, &BeatGrid::constant(0., 120., 1)).unwrap();
        assert_eq!(search(), "5A");
    }

    #[test]
    fn tag_reload_keeps_key_only_results_and_locks_before_waveform_analysis() {
        let detected = Track { analyzed: 0, ..track() };
        let mut tag = Track { key: 2, key_text: "3A".into(), ..track() };
        preserve_on_tag_reload(&mut tag, &detected);
        assert_eq!((tag.key, tag.key_text.as_str()), (4, ""));
        let locked = Track { analyzed: 0, grid_locked: true, key_text: "5A".into(), ..track() };
        preserve_on_tag_reload(&mut tag, &locked);
        assert_eq!((tag.key, tag.key_text.as_str()), (4, "5A"));
    }

    #[test]
    fn sync_respects_locks_manual_choices_and_local_detection_between_cue_edits() {
        let inbound = Track { key: 7, key_text: "8A".into(), ..track() };
        for local in [Track { key_manual: true, ..track() }, Track { grid_locked: true, key_text: "5A".into(), ..track() }] {
            let mut updated = inbound.clone();
            preserve_on_sync(&mut updated, &local, Some("4A"));
            assert_eq!((updated.key, updated.key_text, updated.key_manual), (local.key, local.key_text, local.key_manual));
        }
        let local = track();
        let mut cue_edit = inbound.clone();
        preserve_on_sync(&mut cue_edit, &local, Some("8A"));
        assert_eq!((cue_edit.key, cue_edit.key_text.as_str()), (4, ""));
        let mut restored = inbound.clone();
        preserve_on_sync(&mut restored, &Track { key: -1, ..track() }, Some("8A"));
        assert_eq!(restored.key, 7);
        let mut new_key = inbound.clone();
        preserve_on_sync(&mut new_key, &local, Some("6A"));
        assert_eq!((new_key.key, new_key.key_text.as_str()), (7, "8A"));
        let mut empty = Track { key: -1, ..track() };
        preserve_on_sync(&mut empty, &local, Some("8A"));
        assert_eq!(empty.key, local.key);
        let pair = Stored { rb_key: 3, nn_key: 7, conf: 0.74, pitch: None, applied: true };
        let applied = Track { key: 7, ..track() };
        assert!(!backfill_spelling(&applied, &inbound, Some(&pair)));
        assert!(backfill_spelling(&applied, &inbound, None));
    }
}
